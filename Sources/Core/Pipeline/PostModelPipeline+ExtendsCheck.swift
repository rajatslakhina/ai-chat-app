import ComposeExtendsClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about a Docker Compose service's `extends:` holds, by 42 cases measured
    /// on Compose 2.32.4.
    ///
    /// Answers about sharing a service definition often repeat rules from old documentation or guess at the
    /// merge: `depends_on` is not inherited (so a service extending a base with `depends_on: [db]` starts
    /// without waiting); `command` replaces the base's rather than being appended; `environment` and
    /// `labels` merge key by key; a `.env` next to a base file in another folder is never read; an override
    /// of the base does not reach services extending it; `extends` is still supported. Last of the
    /// container stages, after `includeCheck`, on the text the user will see. How `-f` files merge stays
    /// with `mergeCheck`, `depends_on` start order with `dependsOnCheck`, and `include:` with `includeCheck`:
    /// one mistake, one note.
    ///
    /// Earlier answers are replayed through one `ExtendsLedger`, each with its question, so a claim stated
    /// again after a note is marked, and a later turn that is not about `extends:` keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose does. The note stays out of the text,
    /// the cache and the history.
    static func checkExtends(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.extendsCheck, .skipped(reason: reason))
            return review
        }
        let ledger = ExtendsLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.extendsCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.extendsCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.extendsNote = "Extends check: " + corrections + again
        return flagged
    }
}
