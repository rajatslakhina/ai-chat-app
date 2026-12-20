import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let question = """
Our `api` container keeps dying with exit code 137. We run plain `docker compose up` on one host, no Swarm. \
Where do the memory and CPU caps go, and does a memory limit stop the container from swapping?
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

private let wrongAnswer = "`docker compose up` ignores `deploy.resources.limits`: it only applies in Swarm mode, so "
    + "set `mem_limit` and `cpus` on the service instead. A memory limit also turns swap off, so the container "
    + "cannot page out."

@Suite("ComposeResourcesClaimKit - what an answer says about Compose resource limits")
struct ResourcesCheckStageTests {
    @Test("deploy limits said to need Swarm and swap said to be off get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.resourcesNote)
        #expect(note.hasPrefix("Resources check: "))
        #expect(note.contains("Plain `docker compose up` applies `deploy.resources.limits`"))
        #expect(note.contains("A memory limit alone does not turn swap off"))
        guard case let .ran(detail)? = trace.outcome(for: .resourcesCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
        let stages = trace.records.map(\.stage)
        let resourcesStage = try #require(stages.firstIndex(of: .resourcesCheck))
        let extendsStage = try #require(stages.firstIndex(of: .extendsCheck))
        #expect(resourcesStage > extendsStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.resourcesNote == reviewed.resourcesNote)
        #expect(bubble.reviewNotes.map(\.id) == ["resourcesNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "Plain `docker compose up` applies `deploy.resources.limits`, so put the caps there. A memory "
            + "limit alone does not turn swap off; set `memswap_limit` equal to the limit if you want no swap."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.resourcesNote == nil)
        if case .noOp? = trace.outcome(for: .resourcesCheck) {} else { Issue.record("expected a no-op") }
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("both forms set and reservations are checked")
    func bothFormsAndReservations() async throws {
        let asked = "We still have `mem_limit: 1g` next to a `512M` deploy limit, and a 1g memory reservation. Which "
            + "limit applies, and is the reserved memory set aside for `api`?"
        let answer = "When both are set, `deploy.resources.limits.memory` takes precedence over `mem_limit`, so "
            + "`api` gets 512M. The memory reservation guarantees `api` that 1g."
        let (reviewed, trace) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.resourcesNote)
        #expect(note.contains("can't set distinct values"))
        #expect(note.contains("sets nothing aside"))
        guard case let .ran(detail)? = trace.outcome(for: .resourcesCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
    }

    @Test("the answer's own compose file is checked")
    func ownFile() async throws {
        let answer = "Cap it like this:\n```yaml\nservices:\n  api:\n    image: myorg/api:2.3\n    mem_limit: 512Mi\n"
            + "    cpus: '50%'\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I limit memory in docker compose?")])
        let note = try #require(reviewed.resourcesNote)
        #expect(note.contains("`mem_limit: 512Mi` is refused"))
        #expect(note.contains("`cpus: '50%'` is refused"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let messages = [user(question), assistant(wrongAnswer), user("Thanks, anything else?")]
        let (reviewed, trace) = await review("Again: `docker compose up` ignores `deploy.resources.limits`.",
                                             messages: messages)
        #expect(reviewed.resourcesNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .resourcesCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Kubernetes, ECS, the JVM, Swarm placement, ulimits, deploy jobs, history and other keys stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            ("Kubernetes accepts `512Mi` and `500m` CPU, and a pod over its memory limit is OOMKilled.",
             "How do Kubernetes requests and limits work?"),
            ("In an ECS task definition, `memoryReservation` is a soft limit and `memory` is the hard limit.",
             "ECS memory vs memoryReservation?"),
            ("Set `-Xmx` below the container's memory limit; the JVM reads the cgroup limit.", "JVM heap in Docker?"),
            ("Deploy keys like `placement` are ignored by `docker compose up`.", "Swarm placement with Compose?"),
            ("`ulimits: nofile: 65536` raises the open-file limit for the container.", "Compose ulimits?"),
            // Found after 1.0.0: a deploy job, history, and a short reply to a question about another key.
            ("The deploy didn't work because the container ran out of memory.", "Why did my deploy fail?"),
            ("Before Compose V2, `deploy.resources` was ignored by `docker-compose up`.",
             "Does docker compose apply deploy limits?"),
            ("Yes, it is ignored after a manual stop.",
             "I set `mem_limit: 512m`. Is `restart: always` ignored after a manual stop?"),
            ("The capital of France is Paris.", "A question")
        ]
        for (answer, asked) in answers {
            let (reviewed, trace) = await review(answer, messages: [user(asked)])
            #expect(reviewed.resourcesNote == nil, "\(answer)")
            guard case .noOp? = trace.outcome(for: .resourcesCheck) else {
                Issue.record("expected a no-op for \(answer)")
                continue
            }
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I rename an Xcode target?")]
        let (reviewed, _) = await review("Select the target and press Return to rename it.", messages: later)
        #expect(reviewed.resourcesNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkResources(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .resourcesCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
