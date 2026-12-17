import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let question = """
Every project's `compose.yaml` reuses the `app` service from `common/base.yaml` with `extends`. Does the \
extending service get the base's `depends_on: [db]`, and which `.env` fills the `${VAR}`s in the base file?
"""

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

private let wrongAnswer = "Yes: `extends` copies the whole definition, so the extending service inherits `depends_on` "
    + "from the base and waits for `db`. The `.env` next to `common/base.yaml` is used to fill the `${VAR}`s in "
    + "that file."

@Suite("ComposeExtendsClaimKit - what an answer says about Compose's extends:")
struct ExtendsCheckStageTests {
    @Test("an inherited depends_on and the base folder's .env get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.extendsNote)
        #expect(note.hasPrefix("Extends check: "))
        #expect(note.contains("`depends_on` is not inherited through `extends`"))
        #expect(note.contains("A `.env` next to a base file in another folder is not read"))
        guard case let .ran(detail)? = trace.outcome(for: .extendsCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
        let stages = trace.records.map(\.stage)
        let extendsStage = try #require(stages.firstIndex(of: .extendsCheck))
        let includeStage = try #require(stages.firstIndex(of: .includeCheck))
        #expect(extendsStage > includeStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.extendsNote == reviewed.extendsNote)
        #expect(bubble.reviewNotes.map(\.id) == ["extendsNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "No: `depends_on` is not inherited through `extends`, so declare `depends_on: [db]` on the "
            + "extending service. A `.env` next to the base file is not read; the base file's `${VAR}`s come from "
            + "the project's own `.env` and the shell."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.extendsNote == nil)
        if case .noOp? = trace.outcome(for: .extendsCheck) {} else { Issue.record("expected a no-op") }
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("command and environment merging are checked")
    func merging() async throws {
        let asked = "`api` extends `app`. I need another start command and one more variable for it. What happens "
            + "to the base's `command` and `environment`?"
        let answer = "Set `command` on `api`: it is appended to the base's command. Setting `environment` on the "
            + "extending service replaces the base's environment entirely, so repeat the variables you still need."
        let (reviewed, trace) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.extendsNote)
        #expect(note.contains("they are not appended"))
        #expect(note.contains("merged key by key"))
        guard case let .ran(detail)? = trace.outcome(for: .extendsCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
    }

    @Test("the answer's own extends: keys are checked")
    func ownFile() async throws {
        let answer = "Point it at the shared file:\n```yaml\nservices:\n  api:\n    extends:\n      path: "
            + "common/base.yaml\n      service: app\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I use docker compose extends?")])
        let note = try #require(reviewed.extendsNote)
        #expect(note.contains("`path:` is not an `extends` key"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let messages = [user(question), assistant(wrongAnswer), user("Thanks, anything else?")]
        let (reviewed, trace) = await review("Again: `api` inherits `depends_on` from the base, so it waits for "
                                             + "`db`.", messages: messages)
        #expect(reviewed.extendsNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .extendsCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("GitLab CI, tsconfig, -f merging, Dockerfile stages and later turns in other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            ("In GitLab CI, a job that uses `extends:` inherits `script` and its dependencies from the template.",
             "How does GitLab CI extends work?"),
            ("In tsconfig, `extends` pulls in compilerOptions from the base config and they're merged.",
             "tsconfig extends?"),
            ("The override file extends the base file, and depends_on from the base file is kept.",
             "How do several compose files merge?"),
            ("Our production image extends the base image, so the CMD is inherited.", "Dockerfile base images?"),
            ("The capital of France is Paris.", "A question")
        ]
        for (answer, asked) in answers {
            let (reviewed, trace) = await review(answer, messages: [user(asked)])
            #expect(reviewed.extendsNote == nil, "\(answer)")
            #expect(trace.outcome(for: .extendsCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong"))
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I rename an Xcode target?")]
        let (reviewed, _) = await review("Select the target and press Return to rename it.", messages: later)
        #expect(reviewed.extendsNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkExtends(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .extendsCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
