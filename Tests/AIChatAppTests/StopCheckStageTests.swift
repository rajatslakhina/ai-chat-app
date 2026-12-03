import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let file = """
```yaml
services:
  web:
    image: nginx:1.27
    stop_signal: SIGQUIT
  worker:
    build: .
    stop_grace_period: 45s
```
"""
private let question = "Why is shutdown slow with this file?\n" + file

private func user(_ text: String) -> LLMMessage {
    LLMMessage(role: .user, content: text)
}

private func assistant(_ text: String) -> LLMMessage {
    LLMMessage(role: .assistant, content: text)
}

private func review(
    _ answer: String,
    messages: [LLMMessage] = [user(question)]
) async -> (AnswerReview, PipelineTrace) {
    let pipeline = PostModelPipeline(guardrail: GuardrailPipeline(policy: GuardrailPolicy()))
    var trace = PipelineTrace()
    let reviewed = await pipeline.review(answer: answer, sources: [], messages: messages, trace: &trace)
    return (reviewed, trace)
}

private let wrongAnswer = "`docker compose down` kills the containers immediately. `worker` gets the default 10 "
    + "seconds before the SIGKILL."
private let killNote = "`docker stop`, `docker compose stop` and `docker compose down` send the stop signal first"
private let graceNote = "`worker` gets 45 seconds here before the SIGKILL"

@Suite("ComposeStopClaimKit - what an answer says about stopping containers, on the chat's file")
struct StopCheckStageTests {
    @Test("an immediate kill and a wrong grace period for worker get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.stopNote)
        #expect(note.hasPrefix("Stop check: " + killNote))
        #expect(note.contains(graceNote))
        guard case let .ran(detail)? = trace.outcome(for: .stopCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong, 0 caution; "))
        let stages = trace.records.map(\.stage)
        let stopStage = try #require(stages.firstIndex(of: .stopCheck))
        let restartStage = try #require(stages.firstIndex(of: .restartCheck))
        #expect(stopStage > restartStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.stopNote == reviewed.stopNote)
        #expect(bubble.reviewNotes.map(\.id) == ["stopNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "`docker compose down` sends the stop signal first and sends SIGKILL only after the grace "
            + "period. `worker` gets 45 seconds before the SIGKILL, and `web` gets SIGQUIT."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.stopNote == nil)
        #expect(trace.outcome(for: .stopCheck) == .noOp(reason: "verified: 4 claim(s), 0 wrong, 0 caution"))
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("the answer's own stop settings are checked")
    func ownFileProblems() async throws {
        let answer = "Use this:\n```yaml\nservices:\n  db:\n    image: postgres:18\n    stop_grace_period: 30\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I give postgres more time?")])
        let note = try #require(reviewed.stopNote)
        #expect(note.contains("stop_grace_period must be a string"))
    }

    @Test("whether a stopped container comes back is restartCheck's: this stage stays quiet")
    func restartsAreLeftToTheirStage() async {
        let answer = "With `restart: always`, a container you stop with `docker stop` stays stopped."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.stopNote == nil)
        #expect(trace.outcome(for: .stopCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let first = "`docker compose down` kills the containers immediately."
        let messages = [user(question), assistant(first), user("Are you sure?")]
        let (reviewed, trace) = await review("Again: `docker compose down` kills the containers immediately.",
                                             messages: messages)
        #expect(reviewed.stopNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .stopCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Kubernetes, systemd, pm2 and other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            "In Kubernetes, terminationGracePeriodSeconds defaults to 30 seconds.",
            "A systemd unit waits TimeoutStopSec before sending SIGKILL.",
            "pm2 sends SIGINT and waits kill_timeout before SIGKILL.",
            "The capital of France is Paris."
        ]
        for answer in answers {
            let (reviewed, trace) = await review(answer, messages: [user("A question about stopping")])
            #expect(reviewed.stopNote == nil, "\(answer)")
            #expect(trace.outcome(for: .stopCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
        }
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkStops(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .stopCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
