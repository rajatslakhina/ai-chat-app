import Foundation
import GuardrailKit
import ProviderGatewayKit
import Testing
@testable import AIChatApp

private let question = """
Our VM's disk filled with `api` container logs. We run `docker compose up -d` and send the logs to Graylog with \
the `gelf` driver. How do we cap the logs, and will `docker logs` still work?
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

private let wrongAnswer = "Docker rotates `json-file` logs at 10 MB by default, so the `gelf` driver must have filled "
    + "the disk. With `gelf`, `docker logs` doesn't work anymore. After adding `max-size`, `docker compose restart` "
    + "applies the new log settings."

@Suite("ComposeLoggingClaimKit - what an answer says about a Compose service's logging")
struct LoggingCheckStageTests {
    @Test("default rotation, docker logs with gelf and restart get one note, last in review")
    func wrongAnswerGetsANote() async throws {
        let (reviewed, trace) = await review(wrongAnswer)
        #expect(reviewed.publishableText == wrongAnswer)
        let note = try #require(reviewed.loggingNote)
        #expect(note.hasPrefix("Logging check: "))
        #expect(note.contains("The default `json-file` setup does not rotate"))
        #expect(note.contains("still read a container that logs to `syslog`, `gelf` or `fluentd`"))
        #expect(note.contains("`docker compose restart` keeps the old container"))
        guard case let .ran(detail)? = trace.outcome(for: .loggingCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 3 claim(s), 3 wrong; "))
        let stages = trace.records.map(\.stage)
        let loggingStage = try #require(stages.firstIndex(of: .loggingCheck))
        let resourcesStage = try #require(stages.firstIndex(of: .resourcesCheck))
        #expect(loggingStage > resourcesStage)
        // One mistake, one note: every other stage reads the same answer and stays quiet.
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.loggingNote == reviewed.loggingNote)
        #expect(bubble.reviewNotes.map(\.id) == ["loggingNote"])
    }

    @Test("the corrected answer stays quiet in every stage")
    func fixIsQuiet() async {
        let answer = "The default `json-file` driver does not rotate, so set `max-size` and `max-file` on it; the "
            + "`gelf` driver refuses them. `docker logs` still works with `gelf` thanks to dual logging. After "
            + "editing `logging:`, `docker compose up -d` recreates the container with the new settings."
        let (reviewed, trace) = await review(answer)
        #expect(reviewed.loggingNote == nil)
        if case .noOp? = trace.outcome(for: .loggingCheck) {} else { Issue.record("expected a no-op") }
        var bubble = ChatBubble(role: .assistant, text: reviewed.publishableText)
        bubble.applyReview(reviewed)
        #expect(bubble.reviewNotes.isEmpty)
    }

    @Test("quoting and a top-level logging block are checked")
    func quotingAndTopLevel() async throws {
        let asked = "Do we have to quote `max-file: 3`, and can one `logging:` block at the top of the file cover "
            + "every service?"
        let answer = "Log option values must be quoted strings, so write `max-file: \"3\"`. A top-level `logging:` "
            + "block applies to every service."
        let (reviewed, trace) = await review(answer, messages: [user(asked)])
        let note = try #require(reviewed.loggingNote)
        #expect(note.contains("A bare number such as `max-file: 3` is accepted"))
        #expect(note.contains("at the top of the file Compose refuses it"))
        guard case let .ran(detail)? = trace.outcome(for: .loggingCheck) else {
            Issue.record("expected the stage to run")
            return
        }
        #expect(detail.hasPrefix("wrong: 2 claim(s), 2 wrong; "))
    }

    @Test("the answer's own compose file is checked")
    func ownFile() async throws {
        let answer = "Cap it like this:\n```yaml\nservices:\n  api:\n    image: myorg/api:2.3\n    logging:\n"
            + "      driver: syslog\n      options:\n        max-size: \"10m\"\n```"
        let (reviewed, _) = await review(answer, messages: [user("How do I cap container logs in docker compose?")])
        let note = try #require(reviewed.loggingNote)
        #expect(note.contains("`max-size` is refused by the `syslog` driver"))
    }

    @Test("history is replayed, and a claim stated again after a note is marked")
    func historyMarksRepeats() async {
        let messages = [user(question), assistant(wrongAnswer), user("Thanks, anything else?")]
        let (reviewed, trace) = await review("Again: with `gelf`, `docker logs` doesn't work.", messages: messages)
        #expect(reviewed.loggingNote?.hasSuffix("An earlier answer in this chat stated the same claim.") == true)
        if case .ran? = trace.outcome(for: .loggingCheck) {} else { Issue.record("expected the stage to run") }
    }

    @Test("Kubernetes, app loggers, logrotate, restart policies, CI logs, history and other keys stay quiet")
    func otherTopicsAreQuiet() async {
        let answers = [
            ("Kubernetes keeps the previous container's logs, and `kubectl logs --previous` shows them.",
             "Where did my pod's logs go?"),
            ("Python's logging module rotates files with RotatingFileHandler when they reach maxBytes.",
             "How do I rotate my app's log file?"),
            ("logrotate rotates /var/log/nginx/*.log daily and keeps 7 old files.", "Host log rotation?"),
            ("The restart policy `unless-stopped` restarts the container after a reboot.", "Compose restart policy?"),
            ("The deploy job logs show `docker compose up -d` recreated the container.", "Why did the deploy change?"),
            ("Before Docker 20.10, `docker logs` didn't work with the `syslog` driver; now it reads the local cache.",
             "Does docker logs work with syslog?"),
            ("Yes, it restarts the container with the policy it already has.",
             "I set `restart: always` and `max-size: \"10m\"`. Does `docker compose restart` apply the new restart "
                + "policy?"),
            // Found after 1.0.0: true statements from the other side of a fact.
            ("`max-file` works together with `max-size`.", "How do I cap container logs in docker compose?"),
            ("`compress: \"true\"` works with `max-file: \"3\"`.", "How do I cap container logs in docker compose?"),
            ("If nothing in `logging:` changed, `docker compose up -d` keeps the same container.",
             "Does docker compose up -d recreate my container?"),
            ("The capital of France is Paris.", "A question")
        ]
        for (answer, asked) in answers {
            let (reviewed, trace) = await review(answer, messages: [user(asked)])
            #expect(reviewed.loggingNote == nil, "\(answer)")
            guard case .noOp? = trace.outcome(for: .loggingCheck) else {
                Issue.record("expected a no-op for \(answer)")
                continue
            }
        }
        let later = [user(question), assistant(wrongAnswer), user("Now, how do I rename an Xcode target?")]
        let (reviewed, _) = await review("Select the target and press Return to rename it.", messages: later)
        #expect(reviewed.loggingNote == nil)
    }

    @Test("a withheld answer is not checked")
    func withheldIsSkipped() async {
        let refusal = Refusal(stage: .guardrailOutput, headline: "Withheld", explanation: "x", recovery: nil)
        let withheld = AnswerReview(
            publishableText: "", wasModified: true, groundedFraction: nil, claimCount: 0, refusal: refusal
        )
        var trace = PipelineTrace()
        let result = await PostModelPipeline.checkLogging(withheld, messages: [user(question)], trace: &trace)
        #expect(result == withheld)
        #expect(trace.outcome(for: .loggingCheck)
            == .skipped(reason: "the answer was withheld, so there is nothing to check"))
    }
}
