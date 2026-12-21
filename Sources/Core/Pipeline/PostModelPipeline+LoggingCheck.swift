import ComposeLoggingClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about a Docker Compose service's `logging:` block holds, by 65 cases
    /// measured on Compose 2.32.4 and Engine 27.4 (`docker inspect` of each container's `LogConfig`,
    /// `docker logs` and `docker compose logs`).
    ///
    /// Answers about container logs filling a disk often get the basics wrong: the default `json-file`
    /// setup does not rotate at all; `docker logs` still reads a container that logs to `syslog`, `gelf`
    /// or `fluentd`; `max-size`, `max-file` and `compress` belong to `json-file` and `local` and the
    /// remote drivers refuse them; a bare number is accepted as an option value while an unquoted boolean
    /// is refused; `docker compose restart` keeps the old log settings and `docker compose up -d` recreates
    /// the container.
    /// The answer's own compose file is checked the way Compose and the Engine checked it. Last of the
    /// container stages, after `resourcesCheck`, on the text the user will see. YAML scalars stay with
    /// `yamlCheck`, restart policies with `restartCheck`, and images rebuilt or not with `buildCheck`: one
    /// mistake, one note.
    ///
    /// Earlier answers are replayed through one `LoggingLedger`, each with its question, so a claim stated
    /// again after a note is marked, and a later turn that is not about logging keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose and Docker do. The note stays out of the
    /// text, the cache and the history.
    static func checkLogging(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.loggingCheck, .skipped(reason: reason))
            return review
        }
        let ledger = LoggingLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.loggingCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.loggingCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.loggingNote = "Logging check: " + corrections + again
        return flagged
    }
}
