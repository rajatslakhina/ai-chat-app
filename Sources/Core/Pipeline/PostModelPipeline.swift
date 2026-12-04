import CensoredFeedbackKit
import ClaimConsistencyKit
import ClaimSegmenterKit
import ConformalGateKit
import Foundation
import GroundingKit
import GuardrailKit
import LinkEgressKit
import PackageClaimKit
import ProviderGatewayKit
import TraceKit

/// What the post-model stages decided about an answer.
struct AnswerReview: Sendable, Equatable {
    /// The text to actually show. Differs from the model's output when the guardrail redacted it
    /// or grounding stripped an unsupported claim.
    let publishableText: String
    /// True when the text on screen is not what the model produced.
    let wasModified: Bool
    /// Fraction of claims a source supported, 0...1, when grounding ran.
    let groundedFraction: Double?
    /// Claims checked, so the UI can say "3 of 4 verified" rather than a bare percentage.
    let claimCount: Int
    /// A refusal that must reach the user instead of the answer.
    let refusal: Refusal?
    /// Set when the answer gave up the previous answer's position after a message with no new evidence.
    /// Shown under the bubble, never added to the answer text, so it stays out of the response cache and
    /// out of the history the next turn re-sends.
    var stanceNote: String?
    /// Set when figures in the answer bind to nothing the turn returned, or contradict it. Shown under
    /// the bubble like `stanceNote`, never added to the answer text.
    var numberNote: String?
    /// Set when the answer broke instructions in the request a program can check. Shown under the
    /// bubble like `stanceNote`, never added to the answer text.
    var instructionNote: String?
    /// Set when the answer's date arithmetic is wrong, names a date that does not exist, or holds only
    /// under one reading. Shown under the bubble like `stanceNote`, never added to the answer text.
    var calendarNote: String?
    /// Set when sentences or words of the answer are not in the language the user wrote in or asked
    /// for. Shown under the bubble like `stanceNote`, never added to the answer text.
    var languageNote: String?
    /// Set when a package the answer tells someone to install does not exist, pins a version that was
    /// never released, or is new, deprecated or a near-spelling. Shown under the bubble like `stanceNote`.
    var packageNote: String?
    /// Set when arithmetic the answer worked out on its own is wrong, rounded the wrong way, or gives
    /// percentage points as a percent change. Shown under the bubble like `stanceNote`.
    var arithmeticNote: String?
    /// Set when a unit conversion the answer made on its own is wrong, rounded the wrong way, or holds
    /// only for another size of the unit. Shown under the bubble like `stanceNote`.
    var unitNote: String?
    /// Set when a regular expression in the answer does not do what the answer says it does, or does not
    /// compile, or backtracks without end. Shown under the bubble like `stanceNote`.
    var regexNote: String?
    /// Set when something the answer says about a string (a letter count, a length, an encoding, a
    /// digest, a code result) does not hold once run. Shown under the bubble like `stanceNote`.
    var stringNote: String?
    /// Set when something the answer says about JSON (a block labeled `json`, a serialization or parse
    /// result, jq output) does not hold once run. Shown under the bubble like `stringNote`.
    var jsonNote: String?
    /// Set when something the answer says about YAML (a block labeled `yaml`, how an unquoted value reads, a
    /// `yaml.safe_load` result) does not hold once parsed. Shown under the bubble like `jsonNote`.
    var yamlNote: String?
    /// Set when something the answer says about TOML (a block labeled `toml`, how an unquoted value reads, a
    /// `tomllib.load` result) does not hold once parsed. Shown under the bubble like `yamlNote`.
    var tomlNote: String?
    /// Set when something the answer says its SQL returns does not hold once the SQL runs on the data the
    /// answer shows. Shown under the bubble like `tomlNote`.
    var sqlNote: String?
    /// Set when something the answer says about a version range (which versions it admits, what it means,
    /// whether a specifier is valid) does not hold by the package manager's rules. Shown like `sqlNote`.
    var rangeNote: String?
    /// Set when something the answer says about .gitignore rules (which paths are ignored, whether a `!` line
    /// works, whether listing a file untracks it) does not hold by git's matching. Shown like `rangeNote`.
    var ignoreNote: String?
    /// Set when something the answer says about .dockerignore rules (which paths are left out of the build
    /// context, where the file is read, what listing the Dockerfile does) does not hold by Docker's matching.
    var dockerignoreNote: String?
    /// Set when something the answer says about a Dockerfile (where `COPY` puts a file, whether `RUN cd`
    /// lasts, which stage sees an `ARG` or `ENV`) does not hold by Docker's rules.
    var dockerfileNote: String?
    /// Set when something the answer says a container runs (what `docker run` arguments or `--entrypoint` do
    /// to `CMD` and `ENTRYPOINT`) does not hold by Docker's rules.
    var entrypointNote: String?
    /// Set when something the answer says about a compose project (a port, an address between services, a
    /// substitution, `depends_on`) does not hold by compose's and Docker's rules.
    var composeNote: String?
    /// Set when something the answer says a base compose file and its override do together does not hold by
    /// compose's merge rules.
    var mergeNote: String?
    /// Set when something the answer says a compose service runs does not hold by compose's reading of
    /// `command:` and `entrypoint:`.
    var commandNote: String?
    /// Set when something the answer says about a container healthcheck does not hold by compose's and the
    /// engine's rules.
    var healthcheckNote: String?
    /// Set when something the answer says about compose volumes or bind mounts does not hold by compose's and
    /// the engine's rules.
    var volumeNote: String?
    /// Set when something the answer says about compose secrets or configs does not hold by plain compose.
    var secretNote: String?
    /// Set when something the answer says compose profiles start does not hold on the chat's compose file.
    var profileNote: String?
    /// Set when something the answer says compose `depends_on` does does not hold by compose's rules or the
    /// chat's compose file.
    var dependsOnNote: String?
    /// Set when something the answer says about restart policies does not hold by the engine's rules or the
    /// chat's compose file.
    var restartNote: String?
    /// Set when something the answer says about stopping containers does not hold by the engine's rules or
    /// the chat's compose file.
    var stopNote: String?
    /// Set when what the answer says about Compose networking does not hold by the engine or the chat's file.
    var networkNote: String?
}

