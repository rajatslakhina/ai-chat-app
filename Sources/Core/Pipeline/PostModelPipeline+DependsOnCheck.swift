import ComposeDependsOnClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says compose `depends_on` does holds, by Docker Compose 2.32.4 and the compose
    /// file the chat shows.
    ///
    /// Answers about `depends_on` get specific things wrong: `restart: true` said to restart the dependent
    /// when the dependency crashes (only `docker compose restart` and other explicit Compose operations
    /// count), a condition said to keep watching after startup (it is checked once), a finished one-shot job
    /// said to be skipped on the next `up` (it runs again), a service said to wait for a healthy dependency
    /// when its entry only waits for the container to start, and `depends_on` sections compose refuses (a
    /// list item with a `condition:` under it, a long-form entry without `condition`, `timeout:` under a
    /// dependency). After `profileCheck`, on the text the user will see: ComposeDependsOnClaimKit reads the
    /// compose file the chat shows and the answer's own compose file (a problem the question's file already
    /// has is quoted, not flagged). "`depends_on` waits until ready" and `service_healthy` without a
    /// healthcheck stay with `composeCheck`, and what a command starts with `profileCheck`: one mistake, one
    /// note.
    ///
    /// Earlier answers are replayed through one `DependsOnLedger`, each with its question, so a file shown
    /// earlier counts and a claim stated again after a note is marked. Sentences about Terraform, Kubernetes,
    /// systemd or CI pipelines, and statements where the Docker docs and Compose 2.32.4 disagree (whether
    /// recreating a dependency restarts dependents without `restart: true`), are left alone.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what compose does. The note stays out of the text, the
    /// cache and the history.
    static func checkDependsOn(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.dependsOnCheck, .skipped(reason: reason))
            return review
        }
        let ledger = DependsOnLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.dependsOnCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.dependsOnCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.dependsOnNote = "depends_on check: " + corrections + again
        return flagged
    }
}
