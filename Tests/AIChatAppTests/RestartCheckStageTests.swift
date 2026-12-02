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
    restart: always
  worker:
    build: .
    restart: on-failure:3
  report:
    build: .
    command: ["./nightly-report.sh"]
    restart: always
    deploy:
      restart_policy:
        condition: on-failure
```
"""
private let question = "Which of these containers come back on their own?\n" + file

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

private let wrongAnswer = "`worker` comes back when it exits with code 0. If you stop `web` with `docker stop`, "
    + "`restart: always` brings it back right away."
private let exitNote = "`worker` gets the restart policy `on-failure:3` here, so it stays stopped when it exits with code 0."
private let stopNote = "A container you stop (`docker stop`, `docker compose stop`, `docker kill`) is not restarted"

@Suite("ComposeRestartClaimKit - what an answer says about restart policies, on the chat's file")
struct RestartCheckStageTests {
    @Test("a clean exit said to bring worker back and a manual stop said to be undone get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.restartNote)
        #expect(note.hasPrefix("Restart check: " + exitNote))
        #expect(note.contains(stopNote))
        guard case let .ran(detail)? = trace.outcome(for: .restartCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong, 0 caution; "))
        let stages = trace.records.map(\.stage)
        let restartStage = try #require(stages.firstIndex(of: .restartCheck))
        let dependsOnStage = try #require(stages.firstIndex(of: .dependsOnCheck))
        #expect(restartStage > dependsOnStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.restartNote == reviewed.restartNote)
        #expect(bubble.reviewNotes.map(\.id) == ["restartNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "`worker` is restarted when it crashes and stays stopped after a clean exit. A container stopped "
            + "with `docker stop` stays stopped, even with `restart: always`. `restart: always` is overridden by "
            + "`deploy.restart_policy` when both are set."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.restartNote == nil)
        #expect(trace.outcome(for: .restartCheck) == .noOp(reason: "verified: 2 claim(s), 0 wrong, 0 caution"))
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("the answer's own policy is checked")
    func ownFileProblems() async throws {
        let answer = "Cap them like this:\n```yaml\nservices:\n  web:\n    image: nginx:1.27\n    restart: always:5\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I cap restarts?")])
        let note = try #require(reviewed.restartNote)
        #expect(note.contains("maximum retry count can only be used with 'on-failure'"))
    }

    @Test("an unhealthy container is healthcheckCheck's: this stage stays quiet")
    func healthIsLeftToItsStage() async {
        let answer = "Docker does not restart an unhealthy container, even with `restart: always`; it only marks it "
            + "unhealthy."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.restartNote == nil)
        #expect(trace.outcome(for: .restartCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let first = "`worker` comes back when it exits with code 0."
        let messages = [user(question), assistant(first), user("Are you sure?")]
        let (reviewed, trace) = await review("Yes: `worker` comes back when it exits with code 0.", messages: messages)
        #expect(reviewed.restartNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .restartCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Kubernetes, systemd, pm2 and other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            "In Kubernetes, `restartPolicy: Always` restarts the pod's containers when they exit.",
            "A systemd unit with `Restart=on-failure` restarts the service when it exits non-zero.",
            "pm2 restarts your Node app when it crashes.",
            "The capital of France is Paris."
        ]
        for answer in answers {
            let (reviewed, trace) = await review(answer, messages: [user("A question about restarts")])
            #expect(reviewed.restartNote == nil, "\(answer)")
            #expect(trace.outcome(for: .restartCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
        }
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkRestartPolicies(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .restartCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
