import ComposeProjectClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about how Docker Compose finds and names a project holds, by 107 cases
    /// measured on Compose 2.32.4.
    ///
    /// Answers about containers that keep restarting each other, or a `.env` that stopped applying, often
    /// get the rules wrong: `-p MyApp` is refused, not lowercased; `COMPOSE_PROJECT_NAME` beats the
    /// top-level `name:`; with `-f sub/compose.yaml` the `.env` in `sub/` is read, not the one where the
    /// command runs; `COMPOSE_FILE` splits on `:`; v2 names containers `<project>-<service>-1`. Last of the
    /// container stages, after `envFileCheck`, on the text the user will see. How `-f` files merge stays with
    /// `mergeCheck`, env-file syntax with `envFileCheck`, relative paths with `buildCheck` and `volumeCheck`:
    /// one mistake, one note.
    ///
    /// Earlier answers are replayed through one `ProjectLedger`, each with its question, so a claim stated
    /// again after a note is marked, and a later turn that is not about Compose projects keeps only such
    /// repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose does. The note stays out of the text,
    /// the cache and the history.
    static func checkProjects(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.projectCheck, .skipped(reason: reason))
            return review
        }
        let ledger = ProjectLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.projectCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.projectCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.projectNote = "Project check: " + corrections + again
        return flagged
    }
}
