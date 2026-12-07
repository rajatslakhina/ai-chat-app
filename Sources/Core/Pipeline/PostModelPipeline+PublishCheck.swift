import ComposePublishClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about publishing ports with Docker Compose holds, by Docker Compose
    /// 2.32.4 and Engine 27.4.
    ///
    /// Answers about reaching a container from the host or a phone get specific things wrong: replicas said
    /// to share one fixed host port behind Docker's load balancing (the second fails with "port is already
    /// allocated"), `127.0.0.1:8080:80` said to be reachable from other machines (only from the host), an
    /// entry without a suffix said to publish TCP and UDP (TCP only), `docker compose run` said to publish
    /// the service's `ports:` (only with `--service-ports`), `restart` said to apply an edited mapping (it
    /// keeps the old one), a container-only entry said to keep its number on the host (it gets a random
    /// port), and `ports:` entries compose refuses or `up` fails on. After `networkCheck`, on the text the
    /// user will see. Addresses, mapping sides and `expose` stay with `composeCheck`, ports across override
    /// files with `mergeCheck`, ports under `network_mode: host` with `networkCheck`: one mistake, one note.
    ///
    /// Earlier answers are replayed through one `PublishLedger`, each with its question, so a file or a
    /// `ports:` entry shown earlier counts, a claim stated again after a note is marked, and a later turn
    /// that is not about publishing ports with Compose keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Docker does. The note stays out of the text, the
    /// cache and the history.
    static func checkPublishing(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.publishCheck, .skipped(reason: reason))
            return review
        }
        let ledger = PublishLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.publishCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.publishCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.publishNote = "Port check: " + corrections + again
        return flagged
    }
}
