import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let question = """
We're hardening our `api` service for a security review: run it as a non-root user, make the filesystem read-only \
and drop capabilities. The app writes temp files to `/tmp` and listens on port 80. What should `compose.yaml` look \
like?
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
A non-root user can't bind port 80, so the app needs `NET_BIND_SERVICE` back after the drop. With \
`read_only: true`, `/tmp` stays writable, so your temp files keep working.

```yaml
services:
  api:
    image: myorg/api:2.3
    user: 1000
    read_only: true
    cap_drop: [ALL]
    cap_add: [NET_BIND_SERVICE]
    security_opt:
      - no-new-privileges: true
```

`no-new-privileges` also drops root's capabilities, so `cap_drop` is only a second layer.
"""

@Suite("ComposeHardeningClaimKit - what an answer says about a Compose service's hardening keys")
struct HardeningCheckStageTests {
    @Test("port 80, /tmp under read_only, no-new-privileges and the file's two refusals get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.hardeningNote)
        #expect(note.hasPrefix("Hardening check: "))
        #expect(note.contains("a non-root user can bind port 80"))
        #expect(note.contains("`/tmp` is read-only as well"))
        #expect(note.contains("is a YAML mapping, and Compose refuses it"))
        #expect(note.contains("`user: 1000` is refused by Compose"))
        #expect(note.contains("`no-new-privileges` does not drop any capability"))
        guard case let .ran(detail)? = trace.outcome(for: .hardeningCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 5 claim(s), 5 wrong; "))
        let stages = trace.records.map(\.stage)
        let hardeningStage = try #require(stages.firstIndex(of: .hardeningCheck))
        let loggingStage = try #require(stages.firstIndex(of: .loggingCheck))
        #expect(hardeningStage > loggingStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.hardeningNote == reviewed.hardeningNote)
        #expect(bubble.reviewNotes.map(\.id) == ["hardeningNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = """
        On Docker's default network a non-root user can bind port 80 without `NET_BIND_SERVICE`: the Engine sets \
        `ip_unprivileged_port_start` to 0 in the container. Under `read_only: true`, `/tmp` is read-only too, so \
        mount a tmpfs there.

        ```yaml
        services:
          api:
            image: myorg/api:2.3
            user: "1000:1000"
            read_only: true
            tmpfs:
              - /tmp:size=64m
            cap_drop: [ALL]
            security_opt:
              - no-new-privileges:true
        ```

        `no-new-privileges` doesn't remove any capabilities; `cap_drop: [ALL]` takes care of those.
        """
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.hardeningNote == nil)
        if case .noOp? = trace.outcome(for: .hardeningCheck) {} else { Issue.record("expected a no-op") }
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("cap_add: [ALL] against privileged, and exec's user, are checked")
    func followUp() async throws {
        let asked = "For a debug container, does `cap_add: [ALL]` give us the same as `privileged: true`? And will "
            + "`docker compose exec` drop us into the `api` container as root?"
        let answer = "Yes, `cap_add: [ALL]` is the same as `privileged: true`. `docker compose exec` always runs as "
            + "root, whatever `user:` says."
        let (reviewed, trace) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.hardeningNote)
        #expect(note.contains("`cap_add: [ALL]` is not `privileged: true`"))
        #expect(note.contains("runs as the service's `user:` by default"))
        guard case let .ran(detail)? = trace.outcome(for: .hardeningCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
    }

    @Test("the answer's own compose file is checked")
    func ownFile() async throws {
        let answer = "Add the capability:\n```yaml\nservices:\n  api:\n    image: myorg/api:2.3\n"
            + "    cap_add: NET_ADMIN\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I give a compose service NET_ADMIN?")])
        let note = try #require(reviewed.hardeningNote)
        #expect(note.contains("`cap_add: NET_ADMIN` is refused by Compose (\"must be a list\")"))
    }

    @Test("a short yes to a yes/no question is read, and a claim stated again after a note is marked")
    func repliesAndRepeats() async {
        let asked = "Does `no-new-privileges` drop root's capabilities in a Compose service?"
        let (reviewed, _) = await review("Yes, all of them.", messages: [user(asked)])
        #expect(reviewed.hardeningNote?.contains("does not drop any capability") == true)
        let messages = [user(question), assistant(wrongAnswer), user("Thanks, anything else?")]
        let (again, trace) = await review("Again: `no-new-privileges` drops root's capabilities.", messages: messages)
        #expect(again.hardeningNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .hardeningCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Kubernetes, Dockerfiles, systemd, docker run, the host, history, conditional and two-topic replies stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            ("In Kubernetes, `readOnlyRootFilesystem: true` makes the root filesystem read-only for every user.",
             "How do I make my pod's filesystem read-only?"),
            ("The Dockerfile's `USER app` line needs the user created first with useradd.",
             "Why does my Dockerfile USER fail?"),
            ("systemd's CapabilityBoundingSet limits what the service can do on the host.", "Harden a systemd unit?"),
            ("Use `setcap cap_net_bind_service=+ep` on the binary so a host user can bind port 80.",
             "How do I let my host app bind port 80?"),
            ("With `docker run --read-only`, /tmp is read-only too unless you add `--tmpfs /tmp`.",
             "Does docker run --read-only cover /tmp?"),
            ("Before Docker 20.10 a non-root user couldn't bind port 80 in a container.",
             "Could a non-root container bind port 80 in old Docker versions?"),
            ("Yes, if the binary has file capabilities.",
             "Does `cap_add` give a non-root Compose user a capability?"),
            ("Both.", "Should I use `read_only: true` or a tmpfs for `/tmp` in Compose?"),
            ("A privileged container can remount `/` read-write, so `read_only: true` doesn't protect it.",
             "Does read_only protect a privileged Compose container?"),
            ("After `cap_drop: [ALL]`, root can still write to files it owns.", "What can root do after cap_drop ALL?"),
            ("The CI job runs the stack as root and caches the build.", "Why is the CI job slow?"),
            // Found after 1.0.0: a lead that negates the setting says nothing about it.
            ("Without `read_only: true`, `/tmp` is writable.", "Is /tmp writable in a Compose service?"),
            ("If `user:` isn't set, `docker compose exec` runs as root.", "Which user does docker compose exec use?"),
            ("With `privileged: false`, `cap_drop: [ALL]` removes every capability.",
             "Does cap_drop ALL work in a Compose service?"),
            ("The capital of France is Paris.", "A question")
        ]
        for (answer, asked) in answers {
            let (reviewed, trace) = await review(answer, messages: [user(asked)])
            #expect(reviewed.hardeningNote == nil, "\(answer)")
            guard case .noOp? = trace.outcome(for: .hardeningCheck) else {
                Issue.record("expected a no-op for \(answer)")
                continue
            }
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I rename an Xcode target?")]
        let (reviewed, _) = await review("Select the target and press Return to rename it.", messages: later)
        #expect(reviewed.hardeningNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkHardening(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .hardeningCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
