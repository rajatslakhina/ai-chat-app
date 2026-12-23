import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let question = """
We're moving our search stack to Compose: Elasticsearch (it wants `vm.max_map_count` of 262144 and \
unlimited open files), a headless-Chrome PDF renderer, and a gateway that forks a worker per connection \
as root. What should the `compose.yaml` say about limits?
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
Add `vm.max_map_count: 262144` under `sysctls:` and Elasticsearch gets the value it wants in its own \
container. For Chrome, a bare `shm_size: 2048` means 2 GB of shared memory.

```yaml
services:
  search:
    image: elasticsearch:8.17.0
    ulimits:
      nofile: -1
      memlock:
        soft: -1
    sysctls:
      vm.max_map_count: 262144
  renderer:
    image: myorg/pdf-renderer:1.4
    shm_size: 2048
  gateway:
    image: myorg/gateway:3.0
    ulimits:
      nproc: 512
```

`nproc` caps the gateway too, even as root, so `nproc: 512` keeps a fork storm in check.
"""

@Suite("ComposeKernelClaimKit - what an answer says about a service's ulimits, sysctls and shm_size")
struct KernelCheckStageTests {
    @Test("shm_size bytes, nproc on root and the file's three problems get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.kernelNote)
        #expect(note.hasPrefix("Limits check: "))
        #expect(note.contains("A bare number in `shm_size` is bytes, not megabytes"))
        #expect(note.contains("`nofile: -1` (unlimited) makes the container fail to start"))
        #expect(note.contains("`memlock` needs both `soft` and `hard`"))
        #expect(note.contains("`vm.max_map_count` is host-wide"))
        #expect(note.contains("`nproc` does not limit a service that runs as root"))
        guard case let .ran(detail)? = trace.outcome(for: .kernelCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 5 claim(s), 5 wrong; "))
        let stages = trace.records.map(\.stage)
        let kernelStage = try #require(stages.firstIndex(of: .kernelCheck))
        let hardeningStage = try #require(stages.firstIndex(of: .hardeningCheck))
        #expect(kernelStage > hardeningStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.kernelNote == reviewed.kernelNote)
        #expect(bubble.reviewNotes.map(\.id) == ["kernelNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = """
        `vm.max_map_count` is host-wide: under `sysctls:` the container fails to start, so set it on \
        the Docker host. `nofile` can't be unlimited; give it a number such as 65536, which sets both \
        the soft and the hard limit. A bare number in `shm_size` is bytes, so write the unit.

        ```yaml
        services:
          search:
            image: elasticsearch:8.17.0
            ulimits:
              nofile: 65536
              memlock: -1
          renderer:
            image: myorg/pdf-renderer:1.4
            shm_size: 2gb
          gateway:
            image: myorg/gateway:3.0
            pids_limit: 512
        ```

        `nproc` doesn't limit a root service, so the gateway gets `pids_limit` instead.
        """
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.kernelNote == nil)
        if case .noOp? = trace.outcome(for: .kernelCheck) {} else { Issue.record("expected a no-op") }
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("sysctl -w inside the container, and what docker compose config catches, are checked")
    func followUp() async throws {
        let asked = "Can the gateway's entrypoint just run `sysctl -w net.core.somaxconn=4096` at startup? "
            + "And will `docker compose config` catch a `vm.*` sysctl before we deploy?"
        let answer = "Yes, root in the container can change `net.core.somaxconn` with `sysctl -w` at startup. "
            + "And `docker compose config` catches a `vm.*` sysctl, so CI will stop it before the deploy."
        let (reviewed, trace) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.kernelNote)
        #expect(note.contains("`/proc/sys` is read-only in a container"))
        #expect(note.contains("pass a soft limit above the hard one"))
        guard case let .ran(detail)? = trace.outcome(for: .kernelCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
    }

    @Test("the answer's own compose file is checked")
    func ownFile() async throws {
        let answer = "Redis wants overcommit:\n```yaml\nservices:\n  cache:\n    image: redis:7\n"
            + "    sysctls:\n      vm.overcommit_memory: 1\n```"
        let asked = "How do I set vm.overcommit_memory for Redis in Compose?"
        let (reviewed, _) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.kernelNote)
        #expect(note.contains("`vm.overcommit_memory` is host-wide"))
    }

    @Test("a short yes to a yes/no question is read, and a claim stated again after a note is marked")
    func repliesAndRepeats() async {
        let asked = "Does `nproc` limit a root service in Docker Compose?"
        let (reviewed, _) = await review("Yes.", messages: [user(asked)])
        #expect(reviewed.kernelNote?.contains("`nproc` does not limit a service that runs as root") == true)
        let messages = [user(question), assistant(wrongAnswer), user("Thanks, anything else?")]
        let (again, trace) = await review("Again: `nproc` limits root processes too.", messages: messages)
        #expect(again.kernelNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .kernelCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Kubernetes, limits.conf, systemd, docker run, the host, history and plain talk stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            ("In Kubernetes, `securityContext.sysctls` can only set safe sysctls.",
             "How do I set sysctls on a pod?"),
            ("Put `* soft nofile 65536` in `/etc/security/limits.conf` on the host.",
             "Raise open files for my user?"),
            ("Set `LimitNOFILE=1048576` in the dockerd systemd unit.", "How do I raise dockerd's open files?"),
            ("With `docker run --ulimit nofile=-1`, the container also fails to start.",
             "Can docker run take -1?"),
            ("On the host, `sysctl -w vm.max_map_count=262144` raises it right away.",
             "How do I raise vm.max_map_count for Elasticsearch in Docker Compose?"),
            ("Years ago `docker-compose` v1 had no `sysctls` key.", "Did old Compose support sysctls?"),
            ("Without `shm_size`, `/dev/shm` is 64 MB.", "How big is /dev/shm in a Compose service?"),
            ("Lowering both limits from inside the container works.",
             "Can a Compose service lower its ulimits?"),
            ("With `net.ipv4.ip_unprivileged_port_start: 1024`, a non-root user can't bind port 80.",
             "Does ip_unprivileged_port_start work under sysctls in Compose?"),
            ("Use `pids_limit` to cap a root service.",
             "How do I cap processes for a root Compose service?"),
            ("The CI job hit the hard limit on open files, so we raised it.", "Why did the CI job fail?"),
            ("The capital of France is Paris.", "A question")
        ]
        for (answer, asked) in answers {
            let (reviewed, trace) = await review(answer, messages: [user(asked)])
            #expect(reviewed.kernelNote == nil, "\(answer)")
            guard case .noOp? = trace.outcome(for: .kernelCheck) else {
                Issue.record("expected a no-op for \(answer)")
                continue
            }
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I rename an Xcode target?")]
        let (reviewed, _) = await review("Select the target and press Return to rename it.", messages: later)
        #expect(reviewed.kernelNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkKernel(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .kernelCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
