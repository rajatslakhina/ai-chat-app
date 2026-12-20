import ComposeResourcesClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about a Docker Compose service's resource limits holds, by 53 cases
    /// measured on Compose 2.32.4 and Engine 27.4 (`docker inspect` of each container's `HostConfig`).
    ///
    /// Answers about capping memory and CPU often repeat Compose v1 advice: plain `docker compose up` does
    /// apply `deploy.resources.limits` (no Swarm, no `--compatibility`); `mem_limit` and the deploy limit set
    /// to different values stop Compose rather than one winning; a memory reservation sets nothing aside; a
    /// memory limit alone does not turn swap off; `512Mi` and `cpus: '50%'` are refused; `cpu_shares` is a
    /// weight, not a cap; past its limit a container is killed with exit code 137, not slowed down. The
    /// answer's own compose file is checked the way Compose and the Engine checked it. Last of the container
    /// stages, after `extendsCheck`, on the text the user will see. Ports and substitution stay with
    /// `composeCheck`, `replicas` on a fixed host port with `publishCheck`, and unit conversions with
    /// `unitCheck`: one mistake, one note.
    ///
    /// Earlier answers are replayed through one `ResourcesLedger`, each with its question, so a claim stated
    /// again after a note is marked, and a later turn that is not about resource limits keeps only such
    /// repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose and Docker do. The note stays out of the
    /// text, the cache and the history.
    static func checkResources(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.resourcesCheck, .skipped(reason: reason))
            return review
        }
        let ledger = ResourcesLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.resourcesCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.resourcesCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.resourcesNote = "Resources check: " + corrections + again
        return flagged
    }
}
