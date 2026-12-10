import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let file = """
```env
DB_USER=api
DB_PASS="s3cret" # rotated monthly
```
"""
private let question = "I start the API with `docker run --env-file app.env api` and Postgres rejects the password. "
    + "Here's app.env:\n" + file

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

private let wrongAnswer = "`docker run --env-file` strips the quotes and drops the ` # rotated monthly` comment, "
    + "so `DB_PASS` is `s3cret`."
private let commentNote = "`docker run --env-file` has no inline comments"
private let quotesNote = "`docker run --env-file` keeps quotes as part of the value"

@Suite("EnvFileClaimKit - what an answer says about env-file syntax")
struct EnvFileCheckStageTests {
    @Test("quotes and a comment said to be stripped by docker run get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.envFileNote)
        #expect(note.hasPrefix("Env-file check: " + commentNote))
        #expect(note.contains(quotesNote))
        #expect(note.contains("`DB_PASS` is `\"s3cret\" # rotated monthly`"))
        guard case let .ran(detail)? = trace.outcome(for: .envFileCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 3 claim(s), 3 wrong, 0 caution; "))
        let stages = trace.records.map(\.stage)
        let envStage = try #require(stages.firstIndex(of: .envFileCheck))
        let buildStage = try #require(stages.firstIndex(of: .buildCheck))
        #expect(envStage > buildStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.envFileNote == reviewed.envFileNote)
        #expect(bubble.reviewNotes.map(\.id) == ["envFileNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "`docker run --env-file` keeps everything after the `=`, so `DB_PASS` is "
            + "`\"s3cret\" # rotated monthly`, quotes and comment included. Put the comment on its own line."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.envFileNote == nil)
        #expect(trace.outcome(for: .envFileCheck) == .noOp(reason: "verified: 2 claim(s), 0 wrong, 0 caution"))
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("the answer's own env file is checked for the parser that reads it")
    func ownFileProblems() async throws {
        let answer = "For `docker run --env-file`, write it like this:\n```env\nexport DB_PASS=s3cret\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I pass DB_PASS with docker run --env-file?")])
        let note = try #require(reviewed.envFileNote)
        #expect(note.contains("variable 'export DB_PASS' contains whitespaces"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let first = "`docker run --env-file` strips the quotes."
        let messages = [user(question), assistant(first), user("Are you sure?")]
        let (reviewed, trace) = await review("Yes, `docker run --env-file` strips the quotes.", messages: messages)
        #expect(reviewed.envFileNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .envFileCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Node dotenv, Xcode, python-dotenv, a shell and later turns in other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            "Node's `dotenv` keeps the quotes in older versions, and `#` starts a comment.",
            "In an `.xcconfig`, quotes are kept literally and `//` starts a comment.",
            "`load_dotenv()` from python-dotenv expands `${VAR}` and strips the quotes.",
            "`source .env` runs the file as shell, so the shell removes the quotes before Docker runs.",
            "The capital of France is Paris."
        ]
        for answer in answers {
            let (reviewed, trace) = await review(answer, messages: [user("A question about .env files")])
            #expect(reviewed.envFileNote == nil, "\(answer)")
            #expect(trace.outcome(for: .envFileCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I set a build setting in Xcode?")]
        let (reviewed, _) = await review("Quotes are kept in Build Settings values.", messages: later)
        #expect(reviewed.envFileNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkEnvFiles(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .envFileCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
