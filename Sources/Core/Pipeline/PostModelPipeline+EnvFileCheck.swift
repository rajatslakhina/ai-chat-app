import EnvFileClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about env-file line syntax holds for the parser that reads the file,
    /// by Docker Compose 2.32.4 and Engine 27.4.
    ///
    /// Answers about a password that arrives with quotes, or a URL built from other keys, often give one
    /// answer for two parsers. Compose reads the project `.env`, `env_file:` and `docker compose --env-file`
    /// one way: quotes removed, ` # comments` dropped, `export` accepted, `${NAME}` substituted from keys
    /// above the line. `docker run --env-file` (and `format: raw`) keeps everything after the first `=` and
    /// refuses `export`. After `buildCheck`, on the text the user will see. What `.env` is for and which
    /// source wins stay with `composeCheck`, `.env` reaching a build with `buildCheck`: one mistake, one
    /// note.
    ///
    /// Earlier answers are replayed through one `EnvFileLedger`, each with its question, so an env file
    /// shown earlier counts, a claim stated again after a note is marked, and a later turn that is not about
    /// Docker env files keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what the parser does. The note stays out of the text,
    /// the cache and the history.
    static func checkEnvFiles(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.envFileCheck, .skipped(reason: reason))
            return review
        }
        let ledger = EnvFileLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.envFileCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.envFileCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.envFileNote = "Env-file check: " + corrections + again
        return flagged
    }
}
