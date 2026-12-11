import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let question = """
I cloned our repo to `~/code/ShopAPI/` and my teammate cloned it to `~/work/ShopAPI/` on the same build host. \
The `compose.yaml`:

```yaml
services:
  web:
    image: nginx:1.27
  db:
    image: postgres:17
```

Every `docker compose up -d` from one of us restarts the other's containers. What are the containers called, \
and can `-p Shop` keep us apart?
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

private let wrongAnswer = "Compose names the project after the full path, so two checkouts never collide; your web "
    + "container is `shopapi_web_1`. `-p Shop` works too, because Compose lowercases it."

@Suite("ComposeProjectClaimKit - what an answer says about how Compose finds and names a project")
struct ProjectCheckStageTests {
    @Test("a shared project, v1 container names and a lowercased -p get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.projectNote)
        #expect(note.hasPrefix("Project check: "))
        #expect(note.contains("Two folders with the same name get the same project name"))
        #expect(note.contains("`shopapi-web-1`"))
        #expect(note.contains("`Shop` is refused"))
        guard case let .ran(detail)? = trace.outcome(for: .projectCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 3 claim(s), 3 wrong; "))
        let stages = trace.records.map(\.stage)
        let projectStage = try #require(stages.firstIndex(of: .projectCheck))
        let envStage = try #require(stages.firstIndex(of: .envFileCheck))
        #expect(projectStage > envStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.projectNote == reviewed.projectNote)
        #expect(bubble.reviewNotes.map(\.id) == ["projectNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "Both clones are folders named `ShopAPI`, so both get the project `shopapi` and share "
            + "containers: the web container is `shopapi-web-1` for both of you. `-p Shop` is refused with "
            + "`invalid project name`; give each clone its own lowercase name, for example "
            + "`docker compose -p shopapi-alice up -d`."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.projectNote == nil)
        if case .noOp? = trace.outcome(for: .projectCheck) {} else { Issue.record("expected a no-op") }
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("the answer's own COMPOSE_FILE line is checked")
    func ownCommand() async throws {
        let answer = "Add the second file like this:\n```bash\nexport COMPOSE_FILE=compose.yaml,compose.ci.yaml\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I add compose.ci.yaml with docker compose?")])
        let note = try #require(reviewed.projectNote)
        #expect(note.contains("separate the files with `:`"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let first = "`name:` overrides `COMPOSE_PROJECT_NAME`."
        let messages = [user("Which wins for the docker compose project name?"), assistant(first),
                        user("Are you sure?")]
        let (reviewed, trace) = await review("Yes, `name:` overrides `COMPOSE_PROJECT_NAME`.", messages: messages)
        #expect(reviewed.projectNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .projectCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Xcode, npm, Kubernetes, Jetpack Compose and later turns in other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            "The Xcode project name comes from the `.xcodeproj` file, not from the folder.",
            "The npm package name must be lowercase and is refused otherwise.",
            "A Kubernetes namespace overrides the default namespace in `kubectl`.",
            "In Jetpack Compose, `name` parameters are just strings.",
            "The capital of France is Paris."
        ]
        for answer in answers {
            let (reviewed, trace) = await review(answer, messages: [user("A question about project names")])
            #expect(reviewed.projectNote == nil, "\(answer)")
            #expect(trace.outcome(for: .projectCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong"))
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I rename an Xcode target?")]
        let (reviewed, _) = await review("Select the target and press Return to rename it.", messages: later)
        #expect(reviewed.projectNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkProjects(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .projectCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