/// Runs everything that happens after the model answers.
///
/// Split from `TurnExecutor` because these stages judge an answer that already exists and has
/// already been paid for. Nothing here can save money; what it can do is stop a bad answer from
/// being shown as if it were a good one.
actor PostModelPipeline {
    private let guardrail: GuardrailPipeline
    private let verifier: GroundingVerifier
    /// Optional so a caller can build a pipeline without this stage. It is never silently
    /// absent: an unconfigured checker records `.skipped`, because a stage that quietly did
    /// not run reads exactly like a stage that ran and found nothing.
    /// Internal rather than private: the consistency stage lives in
    /// `PostModelPipeline+Consistency.swift`, and Swift's `private` is file-scoped.
    let consistencyChecker: ConsistencyChecker?
    private let tracer: Tracer
    /// The same ledger the pre-model gate reads from. This is the half that fills it: a turn is
    /// only labelled once the stages that read the answer have ruled on it.
    /// Internal rather than private: `label(trace:)` lives in
    /// `PostModelPipeline+LabelReturn.swift`, and Swift's `private` is file-scoped.
    let calibration: CalibrationStore
    /// The other half of the same ledger: this records that the turn was answered at all,
    /// which is what makes the refusals recorded pre-model countable against something.
    /// Internal for the same reason as `calibration` above.
    let censoring: FeedbackLedger?
    /// The same store `PreModelPipeline` masks with. Internal because the restore stage lives in
    /// `PostModelPipeline+SessionMask.swift`.
    let masks: SessionMasks
    /// Checks install commands against the package registries. Optional for the same reason as
    /// `consistencyChecker`: without one, `packageCheck` records `.skipped`. Internal because the stage
    /// lives in `PostModelPipeline+PackageCheck.swift`.
    let packages: PackageVetter?
    private var tick = 0
    /// Spans this pipeline has closed. Counted here rather than read back from `Tracer`, whose
    /// only accessor wants a root id we do not hold — inventing one would report zero forever.
    private var closedSpans = 0

    init(
        guardrail: GuardrailPipeline,
        verifier: GroundingVerifier = GroundingVerifier(segmenter: ClaimSegmenterBridge()),
        consistencyChecker: ConsistencyChecker? = try? ConsistencyChecker(),
        tracer: Tracer = Tracer(),
        calibration: CalibrationStore = ConformalLedger.shared,
        censoring: FeedbackLedger? = CensoringLedger.shared,
        masks: SessionMasks = SessionMasks(),
        packages: PackageVetter? = nil
    ) {
        self.guardrail = guardrail
        self.verifier = verifier
        self.consistencyChecker = consistencyChecker
        self.tracer = tracer
        self.calibration = calibration
        self.censoring = censoring
        self.masks = masks
        self.packages = packages
    }

    /// Internal for the same reason as `consistencyChecker` — the stages that need a tick
    /// now live in sibling files.
    func nextTick() -> Int {
        tick += 1
        return tick
    }

    /// Screens, verifies and records one answer.
    ///
    /// `sources` are the passages retrieval injected. When there are none, grounding is skipped
    /// rather than run against nothing — an answer with no sources to check is not "ungrounded",
    /// it is unchecked, and reporting 0% grounded would be a claim the app cannot support.
    ///
    /// `messages` are what the model was sent this turn. The link check reads them as the text an
    /// exfiltrating URL would carry; without them it still checks schemes, hosts and session tokens.
    ///
    /// `now` is what "today" and "next Friday" in the answer mean to the calendar check, and what "first
    /// published 3 days ago" is measured from for the package check.
    func review(
        answer: String,
        sources: [RetrievedSource],
        conversationID: String = SessionMasks.defaultConversation,
        messages: [LLMMessage] = [],
        toolOutputs: [ToolOutput] = [],
        now: Date = Date(),
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        let context = await linkContext(conversationID: conversationID, messages: messages, sources: sources)
        let review = await verify(
            answer: answer, sources: sources, in: conversationID, links: context, trace: &trace
        )
        let checked = Self.checkStance(review, messages: messages, trace: &trace)
        let bound = Self.bindNumbers(
            checked, evidence: NumberEvidence(toolOutputs: toolOutputs, sources: sources, messages: messages),
            trace: &trace
        )
        let followed = await Self.checkInstructions(bound, messages: messages, trace: &trace)
        let dated = await Self.checkCalendar(followed, messages: messages, now: now, trace: &trace)
        let worded = await Self.checkLanguage(dated, messages: messages, trace: &trace)
        let installable = await checkPackages(worded, now: now, trace: &trace)
        let summed = await Self.checkArithmetic(installable, messages: messages, trace: &trace)
        let converted = await Self.checkUnits(summed, messages: messages, trace: &trace)
        let matched = await Self.checkRegexes(converted, messages: messages, trace: &trace)
        let counted = await Self.checkStrings(matched, messages: messages, trace: &trace)
        let parsed = await Self.checkJSON(counted, messages: messages, trace: &trace)
        let loaded = await Self.checkYAML(parsed, messages: messages, trace: &trace)
        let configured = await Self.checkTOML(loaded, messages: messages, trace: &trace)
        let queried = await Self.checkSQL(configured, messages: messages, trace: &trace)
        let ranged = await Self.checkRanges(queried, messages: messages, trace: &trace)
        let ignored = await Self.checkIgnoreRules(ranged, messages: messages, trace: &trace)
        let contexted = await Self.checkDockerignoreRules(ignored, messages: messages, trace: &trace)
        let built = await Self.checkDockerfile(contexted, messages: messages, trace: &trace)
        let started = await Self.checkEntrypoints(built, messages: messages, trace: &trace)
        let composed = await Self.checkCompose(started, messages: messages, trace: &trace)
        let merged = await Self.checkComposeMerge(composed, messages: messages, trace: &trace)
        let commanded = await Self.checkComposeCommands(merged, messages: messages, trace: &trace)
        let healthChecked = await Self.checkHealthchecks(commanded, messages: messages, trace: &trace)
        let volumeChecked = await Self.checkVolumes(healthChecked, messages: messages, trace: &trace)
        let secretChecked = await Self.checkSecrets(volumeChecked, messages: messages, trace: &trace)
        let profileChecked = await Self.checkProfiles(secretChecked, messages: messages, trace: &trace)
        let dependsOnChecked = await Self.checkDependsOn(profileChecked, messages: messages, trace: &trace)
        let restartChecked = await Self.checkRestartPolicies(
            dependsOnChecked, messages: messages, trace: &trace
        )
        let stopChecked = await Self.checkStops(restartChecked, messages: messages, trace: &trace)
        let networkChecked = await Self.checkNetworks(stopChecked, messages: messages, trace: &trace)
        await label(trace: &trace)
        return networkChecked
    }

    private func verify(
        answer: String,
        sources: [RetrievedSource],
        in conversationID: String,
        links: EgressContext,
        trace: inout PipelineTrace
    ) async -> AnswerReview {
        let spanID = await tracer.startSpan(
            name: "post-model",
            attributes: ["sources": "\(sources.count)"]
        )

        // 1. Hidden text, then the output guardrail — the model can emit PII the user never typed,
        // and invisible runs that would split a PII match or ride along into the history.
        //
        // A `switch` rather than `guard case`: `ScreenOutcome` has exactly two cases, and the
        // `guard`-shaped version needed a second `guard` whose else-branch no answer could reach.
        var text: String
        var modified: Bool
        let unhidden = Self.removeHiddenText(fromAnswer: answer, trace: &trace)
        let checked = Self.checkLinks(unhidden.text, context: links, trace: &trace)
        let restored = await restoreSessionTokens(checked.text, for: conversationID, trace: &trace)
        switch await screenOutput(restored, trace: &trace) {
        case let .passed(screened, wasRedacted):
            text = screened
            modified = wasRedacted || unhidden.modified || checked.modified || restored != checked.text
        case let .refused(refusal):
            await close(spanID, status: .error(refusal.explanation), trace: &trace)
            return AnswerReview(
                publishableText: "",
                wasModified: true,
                groundedFraction: nil,
                claimCount: 0,
                refusal: refusal
            )
        }

        // 2. Grounding, then whether the grounded claims actually agree with what they matched.
        let outcome = await ground(text: text, sources: sources, trace: &trace)
        if let stripped = outcome.text, stripped != text {
            text = stripped
            modified = true
        }
        // A refusal here outranks the answer: the text exists and is wrong about its own
        // sources, so publishing it with a warning would still put it on screen as prose.
        if let refusal = outcome.refusal {
            await close(spanID, status: .error(refusal.explanation), trace: &trace)
            return AnswerReview(
                publishableText: "",
                wasModified: true,
                groundedFraction: outcome.fraction,
                claimCount: outcome.claims,
                refusal: refusal
            )
        }

        await close(spanID, status: .ok, trace: &trace)
        return AnswerReview(
            publishableText: text,
            wasModified: modified,
            groundedFraction: outcome.fraction,
            claimCount: outcome.claims,
            refusal: nil
        )
    }

    /// Grounding is only meaningful when there were sources to check against.
    ///
    /// An answer with no sources is not "ungrounded", it is unchecked, and reporting 0% grounded
    /// would be a claim the app cannot support. Both stages say so explicitly rather than being
    /// absent from the trace, because an absent stage and a stage that found nothing look the
    /// same to a reader of Diagnostics.
    private func ground(
        text: String,
        sources: [RetrievedSource],
        trace: inout PipelineTrace
    ) async -> VerifyOutcome {
        guard !sources.isEmpty else {
            trace.record(.grounding, .skipped(reason: "no retrieved sources to verify against"))
            trace.record(
                .claimSegmentation,
                .skipped(reason: "nothing to verify against, so cutting the answer up buys nothing")
            )
            trace.record(.claimConsistency, .skipped(reason: "nothing was grounded, so nothing to compare"))
            trace.record(
                .citationBinding,
                .skipped(reason: "no retrieved sources, so there is nothing a citation could name")
            )
            trace.record(
                .claimDecontextualization,
                .skipped(reason: "nothing was grounded, so no verdict can overclaim")
            )
            return VerifyOutcome(text: nil, fraction: nil, claims: 0, refusal: nil)
        }
        return await verify(text: text, sources: sources, trace: &trace)
    }

    private enum ScreenOutcome {
        case passed(text: String, modified: Bool)
        case refused(Refusal)
    }

    private func screenOutput(
        _ answer: String,
        trace: inout PipelineTrace
    ) async -> ScreenOutcome {
        let screened = await guardrail.screenResponse(answer)
        switch screened.verdict {
        case .allow:
            trace.record(.guardrailOutput, .noOp(reason: "no findings"))
            return .passed(text: answer, modified: false)
        case .redacted:
            trace.record(
                .guardrailOutput,
                .ran(detail: "redacted \(screened.findings.count) span(s) from the answer")
            )
            return .passed(text: screened.sanitizedText, modified: true)
        case let .blocked(reason):
            let refusal = Refusal(
                stage: .guardrailOutput,
                headline: "Answer withheld",
                explanation: reason,
                recovery: nil
            )
            trace.record(.guardrailOutput, .refused(refusal))
            return .refused(refusal)
        }
    }

    private func close(
        _ spanID: UUID,
        status: SpanStatus,
        trace: inout PipelineTrace
    ) async {
        await tracer.endSpan(spanID, status: status)
        closedSpans += 1
        trace.record(.tracing, .ran(detail: "\(closedSpans) span(s) recorded this session"))
    }

    private struct VerifyOutcome {
        var text: String?
        var fraction: Double?
        var claims: Int
        var refusal: Refusal?
    }

    private func verify(
        text: String,
        sources: [RetrievedSource],
        trace: inout PipelineTrace
    ) async -> VerifyOutcome {
        do {
            let evidence = try EvidenceSet(
                sources.map {
                    SourceDocument(id: SourceID($0.id), title: $0.title, text: $0.snippet)
                }
            )
            // `.annotate` rather than `.refuse`: an unsupported sentence in an otherwise useful
            // answer is worth flagging, not worth throwing the whole answer away. A stricter
            // deployment can raise this to stripping.
            let policy = try GroundingPolicy(disposition: .annotate)
            let report = try await verifier.verify(
                answer: text,
                against: evidence,
                policy: policy,
                at: nextTick()
            )
            recordSegmentation(of: text, trace: &trace)
            let grounded = report.groundedFraction()
            let total = report.claimCount()
            let supported = Int((grounded * Double(total)).rounded())
            trace.record(
                .grounding,
                .ran(detail: "\(supported) of \(total) claim(s) supported by a source")
            )
            return await judge(report, against: evidence, grounded: grounded, total: total, trace: &trace)
        } catch {
            // A verifier that cannot run must not silently imply the answer was checked.
            trace.record(.grounding, .failed(message: "\(error)"))
            trace.record(.claimSegmentation, .skipped(reason: "grounding never ran, so nothing was cut"))
            trace.record(.claimConsistency, .skipped(reason: "grounding produced no claim/source pairs"))
            trace.record(
                .citationBinding,
                .skipped(reason: "grounding never ran, so there are no claims to attribute")
            )
            trace.record(
                .claimDecontextualization,
                .skipped(reason: "grounding never ran, so there are no claims to make standalone")
            )
            return VerifyOutcome(text: nil, fraction: nil, claims: 0, refusal: nil)
        }
    }
}

