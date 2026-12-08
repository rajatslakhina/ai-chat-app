import ComposeBuildClaimKit
import Foundation
import ProviderGatewayKit

extension PostModelPipeline {
    /// Whether what the answer says about building images with Docker Compose holds, by Docker Compose 2.32.4
    /// with both the default builder (BuildKit) and the classic one.
    ///
    /// Answers about a container that still runs old code, or a `RUN` step that prints an empty value, get
    /// specific things wrong: `build: args:` said to become environment variables of the running container
    /// (only the build sees them), `environment:` or `env_file:` said to reach `RUN` steps (they reach only
    /// the container), `docker compose up` said to rebuild when the Dockerfile changes (it reuses the image),
    /// `docker compose restart` said to build, `dockerfile:` said to be relative to the compose file (it is
    /// relative to the context), `COPY ../x` said to read outside the context, and `build:` sections compose
    /// refuses. After `publishCheck`, on the text the user will see. Dockerfile instructions themselves stay
    /// with `dockerfileCheck`, `.dockerignore` with `dockerignoreCheck`, `.env` precedence for the container
    /// with `composeCheck`: one mistake, one note.
    ///
    /// Earlier answers are replayed through one `BuildLedger`, each with its question, so a compose file
    /// shown earlier counts, a claim stated again after a note is marked, and a later turn that is not about
    /// building with Compose keeps only such repeats.
    ///
    /// No refusal: the answer is paid for, and one wrong sentence does not make the rest wrong. A claim that
    /// does not hold gets a note under the bubble with what Compose does. The note stays out of the text, the
    /// cache and the history.
    static func checkBuilds(
        _ review: AnswerReview,
        messages: [LLMMessage],
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        guard review.refusal == nil else {
            let reason = "the answer was withheld, so there is nothing to check"
            trace.record(.buildCheck, .skipped(reason: reason))
            return review
        }
        let ledger = BuildLedger()
        let turns = conversation(messages)
        for earlier in turns.dropLast() {
            _ = await ledger.review(earlier.answer, context: earlier.question)
        }
        let report = await ledger.review(review.publishableText, context: turns.last?.question ?? "")
        guard !report.flagged.isEmpty else {
            trace.record(.buildCheck, .noOp(reason: report.summary))
            return review
        }
        let corrections = report.corrections.joined(separator: " ")
        trace.record(.buildCheck, .ran(detail: "\(report.summary); \(corrections)"))
        let again = report.repeatedCount > 0 ? " An earlier answer in this chat stated the same claim." : ""
        var flagged = review
        flagged.buildNote = "Build check: " + corrections + again
        return flagged
    }
}
