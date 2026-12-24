import ComposeNamespaceClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about a Compose service's `pid:`, `ipc:`, `uts:` and `cgroup:` keys
    /// holds, by 70 cases measured on Compose 2.32.4 and Engine 27.4 (a probe in each service compared its
    /// namespace inodes with the donor's and the Docker host's; lifecycle cases restarted, stopped and
    /// recreated the donor).
    ///
    /// Answers about these keys often get them wrong: `pid: "service:x"` shares only the PID namespace, not
    /// the network or the filesystem; `ipc: "service:x"` needs `ipc: shareable` on x; `shm_size` on the
    /// joiner is ignored; `--force-recreate x` leaves the joiner behind; `docker compose config` passes
    /// `pid: shared`. The answer's own compose file is checked the way Compose and the Engine checked it.
    /// Last of the container stages, after `kernelCheck`. `network_mode` stays with `networkCheck`,
    /// `shm_size` units and `ipc: host` with `kernelCheck`, stop signals with `stopCheck`: one mistake,
    /// one note.
    ///
    /// Earlier answers are replayed through one `NamespaceLedger`, each with its question, so a claim stated
    /// again after a note is marked, and a later turn that is not about these keys keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose and Docker do. The note stays out of the
    /// text, the cache and the history.
    static func checkNamespaces(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.namespaceCheck, .skipped(reason: reason))
            return review
        }
        let ledger = NamespaceLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.namespaceCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.namespaceCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.namespaceNote = "Namespace check: " + corrections + again
        return flagged
    }
}
