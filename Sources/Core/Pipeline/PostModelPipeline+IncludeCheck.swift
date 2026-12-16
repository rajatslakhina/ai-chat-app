import ComposeIncludeClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about Docker Compose's top-level `include:` holds, by 53 cases measured
    /// on Compose 2.32.4.
    ///
    /// Answers about splitting a compose file into per-team files often get the rules wrong: redefining an
    /// included service in the main file stops Compose with "conflicts with imported resource" instead of
    /// overriding it; relative paths resolve from the included file's folder; the included `.env` fills
    /// only that file; an include's `env_file:` replaces that `.env`; a missing file stops Compose, and
    /// `required: false` or `env-file:` in an include item is ignored without a word. Last of the container
    /// stages, after `projectCheck`, on the text the user will see. How `-f` files merge stays with
    /// `mergeCheck` and how Compose finds and names the project with `projectCheck`: one mistake, one note.
    ///
    /// Earlier answers are replayed through one `IncludeLedger`, each with its question, so a claim stated
    /// again after a note is marked, and a later turn that is not about `include:` keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose does. The note stays out of the text,
    /// the cache and the history.
    static func checkIncludes(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.includeCheck, .skipped(reason: reason))
            return review
        }
        let ledger = IncludeLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.includeCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.includeCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.includeNote = "Include check: " + corrections + again
        return flagged
    }
}
