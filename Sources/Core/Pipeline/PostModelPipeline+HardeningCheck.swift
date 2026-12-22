import ComposeHardeningClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about a Docker Compose service's hardening keys holds, by 56 cases
    /// measured on Compose 2.32.4 and Engine 27.4 (a probe inside each container read its capabilities,
    /// `NoNewPrivs`, writable paths and whether it could bind port 80).
    ///
    /// Answers about hardening a service often get the basics wrong: on Docker's default network a non-root
    /// user can bind port 80 without `NET_BIND_SERVICE`; under `read_only: true`, `/tmp` is read-only too;
    /// root gets 14 capabilities by default, not all of them; `no-new-privileges` drops no capability;
    /// `cap_add: [ALL]` is not `privileged: true`; `docker compose exec` runs as the service's `user:`. The
    /// answer's own compose file is checked the way Compose and the Engine checked it (`user: 1000` unquoted,
    /// `- no-new-privileges: true` as a mapping, `cap_add` as a string, unknown capabilities). Last of the
    /// container stages, after `loggingCheck`, on the text the user will see. Mount options stay with
    /// `volumeCheck`, YAML scalars with `yamlCheck` and `init:` with `stopCheck`: one mistake, one note.
    ///
    /// Earlier answers are replayed through one `HardeningLedger`, each with its question, so a claim stated
    /// again after a note is marked, and a later turn that is not about hardening keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose and Docker do. The note stays out of the
    /// text, the cache and the history.
    static func checkHardening(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.hardeningCheck, .skipped(reason: reason))
            return review
        }
        let ledger = HardeningLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.hardeningCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.hardeningCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.hardeningNote = "Hardening check: " + corrections + again
        return flagged
    }
}
