import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let question = """
We split our root `compose.yaml` with the top-level `include:`; the payments team owns `payments/compose.yaml` \
and `payments/.env`. How do I change the `api` service they define from the root, and what happens if a team \
file goes missing?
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

private let wrongAnswer = "Redefine `api` in your root `compose.yaml`: the main file's definition takes precedence "
    + "over the included one. A missing team file is no problem either, because if an included file is missing, "
    + "Compose silently skips it."

@Suite("ComposeIncludeClaimKit - what an answer says about Compose's include:")
struct IncludeCheckStageTests {
    @Test("an override by redefinition and a skipped missing file get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.includeNote)
        #expect(note.hasPrefix("Include check: "))
        #expect(note.contains("conflicts with imported resource"))
        #expect(note.contains("A missing included file"))
        guard case let .ran(detail)? = trace.outcome(for: .includeCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
        let stages = trace.records.map(\.stage)
        let includeStage = try #require(stages.firstIndex(of: .includeCheck))
        let projectStage = try #require(stages.firstIndex(of: .projectCheck))
        #expect(includeStage > projectStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.includeNote == reviewed.includeNote)
        #expect(bubble.reviewNotes.map(\.id) == ["includeNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "Defining `api` again in the root file makes Compose stop with a conflict error. A "
            + "`compose.override.yaml` next to your root `compose.yaml` can modify services that come from an "
            + "included file, so put the change there. If an included file doesn't exist, Compose fails with an "
            + "error, so keep every team file in the repo."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.includeNote == nil)
        if case .noOp? = trace.outcome(for: .includeCheck) {} else { Issue.record("expected a no-op") }
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("the answer's own include item is checked")
    func ownFile() async throws {
        let answer = "Mark it optional:\n```yaml\ninclude:\n  - path: payments/compose.yaml\n    required: false\n"
            + "services:\n  web:\n    image: nginx\n```"
        let (reviewed, _) = await review(answer, messages: [user("Can a docker compose include be optional?")])
        let note = try #require(reviewed.includeNote)
        #expect(note.contains("`required:` is not an include key"))
    }

    @Test("the included .env and the value order are checked")
    func variables() async throws {
        let answer = "Yes: the variables in `payments/.env` are also available in the main compose file. If both "
            + "set `PAY_TAG`, the included `.env` overrides the project's `.env`."
        let (reviewed, trace) = await review(answer, messages: [user(question)])
        let note = try #require(reviewed.includeNote)
        #expect(note.contains("never see it"))
        #expect(note.contains("the shell wins over the project's `.env`"))
        guard case let .ran(detail)? = trace.outcome(for: .includeCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let messages = [user(question), assistant(wrongAnswer), user("Thanks, anything else?")]
        let (reviewed, trace) = await review("Again: the main file's definition takes precedence over the included "
                                             + "one.", messages: messages)
        #expect(reviewed.includeNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .includeCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("GitLab CI, C, nginx, -f merging and later turns in other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            ("In GitLab CI, `include:` with `local:` pulls in another file, and later definitions override earlier "
             + "ones.", "How does GitLab CI include work?"),
            ("In C, `#include \"foo.h\"` searches the current directory first.", "What does #include do?"),
            ("nginx's `include` directive is resolved relative to the configuration prefix.", "nginx include?"),
            ("With `docker compose -f a.yaml -f b.yaml`, the later file overrides the earlier one.",
             "How do several compose files merge?"),
            ("The capital of France is Paris.", "A question")
        ]
        for (answer, asked) in answers {
            let (reviewed, trace) = await review(answer, messages: [user(asked)])
            #expect(reviewed.includeNote == nil, "\(answer)")
            #expect(trace.outcome(for: .includeCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong"))
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I rename an Xcode target?")]
        let (reviewed, _) = await review("Select the target and press Return to rename it.", messages: later)
        #expect(reviewed.includeNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkIncludes(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .includeCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
