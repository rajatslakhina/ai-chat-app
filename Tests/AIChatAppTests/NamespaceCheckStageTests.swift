import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let question = """
We want a `py-spy` profiler sidecar that can see our API's processes and scrape its metrics on \
`localhost:9100`, and a video worker that shares the API's `/dev/shm` for frames. How should the \
`compose.yaml` wire them?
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

private let wrongAnswer = """
Give the profiler sidecar `pid: "service:api"`: it shares the API's network too, so it can scrape \
`localhost:9100`. The video worker joins with `ipc: "service:api"`.

```yaml
services:
  api:
    image: myorg/api:2.3
  profiler:
    image: myorg/py-spy:0.4
    pid: "service:api"
  video:
    image: myorg/frames:1.1
    ipc: "service:api"
    shm_size: 1g
```

`shm_size: 1g` on the video sidecar with `ipc: "service:api"` gives it a 1 GB `/dev/shm`.
"""

@Suite("ComposeNamespaceClaimKit - what an answer says about a service's pid, ipc, uts and cgroup keys")
struct NamespaceCheckStageTests {
    @Test("a shared network, a donor that is not shareable and the joiner's shm_size get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.namespaceNote)
        #expect(note.hasPrefix("Namespace check: "))
        #expect(note.contains("share only that namespace, not the network"))
        #expect(note.contains("`video` joins `api`'s IPC namespace, but `api` does not set `ipc: shareable`"))
        #expect(note.contains("`shm_size` on a service with `ipc: \"service:x\"` has no effect"))
        guard case let .ran(detail)? = trace.outcome(for: .namespaceCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 3 claim(s), 3 wrong; "))
        let stages = trace.records.map(\.stage)
        let namespaceStage = try #require(stages.firstIndex(of: .namespaceCheck))
        let kernelStage = try #require(stages.firstIndex(of: .kernelCheck))
        #expect(namespaceStage > kernelStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.namespaceNote == reviewed.namespaceNote)
        #expect(bubble.reviewNotes.map(\.id) == ["namespaceNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = """
        `pid: "service:api"` doesn't share the network, so the profiler sidecar reaches the metrics at \
        `api:9100` instead. `ipc: "service:api"` needs `ipc: shareable` on the API, and the size of \
        `/dev/shm` comes from the API: `shm_size` on the video sidecar with `ipc: "service:api"` is ignored.

        ```yaml
        services:
          api:
            image: myorg/api:2.3
            ipc: shareable
            shm_size: 1g
          profiler:
            image: myorg/py-spy:0.4
            pid: "service:api"
          video:
            image: myorg/frames:1.1
            ipc: "service:api"
        ```

        With `pid: "service:api"`, the profiler sidecar sees the API's processes.
        """
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.namespaceNote == nil)
        if case .noOp? = trace.outcome(for: .namespaceCheck) {} else { Issue.record("expected a no-op") }
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("recreating the donor alone, and what docker compose config catches, are checked")
    func followUp() async throws {
        let asked = "If we redeploy the API with `docker compose up -d --force-recreate api`, does the profiler "
            + "keep working? And does `docker compose config` catch a bad `pid:` value before we push?"
        let answer = "Yes: `--force-recreate api` recreates the profiler sidecar too, so it keeps sharing the new "
            + "API's PID namespace. And `docker compose config` catches a bad `pid:` value such as `pid: shared`, "
            + "so CI stops it."
        let (reviewed, trace) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.namespaceNote)
        #expect(note.contains("`docker compose up -d --force-recreate x` recreates only x"))
        #expect(note.contains("`docker compose config` passes `pid: shared`"))
        guard case let .ran(detail)? = trace.outcome(for: .namespaceCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
    }

    @Test("the answer's own compose file is checked")
    func ownFile() async throws {
        let answer = "Use the host's hostname:\n```yaml\nservices:\n  agent:\n    image: myorg/agent:1\n"
            + "    uts: host\n    hostname: agent-1\n```"
        let asked = "How do I give a Compose service the host's UTS namespace?"
        let (reviewed, _) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.namespaceNote)
        #expect(note.contains("`agent` sets `hostname:` with `uts: host`"))
    }

    @Test("a short no to a yes/no question is read, and a claim stated again after a note is marked")
    func repliesAndRepeats() async {
        let asked = "Does `ipc: \"service:app\"` need `ipc: shareable` on the app in Docker Compose?"
        let (reviewed, _) = await review("No.", messages: [user(asked)])
        #expect(reviewed.namespaceNote?.contains("`ipc: \"service:x\"` needs `ipc: shareable` on x") == true)
        let messages = [user(question), assistant(wrongAnswer), user("Thanks, anything else?")]
        let (again, trace) = await review("Again: `pid: \"service:api\"` shares the API's network too.",
                                          messages: messages)
        #expect(again.namespaceNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .namespaceCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Kubernetes, docker run, nsenter, network_mode, DNS names, history and plain talk stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            ("In Kubernetes, `shareProcessNamespace: true` shares the PID namespace in a pod.",
             "How do containers in a pod share processes?"),
            ("With `docker run --pid container:app`, the container joins the app's PID namespace.",
             "Can docker run share a PID namespace?"),
            ("Use `nsenter -t <pid> -p` to enter the namespace from the host.", "How do I debug from the host?"),
            ("`network_mode: \"service:app\"` shares the network namespace and `localhost`.",
             "How do two Compose services share localhost?"),
            ("The API reaches Postgres at the hostname `db`, which is the service name.",
             "How does my API find Postgres in Docker Compose?"),
            ("Older Docker versions defaulted to a shareable IPC mode.", "Did Docker change the IPC default?"),
            ("Without `pid: \"service:app\"`, each service has its own PID namespace.",
             "Do Compose services share a PID namespace by default?"),
            ("`strace -p` needs `SYS_PTRACE`, which Docker leaves out.",
             "Can my Compose sidecar strace the app?"),
            ("Even with `cap_drop: [ALL]`, root in the sidecar can still signal the app's processes.",
             "Does cap_drop stop a pid-sharing Compose sidecar from signalling?"),
            ("The CI job restarted the API twice, so we added a healthcheck.", "Why did CI restart the API?"),
            ("The capital of France is Paris.", "A question")
        ]
        for (answer, asked) in answers {
            let (reviewed, trace) = await review(answer, messages: [user(asked)])
            #expect(reviewed.namespaceNote == nil, "\(answer)")
            guard case .noOp? = trace.outcome(for: .namespaceCheck) else {
                Issue.record("expected a no-op for \(answer)")
                continue
            }
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I rename an Xcode target?")]
        let (reviewed, _) = await review("Select the target and press Return to rename it.", messages: later)
        #expect(reviewed.namespaceNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkNamespaces(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .namespaceCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
