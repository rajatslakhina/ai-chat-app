import ComposeNetworkClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about which Compose services reach which holds, by Docker Compose 2.32.4,
    /// Engine 27.4 and the compose file the chat shows.
    ///
    /// Answers about services that cannot reach each other get specific things wrong: Docker said to route
    /// between `front` and `back` through a service on both (it does not), `depends_on` or `links` said to
    /// connect networks (only a shared network does), a service with `networks:` said to stay on `default`
    /// (it leaves), `internal: true` said to cut containers off from each other (it cuts outbound access), a
    /// missing `external: true` network said to be created (`up` fails), a named service of the chat's file
    /// said to reach one it shares no network with, and network settings compose refuses (`network_mode` with
    /// `networks:`, `aliases:` under the service). After `stopCheck`, on the text the user will see. Ports,
    /// `expose` and `localhost` stay with `composeCheck`, startup order with `dependsOnCheck`: one mistake,
    /// one note.
    ///
    /// Earlier answers are replayed through one `NetworkLedger`, each with its question, so a file shown
    /// earlier counts, a claim stated again after a note is marked, and a later turn that is not about
    /// Compose networking keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Docker does. The note stays out of the text, the
    /// cache and the history.
    static func checkNetworks(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.networkCheck, .skipped(reason: reason))
            return review
        }
        let ledger = NetworkLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.networkCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.networkCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.networkNote = "Network check: " + corrections + again
        return flagged
    }
}
