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
    networks: [front]
  api:
    build: .
    networks: [front, back]
  db:
    image: postgres:18
    networks: [back]
networks:
  front: {}
  back: {}
```
"""
private let question = "`web` can't reach `db` with this file. Why?\n" + file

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

private let wrongAnswer = "`web` can reach `db`, because `api` joins both networks. `depends_on` lets `web` reach "
    + "`db` across networks."
private let reachNote = "`web` and `db` share no network in this file"
private let dependencyNote = "Neither `depends_on` nor `links` connects networks"

@Suite("ComposeNetworkClaimKit - what an answer says about Compose networking, on the chat's file")
struct NetworkCheckStageTests {
    @Test("a wrong reach claim and depends_on as a connection get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.networkNote)
        #expect(note.hasPrefix("Network check: " + reachNote))
        #expect(note.contains(dependencyNote))
        guard case let .ran(detail)? = trace.outcome(for: .networkCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong, 0 caution; "))
        let stages = trace.records.map(\.stage)
        let networkStage = try #require(stages.firstIndex(of: .networkCheck))
        let stopStage = try #require(stages.firstIndex(of: .stopCheck))
        #expect(networkStage > stopStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.networkNote == reviewed.networkNote)
        #expect(bubble.reviewNotes.map(\.id) == ["networkNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "`web` and `db` share no network, so `web` can't reach `db`; Docker doesn't route between "
            + "networks through `api`. `depends_on` only orders startup and doesn't connect networks."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.networkNote == nil)
        #expect(trace.outcome(for: .networkCheck) == .noOp(reason: "verified: 3 claim(s), 0 wrong, 0 caution"))
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("the answer's own network settings are checked, and a fragment of the chat's file is not an error")
    func ownFileProblems() async throws {
        let answer = "Use this:\n```yaml\nservices:\n  worker:\n    network_mode: host\n    networks: [back]\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I put worker on the host network?")])
        let note = try #require(reviewed.networkNote)
        #expect(note.contains("mutually exclusive"))
        let fragment = "Change `web` to:\n```yaml\nservices:\n  web:\n    networks: [front, back]\n```"
        let (fixed, _) = await review(fragment)
        #expect(fixed.networkNote == nil)
    }

    @Test("ports and addresses are composeCheck's: this stage stays quiet")
    func portsAreLeftToTheirStage() async {
        let answer = "Inside the network `api` connects to `db:5432`, not to the published host port."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.networkNote == nil)
        #expect(trace.outcome(for: .networkCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let first = "`web` can reach `db`."
        let messages = [user(question), assistant(first), user("Are you sure?")]
        let (reviewed, trace) = await review("Again: `web` can reach `db`.", messages: messages)
        #expect(reviewed.networkNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .networkCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("app networking code, Kubernetes, docker run and later turns in other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            "URLSession can't reach the server unless the device is on a network with internet access.",
            "In Kubernetes, pods in the same namespace reach each other through Services.",
            "Containers started with `docker run` on the default bridge can't resolve each other by name.",
            "The capital of France is Paris."
        ]
        for answer in answers {
            let (reviewed, trace) = await review(answer, messages: [user("A question about networking")])
            #expect(reviewed.networkNote == nil, "\(answer)")
            #expect(trace.outcome(for: .networkCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do my iOS app's requests reach the API?")]
        let (reviewed, _) = await review("The app's network layer can reach `api` once the device is online.",
                                         messages: later)
        #expect(reviewed.networkNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkNetworks(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .networkCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
