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
  db:
    image: postgres:18
    profiles: [dev]
  adminer:
    image: adminer:4
    profiles: [debug]
    depends_on: [db]
```
"""
private let question = "How do I start `adminer`?\n" + file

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

private let wrongAnswer = "Run `docker compose --profile debug up` to start `adminer`. `--profile debug` starts only "
    + "the services in the `debug` profile. Compose also enables the profiles of its dependencies, so `db` is pulled in."
private let refusedNote = "On this file `docker compose --profile debug up` is refused"
private let onlyNote = "`--profile` adds services, it does not select them"

@Suite("ComposeProfileClaimKit - what an answer says compose profiles start, on the chat's file")
struct ProfileCheckStageTests {
    @Test("a refused command, `--profile` read as a filter and dependency profiles get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.profileNote)
        #expect(note.hasPrefix("Profile check: " + refusedNote))
        #expect(note.contains(onlyNote))
        #expect(note.contains("never its dependencies'"))
        guard case let .ran(detail)? = trace.outcome(for: .profileCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 3 claim(s), 3 wrong, 0 caution; "))
        let stages = trace.records.map(\.stage)
        let profileStage = try #require(stages.firstIndex(of: .profileCheck))
        let secretStage = try #require(stages.firstIndex(of: .secretCheck))
        #expect(profileStage > secretStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.profileNote == reviewed.profileNote)
        #expect(bubble.reviewNotes.map(\.id) == ["profileNote"])
    }

    @Test("the corrected answer stays quiet")
    func fixIsQuiet() async {
        let answer = "`docker compose up` starts `web` and nothing else, because `db` and `adminer` have profiles. "
            + "Naming a profiled service starts it without `--profile`, but compose never enables the profiles of "
            + "its dependencies: `docker compose up adminer` fails with `no such service: db`. Run "
            + "`docker compose --profile dev --profile debug up` to start `adminer` with `db`; `--profile` takes one "
            + "name, so repeat the flag."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.profileNote == nil)
        #expect(trace.outcome(for: .profileCheck) == .noOp(reason: "verified: 6 claim(s), 0 wrong, 0 caution"))
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("a shell block with `--profile dev,debug` gets the flag fix in the note")
    func commaFlagGetsTheFix() async {
        let answer = "Pass both names to one flag:\n```sh\ndocker compose --profile dev,debug up\n```"
        let (reviewed, _) = await review(answer, messages: [user(question)])
        #expect(reviewed.profileNote == "Profile check: `--profile dev,debug` enables one profile named "
            + "`dev,debug`, which no service has: repeat the flag (`--profile dev --profile debug`) or use "
            + "`COMPOSE_PROFILES=dev,debug`.")
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let first = "`--profile debug` starts only the services in the `debug` profile."
        let messages = [user(question), assistant(first), user("Are you sure?")]
        let (reviewed, trace) = await review("Yes: `--profile debug` starts only the services in the `debug` profile.",
                                             messages: messages)
        #expect(reviewed.profileNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .profileCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("AWS, Spring, shell profiles and other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            "Pass `--profile dev` to the AWS CLI, or set `AWS_PROFILE=dev`.",
            "In Spring Boot, `spring.profiles.active=dev` starts the dev profile.",
            "Add the export to `~/.bash_profile` so every new shell starts with it.",
            "The capital of France is Paris."
        ]
        for answer in answers {
            let (reviewed, trace) = await review(answer, messages: [user("A question about profiles")])
            #expect(reviewed.profileNote == nil, "\(answer)")
            #expect(trace.outcome(for: .profileCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
        }
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkProfiles(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .profileCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