// MARK: - Judging grounded claims

extension PostModelPipeline {
    /// The three questions asked of an answer grounding has already scored, in the order that
    /// makes each one worth asking.
    ///
    /// Attribution first: a claim credited to a document nobody retrieved is not worth asking
    /// anything else about. Readability second: whether a claim *agrees* with a passage assumes the
    /// claim says something, and one with no subject does not. Agreement last, on what survives.
    private func judge(
        _ report: GroundingReport,
        against evidence: EvidenceSet,
        grounded: Double,
        total: Int,
        trace: inout PipelineTrace
    ) async -> VerifyOutcome {
        if let refusal = bindCitations(of: report, against: evidence, trace: &trace) {
            return VerifyOutcome(text: nil, fraction: grounded, claims: total, refusal: refusal)
        }
        if let refusal = checkDecontextualization(of: report, trace: &trace) {
            return VerifyOutcome(text: nil, fraction: grounded, claims: total, refusal: refusal)
        }
        let refusal = await checkConsistency(of: report, against: evidence, trace: &trace)
        return VerifyOutcome(
            text: report.decision.publishableAnswer(),
            fraction: grounded,
            claims: total,
            refusal: refusal
        )
    }

    /// Records what the segmenter did to this answer.
    ///
    /// The work is repeated rather than threaded out of `ClaimSegmenterBridge`: segmentation is a
    /// pure function of the text and the policy, so the two passes cannot disagree, and one extra
    /// walk over a chat reply is not a cost worth an escape hatch through a `Sendable` protocol
    /// method that has nowhere to put one.
    ///
    /// This stage has no refusal, and that is deliberate rather than missing. Deciding where a
    /// claim ends is not a policy question — it has no opinion about whether the answer is any
    /// good. When it cannot improve on sentence boundaries it says so and grounding uses its own,
    /// which is a `.noOp`, not a `.refused`. The refusals this turn can raise belong to grounding
    /// and consistency, and this stage only changes what they are looking at.
    private func recordSegmentation(of text: String, trace: inout PipelineTrace) {
        guard let segmented = try? SynchronousClaimSegmenter().segment(text) else {
            trace.record(
                .claimSegmentation,
                .noOp(reason: "no checkable claim; grounding used its own sentence segmenter")
            )
            return
        }
        let repaired = segmented.repairedClaims.count
        let clauses = segmented.claims(of: .clause).count
        var detail = "\(segmented.claims.count) claim(s), \(clauses) from split sentences"
        if repaired > 0 {
            detail += ", \(repaired) with a subject carried in"
        }
        if !segmented.refusedSplits.isEmpty {
            detail += ", \(segmented.refusedSplits.count) split(s) refused"
        }
        trace.record(.claimSegmentation, .ran(detail: detail))
    }
}
