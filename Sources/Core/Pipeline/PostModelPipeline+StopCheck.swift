import ComposeStopClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about stopping containers holds, by Docker Compose 2.32.4, Engine 27.4
    /// and the compose file the chat shows.
    ///
    /// Answers about slow shutdowns get specific things wrong: `docker compose down` said to kill at once
    /// (it sends the stop signal and SIGKILL only after the grace period), `docker kill` said to be graceful
    /// (SIGKILL, whatever `stop_signal` says), a default other than 10 seconds, `stop_grace_period` said to
    /// beat `-t` (the flag wins), PID 1 said to die on a SIGTERM it does not handle (it ignores it), exit
    /// code 137 read as "out of memory" only, a service of the chat's file said to get another grace period
    /// or signal than the file gives, and stop settings compose refuses (`stop_grace_period: 30`,
    /// `stop_timeout:`). After `restartCheck`, on the text the user will see. Whether a stopped container
    /// comes back stays with `restartCheck`, stop order with `dependsOnCheck`, and shell-form signal
    /// forwarding is left alone: one mistake, one note.
    ///
    /// Earlier answers are replayed through one `StopLedger`, each with its question, so a file shown
    /// earlier counts and a claim stated again after a note is marked.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Docker does. The note stays out of the text, the
    /// cache and the history.
    static func checkStops(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.stopCheck, .skipped(reason: reason))
            return review
        }
        let ledger = StopLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.stopCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.stopCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.stopNote = "Stop check: " + corrections + again
        return flagged
    }
}
