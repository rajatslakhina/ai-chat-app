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
    ports:
      - "127.0.0.1:8080:80"
  dns:
    image: coredns/coredns:1.12.0
    ports:
      - "53:53"
```
"""
private let question = "I want three copies of `web` that I can open from my phone. Here's my compose file:\n" + file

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

private let wrongAnswer = "Run `docker compose up -d --scale web=3`: the replicas share host port 8080 and Docker "
    + "load-balances between them. `\"53:53\"` publishes both TCP and UDP."
private let replicaNote = "Only one container can hold a host port"
private let protocolNote = "One entry publishes one protocol"

@Suite("ComposePublishClaimKit - what an answer says about publishing ports with Compose")
struct PublishCheckStageTests {
    @Test("replicas on one host port and both protocols from one entry get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.publishNote)
        #expect(note.hasPrefix("Port check: " + replicaNote))
        #expect(note.contains(protocolNote))
        guard case let .ran(detail)? = trace.outcome(for: .publishCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong, 0 caution; "))
        let stages = trace.records.map(\.stage)
        let publishStage = try #require(stages.firstIndex(of: .publishCheck))
        let networkStage = try #require(stages.firstIndex(of: .networkCheck))
        #expect(publishStage > networkStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.publishNote == reviewed.publishNote)
        #expect(bubble.reviewNotes.map(\.id) == ["publishNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "Only one container can hold a host port, so the second replica fails with \"port is already "
            + "allocated\"; use `\"8080-8082:80\"` and each replica takes one free port from the range. Without a "
            + "suffix an entry is TCP only, so add `\"53:53/udp\"`."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.publishNote == nil)
        #expect(trace.outcome(for: .publishCheck) == .noOp(reason: "verified: 2 claim(s), 0 wrong, 0 caution"))
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("the answer's own ports: are checked")
    func ownFileProblems() async throws {
        let answer = "Use this docker compose file:\n```yaml\nservices:\n  web:\n    image: nginx\n    ports:\n"
            + "      - \"8080:80\"\n  admin:\n    image: nginx\n    ports:\n      - \"8080:80\"\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I run web and admin?")])
        let note = try #require(reviewed.publishNote)
        #expect(note.contains("port is already allocated"))
    }

    @Test("addresses and mapping sides are composeCheck's: this stage stays quiet")
    func addressesAreLeftToTheirStage() async {
        let answer = "Inside the network `api` connects to `db:5432`, not to the published host port."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.publishNote == nil)
        #expect(trace.outcome(for: .publishCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let first = "`docker compose run web` publishes the service's ports."
        let messages = [user(question), assistant(first), user("Are you sure?")]
        let (reviewed, trace) = await review("Yes, `docker compose run` publishes the ports.", messages: messages)
        #expect(reviewed.publishNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .publishCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("docker run, Kubernetes, app ports and later turns in other topics stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            "`docker run -p 127.0.0.1:8080:80 nginx` binds the port to loopback only.",
            "In Kubernetes, a NodePort Service publishes the port on every node.",
            "Point URLSession at your Mac's LAN address; the simulator shares the Mac's localhost.",
            "The capital of France is Paris."
        ]
        for answer in answers {
            let (reviewed, trace) = await review(answer, messages: [user("A question about ports")])
            #expect(reviewed.publishNote == nil, "\(answer)")
            #expect(trace.outcome(for: .publishCheck) == .noOp(reason: "noClaims: 0 claim(s), 0 wrong, 0 caution"))
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, which port does my iOS app use?")]
        let (reviewed, _) = await review("Your app talks to the API on port 443 over HTTPS.", messages: later)
        #expect(reviewed.publishNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkPublishing(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .publishCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
