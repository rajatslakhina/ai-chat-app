import ComposeKernelClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about a Compose service's `ulimits`, `sysctls` and `shm_size` holds, by
    /// 92 cases measured on Compose 2.32.4 and Engine 27.4 (a probe inside each container read its limits,
    /// `/proc/sys`, `/dev/shm` and how many children it could fork).
    ///
    /// Answers about these keys often get them wrong: `vm.max_map_count` and `vm.overcommit_memory` cannot
    /// be set under `sysctls:` (the container fails to start); `nofile` cannot be `-1`; a bare
    /// `shm_size: 2048` is bytes; `nproc` does not limit root; `/proc/sys` is read-only inside the container;
    /// and `docker compose config` passes most of these. The answer's own compose file is checked the way
    /// Compose and the runtime checked it. Last of the container stages, after `hardeningCheck`.
    /// `mem_limit` and `pids_limit` stay with `resourcesCheck`, the hardening keys with `hardeningCheck`: one
    /// mistake, one note.
    ///
    /// Earlier answers are replayed through one `KernelLedger`, each with its question, so a claim stated
    /// again after a note is marked, and a later turn that is not about these keys keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose and Docker do. The note stays out of the
    /// text, the cache and the history.
    static func checkKernel(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.kernelCheck, .skipped(reason: reason))
            return review
        }
        let ledger = KernelLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.kernelCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.kernelCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.kernelNote = "Limits check: " + corrections + again
        return flagged
    }
}
