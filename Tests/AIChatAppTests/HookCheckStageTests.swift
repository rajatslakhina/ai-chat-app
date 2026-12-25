import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let question = """
Our `api` service runs as `user: "1000"`. We want a Compose `post_start` hook that fixes the ownership of \
`/data`, and a `pre_stop` hook that deregisters the API from Consul. How should the `compose.yaml` look?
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
Add a `post_start` hook: hooks run as root by default, so it can `chown` the volume, and the entrypoint \
waits until `post_start` has finished, so `/data` is ready before the server starts. The `pre_stop` hook \
also runs when the container crashes, so Consul never keeps a dead entry.

```yaml
services:
  api:
    image: myorg/api:4.1
    user: "1000"
    volumes:
      - data:/data
    post_start:
      - command: chown -R 1000:1000 /data && touch /data/.ready
    pre_stop:
      - command: ["/usr/local/bin/consul-deregister", "api"]
volumes:
  data:
```
"""

@Suite("ComposeHookClaimKit - what an answer says about a service's post_start and pre_stop hooks")
struct HookCheckStageTests {
    @Test("root by default, a waiting entrypoint, pre_stop on a crash and a shell string get one note, last")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.hookNote)
        #expect(note.hasPrefix("Hook check: "))
        #expect(note.contains("Without `user:`, a hook runs as the service's `user:`"))
        #expect(note.contains("The service's own command does not wait for `post_start`"))
        #expect(note.contains("`pre_stop` does not run when the container's command exits on its own or crashes"))
        #expect(note.contains("stops at `&&` and drops the rest"))
        guard case let .ran(detail)? = trace.outcome(for: .hookCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 4 claim(s), 4 wrong; "))
        let stages = trace.records.map(\.stage)
        let hookStage = try #require(stages.firstIndex(of: .hookCheck))
        let namespaceStage = try #require(stages.firstIndex(of: .namespaceCheck))
        #expect(hookStage > namespaceStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.hookNote == reviewed.hookNote)
        #expect(bubble.reviewNotes.map(\.id) == ["hookNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = """
        Hooks run as the service's user, so the `post_start` hook needs `user: root` to `chown` the volume. The \
        entrypoint does not wait for `post_start`: the server starts in parallel, so it must not depend on the \
        hook. `pre_stop` runs on `docker compose stop` and `down`; it is skipped when the container crashes, so \
        keep a Consul health check as well.

        ```yaml
        services:
          api:
            image: myorg/api:4.1
            user: "1000"
            volumes:
              - data:/data
            post_start:
              - command: ["sh", "-c", "chown -R 1000:1000 /data"]
                user: root
            pre_stop:
              - command: ["/usr/local/bin/consul-deregister", "api"]
        volumes:
          data:
        ```
        """
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.hookNote == nil)
        if case .noOp? = trace.outcome(for: .hookCheck) {} else { Issue.record("expected a no-op") }
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("an engine restart and the grace period are checked, and the corrected follow-up is quiet")
    func followUp() async throws {
        let asked = "If the API crashes and `restart: always` brings it back, does the `post_start` chown run "
            + "again? And does a slow `pre_stop` hook eat into the 10 s stop grace period?"
        let answer = "Yes: `post_start` runs again every time the container restarts under `restart: always`. "
            + "And the `pre_stop` hook counts against `stop_grace_period`, so a slow deregister leaves the "
            + "server less time to shut down."
        let (reviewed, trace) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.hookNote)
        #expect(note.contains("`post_start` does not run when the Engine restarts the container"))
        #expect(note.contains("does not come out of `stop_grace_period`"))
        guard case let .ran(detail)? = trace.outcome(for: .hookCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
        let fixed = "No: when `restart: always` brings the container back, Compose is not involved, so "
            + "`post_start` does not run again; `docker compose start` or a recreate runs it. And `pre_stop` "
            + "does not count against `stop_grace_period`: the stop signal comes after the hook, and the server "
            + "still gets its full 10 s."
        let (quiet, quietTrace) = await review(fixed, messages: [user(asked)])
        var bubble = ChatBubble(role: .assistant, text: quiet.publishableText)
        bubble.applyReview(quiet)
        #expect(bubble.reviewNotes.isEmpty)
        if case .noOp? = quietTrace.outcome(for: .hookCheck) {} else { Issue.record("expected a no-op") }
    }

    @Test("the answer's own compose file is checked")
    func ownFile() async throws {
        let answer = "Use the Kubernetes-style key:\n```yaml\nservices:\n  api:\n    image: myorg/api:1\n"
            + "    postStart:\n      - command: [\"/seed.sh\"]\n```"
        let asked = "How do I run a seed script after my Compose service starts, with a post_start hook?"
        let (reviewed, _) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.hookNote)
        #expect(note.contains("`postStart` is not a Compose key"))
    }

    @Test("a short yes to a yes/no question is read, and a claim stated again after a note is marked")
    func repliesAndRepeats() async {
        let asked = "Does `docker compose kill` run the `pre_stop` hook?"
        let (reviewed, _) = await review("Yes.", messages: [user(asked)])
        #expect(reviewed.hookNote?.contains("`docker compose kill` and `docker kill` do not run `pre_stop`") == true)
        let messages = [user(question), assistant(wrongAnswer), user("Thanks, anything else?")]
        let (again, trace) = await review("Again: the hook runs as root by default, so it can always chown.",
                                          messages: messages)
        #expect(again.hookNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .hookCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Kubernetes, git hooks, restart and run, failing hooks, pre_start, history and plain talk stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            ("In Kubernetes, a `postStart` hook runs as part of the container's start.",
             "How do Kubernetes lifecycle hooks work?"),
            ("A git pre-commit hook runs before every commit.", "How do I lint before commit?"),
            ("`docker compose restart` behaviour for hooks changed in later Compose releases.",
             "Does docker compose restart run my post_start hook?"),
            ("If the `post_start` hook fails, read its output with `docker compose logs`.",
             "My Compose post_start hook fails, how do I debug it?"),
            ("Compose 5.3 adds `pre_start` steps that run in their own container.",
             "What is pre_start in Docker Compose?"),
            ("Older Compose versions had no hooks at all, so we used an entrypoint script.",
             "How did people run setup before Compose hooks?"),
            ("The healthcheck runs `curl -f http://localhost:8080` every 10 seconds.",
             "How do I health-check my Compose API?"),
            ("The CI job restarted the API twice, so we added a healthcheck.", "Why did CI restart the API?"),
            ("The capital of France is Paris.", "A question")
        ]
        for (answer, asked) in answers {
            let (reviewed, trace) = await review(answer, messages: [user(asked)])
            #expect(reviewed.hookNote == nil, "\(answer)")
            guard case .noOp? = trace.outcome(for: .hookCheck) else {
                Issue.record("expected a no-op for \(answer)")
                continue
            }
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I rename an Xcode target?")]
        let (reviewed, _) = await review("Select the target and press Return to rename it.", messages: later)
        #expect(reviewed.hookNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkHooks(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .hookCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
