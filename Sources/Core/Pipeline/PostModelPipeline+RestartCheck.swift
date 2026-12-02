import ComposeRestartClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about restart policies holds, by Docker Compose 2.32.4, Engine 27.4 and
    /// the compose file the chat shows.
    ///
    /// Answers about `restart:` get specific things wrong: `on-failure` said to restart a container that
    /// exits with code 0 (only a non-zero code counts), a container stopped with `docker stop` said to come
    /// back (a manual stop is left alone), `restart:` said to win over `deploy.restart_policy` (compose uses
    /// `deploy.restart_policy`, silently), `docker compose config` said to catch a bad policy (only `up`
    /// does), a service of the chat's file said to come back after an exit its policy ignores, and policies
    /// the engine refuses (`always:3`, `sometimes`). After `dependsOnCheck`, on the text the user will see:
    /// ComposeRestartClaimKit reads the compose file the chat shows and the answer's own compose file (a
    /// problem the question's file already has is quoted, not flagged). "Docker restarts an unhealthy
    /// container" stays with `healthcheckCheck`, and `restart: true` under `depends_on` with
    /// `dependsOnCheck`: one mistake, one note.
    ///
    /// Earlier answers are replayed through one `RestartLedger`, each with its question, so a file shown
    /// earlier counts and a claim stated again after a note is marked. Sentences about Kubernetes, systemd or
    /// process managers, and statements where the Docker docs and the tools disagree (whether `docker compose
    /// run` follows the policy, `delay` and `window`), are left alone.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Docker does. The note stays out of the text, the
    /// cache and the history.
    static func checkRestartPolicies(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.restartCheck, .skipped(reason: reason))
            return review
        }
        let ledger = RestartLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.restartCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.restartCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.restartNote = "Restart check: " + corrections + again
        return flagged
    }
}
