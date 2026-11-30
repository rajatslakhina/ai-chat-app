import ComposeProfileClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says compose `profiles` start holds on the compose file the chat shows.
    ///
    /// Answers about profiles get three things wrong most often: `--profile x` said to start only the
    /// services in `x` (services without `profiles` start too), a dependency's profile said to come along
    /// (compose never enables it, and refuses the command: "depends on undefined service", "no such
    /// service"), and two profiles written `--profile a,b` (one profile named `a,b`) or a flag put after
    /// `up` ("unknown flag").
    /// After `secretCheck`, on the text the user will see: ComposeProfileClaimKit reads the compose file,
    /// `.env` and exports the chat shows, works out what each command the answer names starts (or how compose
    /// refuses it, by the two stages Compose 2.32.4 uses), and checks the answer's own compose file and shell
    /// blocks (a line or command the question already showed is not flagged).
    ///
    /// Earlier answers are replayed through one `ProfileLedger`, each with its question, so a file shown
    /// earlier counts and a claim stated again after a note is marked. Sentences about AWS, Spring, Maven or
    /// shell profiles, and statements where the Docker docs and Compose 2.32.4 disagree (what plain `down`
    /// stops), are left alone.
    ///
    /// No refusal: the answer is paid for, and one misread command does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what compose does. The note stays out of the text, the
    /// cache and the history.
    static func checkProfiles(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.profileCheck, .skipped(reason: reason))
            return review
        }
        let ledger = ProfileLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.profileCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.profileCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.profileNote = "Profile check: " + corrections + again
        return flagged
    }
}
