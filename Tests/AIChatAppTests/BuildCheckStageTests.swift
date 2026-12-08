import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let file = """
```yaml
services:
  web:
    build:
      context: ./app
      dockerfile: docker/Dockerfile
      args:
        API_URL: https://api.example.com
    environment:
      NODE_ENV: production
```
"""
private let question = "My Dockerfile prints `API_URL` during the build and the app reads it at runtime too. "
    + "Neither works. Here's my compose file:\n" + file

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

private let wrongAnswer = "Values under `build: args:` become environment variables in the running container, so "
    + "`process.env.API_URL` already works. If it doesn't, `docker compose restart` rebuilds the image."
private let argsNote = "Values under `build: args:` reach only the build"
private let restartNote = "`docker compose restart` never builds"

@Suite("ComposeBuildClaimKit - what an answer says about building images with Compose")
struct BuildCheckStageTests {
    @Test("args at runtime and restart rebuilding get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.buildNote)
        #expect(note.hasPrefix("Build check: " + argsNote))
        #expect(note.contains(restartNote))
        guard case let .ran(detail)? = trace.outcome(for: .buildCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong, 0 caution; "))
        let stages = trace.records.map(\.stage)
        let buildStage = try #require(stages.firstIndex(of: .buildCheck))
        let publishStage = try #require(stages.firstIndex(of: .publishCheck))
        #expect(buildStage > publishStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.buildNote == reviewed.buildNote)
        #expect(bubble.reviewNotes.map(\.id) == ["buildNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "Build args reach only the build: a `RUN` step after `ARG API_URL` sees the value, but the "
            + "running container doesn't. `docker compose restart` never builds; it only restarts the existing "
            + "containers."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.buildNote == nil)
        #expect(trace.outcome(for: .buildCheck) == .noOp(reason: "verified: 2 claim(s), 0 wrong, 0 caution"))
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("the answer's own build: section is checked")
    func ownFileProblems() async throws {
        let answer = "Use this docker compose file:\n```yaml\nservices:\n  web:\n    build:\n      context: .\n"
            + "      environment:\n        NODE_ENV: production\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I set NODE_ENV for the build?")])
        let note = try #require(reviewed.buildNote)
        #expect(note.contains("Additional property environment is not allowed"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let first = "`docker compose restart` rebuilds the image."
        let messages = [user(question), assistant(first), user("Are you sure?")]
        let (reviewed, trace) = await review("Yes, `docker compose restart` rebuilds the image.", messages: messages)
        #expect(reviewed.buildNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .buildCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Xcode, swift build, Jetpack Compose, plain docker build and later turns in other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            "Build settings live in the target's Build Settings tab; Xcode rebuilds the target when they change.",
            "`swift build -c release` rebuilds everything the first time; later builds reuse the cache.",
            "Jetpack Compose previews rebuild when the code changes.",
            "No Compose here: `docker build --build-arg V=1` only feeds the build, and the container does not see it.",
            "The capital of France is Paris."
        ]
        for answer in answers {
            let (reviewed, trace) = await review(answer, messages: [user("A question about builds")])
            #expect(reviewed.buildNote == nil, "\(answer)")
            #expect(trace.outcome(for: .buildCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I add a build phase in Xcode?")]
        let (reviewed, _) = await review("Add a Run Script phase under Build Phases.", messages: later)
        #expect(reviewed.buildNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkBuilds(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .buildCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
