import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let file = """
```yaml
services:
  web:
    build: .
    depends_on:
      migrate:
        condition: service_completed_successfully
      db:
        condition: service_healthy
        restart: true
  migrate:
    build: .
    depends_on:
      db:
        condition: service_healthy
  worker:
    build: .
    depends_on: [db]
  db:
    image: postgres:18
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U postgres"]
```
"""
private let question = "What do these depends_on settings do?\n" + file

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

private let wrongAnswer = "`worker` waits until `db` is healthy, and `web` waits until `migrate` has finished. With "
    + "`restart: true`, Compose restarts `web` when `db` crashes."
private let waitNote = "In this file `worker` waits for `db` to start, not to pass its healthcheck"
private let crashNote = "`restart: true` follows only explicit Compose operations"

@Suite("ComposeDependsOnClaimKit - what an answer says compose depends_on does, on the chat's file")
struct DependsOnCheckStageTests {
    @Test("a wait the file does not have and restart: true on a crash get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.dependsOnNote)
        #expect(note.hasPrefix("depends_on check: " + waitNote))
        #expect(note.contains(crashNote))
        guard case let .ran(detail)? = trace.outcome(for: .dependsOnCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 3 claim(s), 2 wrong, 0 caution; "))
        let stages = trace.records.map(\.stage)
        let dependsOnStage = try #require(stages.firstIndex(of: .dependsOnCheck))
        let profileStage = try #require(stages.firstIndex(of: .profileCheck))
        #expect(dependsOnStage > profileStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.dependsOnNote == reviewed.dependsOnNote)
        #expect(bubble.reviewNotes.map(\.id) == ["dependsOnNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "`web` waits until `migrate` has finished. `worker` waits for `db` to start, not for its "
            + "healthcheck. `docker compose restart db` restarts `web` too. `restart: true` only follows explicit "
            + "Compose operations. `migrate` runs again on every `docker compose up`."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.dependsOnNote == nil)
        #expect(trace.outcome(for: .dependsOnCheck) == .noOp(reason: "verified: 4 claim(s), 0 wrong, 0 caution"))
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("a correct answer about a failing job gets no note from profileCheck either (ComposeProfileClaimKit 1.0.2)")
    func runtimeFailureIsQuiet() async {
        let answer = "With `service_completed_successfully`, if `migrate` exits non-zero, `docker compose up` fails "
            + "with `service \"migrate\" didn't complete successfully: exit 1`, and `web` is never started."
        let (reviewed, trace) = await review(answer)
        #expect(trace.outcome(for: .dependsOnCheck) == .noOp(reason: "verified: 2 claim(s), 0 wrong, 0 caution"))
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("the answer's own depends_on section is checked")
    func ownFileProblems() async throws {
        let answer = "Give `worker` a timeout:\n```yaml\nservices:\n  worker:\n    build: .\n    depends_on:\n"
            + "      db:\n        condition: service_started\n        timeout: 60s\n  db:\n    image: postgres:18\n```"
        let (reviewed, _) = await review(answer)
        let note = try #require(reviewed.dependsOnNote)
        #expect(note.contains("Additional property ... is not allowed"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let first = "With `restart: true`, Compose restarts `web` when `db` crashes."
        let messages = [user(question), assistant(first), user("Are you sure?")]
        let (reviewed, trace) = await review("Yes: with `restart: true`, Compose restarts `web` when `db` crashes.",
                                             messages: messages)
        #expect(reviewed.dependsOnNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .dependsOnCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Terraform, Kubernetes, systemd and other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            "In Terraform, `depends_on` only affects creation order; resources are destroyed in reverse order.",
            "A Kubernetes init container must finish before the app container starts.",
            "With systemd, `After=postgresql.service` orders the start but `Requires=` makes it fail too.",
            "The capital of France is Paris."
        ]
        for answer in answers {
            let (reviewed, trace) = await review(answer, messages: [user("A question about start order")])
            #expect(reviewed.dependsOnNote == nil, "\(answer)")
            #expect(trace.outcome(for: .dependsOnCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
        }
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkDependsOn(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .dependsOnCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
