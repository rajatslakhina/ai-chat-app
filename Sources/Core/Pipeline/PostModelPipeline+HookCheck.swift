import ComposeHookClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about a Compose service's `post_start` and `pre_stop` hooks holds, by
    /// cases measured on Compose 2.32.4 and Engine 27.4 (each hook and the service's own command wrote its
    /// uid, capabilities, working directory, environment, whether SIGTERM had arrived and a timestamp into a
    /// volume; lifecycle cases counted which commands ran each hook).
    ///
    /// Answers about hooks often get them wrong: a hook runs as the service's `user:`, not as root; the
    /// entrypoint does not wait for `post_start`; a crash runs no `pre_stop`, and a restart under
    /// `restart: always` runs no `post_start` again; a string `command:` runs no shell. The answer's own
    /// compose file is checked the way Compose checked it. Last of the container stages, after
    /// `namespaceCheck`. Stop signals stay with `stopCheck`, a service's own `command:` with `commandCheck`,
    /// `cap_drop` and `read_only` on the container with `hardeningCheck`: one mistake, one note. What later
    /// Compose releases changed (restart and run running hooks, failing hooks, hook output) is not judged.
    ///
    /// Earlier answers are replayed through one `HookLedger`, each with its question, so a claim stated
    /// again after a note is marked, and a later turn that is not about hooks keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose does. The note stays out of the text,
    /// the cache and the history.
    static func checkHooks(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.hookCheck, .skipped(reason: reason))
            return review
        }
        let ledger = HookLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.hookCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.hookCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.hookNote = "Hook check: " + corrections + again
        return flagged
    }
}
