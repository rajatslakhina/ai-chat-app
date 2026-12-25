import Foundation

/// Every stage one user message passes through, in the order it passes through them.
///
/// One case per package in the ecosystem, which is the point: the ordering below *is* the
/// architecture, and a stage that has no case here is a package that is not really wired in.
/// `CaseIterable` lets the Diagnostics screen enumerate all of them and show which ones actually
/// ran, so a package that silently did nothing is visible as a gap rather than invisible.
enum PipelineStage: String, CaseIterable, Sendable, Identifiable {
    // Before the model sees anything
    case promptTemplate
    /// See `PreModelPipeline+HiddenText.swift`: invisible Unicode a person cannot see and a model
    /// reads, removed from the message and the history before the guardrail screens either.
    case hiddenTextInput
    case guardrailInput
    /// See `PreModelPipeline+InstructionCompliance.swift`: instructions in the request that no answer
    /// can follow together, turned back before anything is paid for.
    case instructionConflict
    /// See rationale in `PreModelPipeline+FleetRollout.swift`.
    case fleetRollout
    case semanticRoute
    case idempotencyGuard
    case cacheLookup
    case memoryRecall
    case retrieval
    /// The lexical half of retrieval, and the fusion that reconciles it with the dense half.
    case lexicalRetrieval
    case rankFusion
    /// Whether the passages that survived fusion agree with each other.
    case sourceConflict
    case contextCompaction
    /// See `PreModelPipeline+SessionMask.swift`: one token per sensitive value for the whole
    /// conversation, on every message about to be sent, so the history stops re-sending values the
    /// guardrail redacted when they were typed.
    case sessionMask
    /// See rationale in `PreModelPipeline+ToolIntegrity.swift`.
    case toolIntegrity

    // Deciding whether the turn is allowed to happen at all
    /// See rationale in `PipelineStage+Rationale.swift`.
    case evidenceKeying
    /// See rationale in `PipelineStage+Rationale.swift`.
    case answerabilityGate
    /// See rationale in `PipelineStage+Rationale.swift`.
    case temporalValidity
    /// See rationale in `PipelineStage+Rationale.swift`.
    case sourceIndependence
    case verdictStability
    /// See rationale in `PipelineStage+Rationale.swift`.
    case signalDependence
    /// See rationale in `PipelineStage+Rationale.swift`.
    case abstentionArbiter
    /// See rationale in `PipelineStage+Rationale.swift`.
    case conformalGate
    /// See rationale in `PipelineStage+Rationale.swift`.
    case censoredFeedback
    /// See rationale in `PipelineStage+Rationale.swift`.
    case explorationChannel
    /// See `LiveTokenCalibration.swift`: counts the request's prompt tokens from the bills this
    /// model has already sent, not from characters / 4, and refuses a request that cannot fit the
    /// context window before it is sent and rejected. Learns from every turn's first billed call.
    case tokenCalibration
    case workloadProfile
    case costForecast
    case budgetReserve

    // Getting an answer
    case retryPolicy
    /// See `InDoubtVerification.swift`: looks at what a failed attempt received before the retry
    /// policy may resend it, and refuses to resend one OpenRouter had already started billing.
    case verifiedCall
    /// See `HedgedRequestSkip.swift`: an honest skip. There is one provider route and one model on
    /// the wire, so there is nothing to hedge a slow call to.
    case hedgedRequest
    /// See `ModelCascadeSkip.swift`: an honest skip. One model reaches the wire and replies stream
    /// live with no confidence signal, so there is no cheaper tier to defer from.
    case modelCascade
    case providerRouting
    case streamAggregation
    /// See `LiveStreamRelease.swift`: holds back the tail of the live stream until no PII
    /// scanner can still change its verdict on it, so a split value never reaches the screen.
    case streamRelease
    /// See `LiveDegenerationGuard.swift`: stops reading an answer that has started repeating
    /// itself, so the rest of the loop is never generated or billed, and keeps one copy.
    case degenerationGuard
    /// See `LiveAnswerContinuation.swift`: an answer the length limit cut is finished with one more
    /// call, or delivered up to its last complete word, number or link under a refusal.
    case answerContinuation
    case sessionDelivery

    // Making sense of the answer
    case structuredDecode
    case outputRepair
    case schemaMigration
    case grounding
    /// Deciding what a claim *is*, before anything judges one.
    case claimSegmentation
    /// Whether each grounded claim actually *agrees* with the passage it matched.
    case claimConsistency
    /// Whether each claim is supported by the document the answer *said* it came from.
    case citationBinding
    /// Whether each claim can be read on its own, or only makes sense inside the answer.
    case claimDecontextualization
    /// See rationale in `PipelineStage+Rationale.swift`.
    case labelReturn

    /// See rationale in `PipelineStage+Rationale.swift`.
    case delaySignal

    /// See rationale in `PipelineStage+Rationale.swift`.
    case delayShape

    /// See rationale in `PipelineStage+Rationale.swift`.
    case delayCurve

    /// See rationale in `PipelineStage+Rationale.swift`.
    case curveDivergence

    /// See rationale in `PipelineStage+Rationale.swift`.
    case labelClock

    /// See rationale in `PipelineStage+Rationale.swift`.
    case effectiveVote
    /// See rationale in `PipelineStage+Rationale.swift`.
    case proxyLabel
    /// See rationale in `PipelineStage+Rationale.swift`.
    case sampleWidth
    /// See rationale in `PipelineStage+Rationale.swift`.
    case familyError

    /// See rationale in `PipelineStage+Rationale.swift`.
    case effectiveComparison

    /// See rationale in `PipelineStage+Rationale.swift`.
    case observedNull

    /// See rationale in `PipelineStage+Rationale.swift`.
    case chanceAgreement

    /// See rationale in `PipelineStage+Rationale.swift`.
    case panelDesign

    /// See rationale in `PipelineStage+Rationale.swift`.
    case squareDesign

    /// See rationale in `PipelineStage+Rationale.swift`.
    case associationFit
    /// See rationale in `PipelineStage+Rationale.swift`.
    case associationTransport
    /// See rationale in `PipelineStage+Rationale.swift`.
    case exactAssociation
    /// See rationale in `PipelineStage+Rationale.swift`.
    case conditioningCost
    /// See rationale in `PipelineStage+Rationale.swift`.
    case unconditionalExact
    /// See rationale in `PipelineStage+Rationale.swift`.
    case totalFixedExact
    case restrictionRule
    case repeatedSuccess
    /// Whether this app's live gate-affirmation stream already has enough evidence to call the
    /// session's affirm rate healthy or unhealthy, without waiting for a fixed sample size.
    ///
    /// `repeatedSuccess` answers a fixed-`k` question over the same panel and needs `k` cast
    /// verdicts before it will speak. This stage answers a different one — has the *sequential*
    /// evidence crossed a boundary yet — and can speak, refuse to speak, or keep watching after
    /// any number of turns, because Wald's SPRT is valid at any data-dependent stopping time and
    /// a fixed-`k` test is not. It is the anytime-valid complement to that fixed-point read, not
    /// a replacement for it.
    ///
    /// A session this app actually runs rarely reaches the boundary — a chat client's gates fire
    /// on a small minority of turns — and that is reported honestly rather than forced: most
    /// sessions read `.ran` with a "still watching" decision, and a boundary crossing is real
    /// news, not routine. Like its metadata siblings it produces no `Refusal`: it reports on this
    /// app's own measurements, and there is nothing in it for a user to undo.
    case sequentialBound

    /// See rationale in `PipelineStage+Rationale.swift`.
    case confidenceSequence

    /// See rationale in `PipelineStage+RationaleMeasurement.swift`.
    case sequentialContrast

    /// See rationale in `PipelineStage+RationaleMeasurement.swift`.
    case splitContrast

    /// See rationale in `PipelineStage+RationaleMeasurement.swift`.
    case promptCache

    /// See rationale in `PipelineStage+RationaleMeasurement.swift`.
    case compactionPlan

    // Acting on the answer
    /// See `ToolRoundTrip+StructuralSkips.swift`: recorded as `.skipped` on every path, with the
    /// reason this app's session shape gives ScopeDriftKit nothing to measure.
    case scopeDrift
    /// See `ToolCallReplay.swift`: canonicalizes each tool call's arguments before authority and
    /// dispatch, so a signature survives a respelled resend and a changed one is named.
    case trajectoryConsistency
    case toolAuthority
    /// See rationale in `PipelineStage+Rationale.swift`.
    case selectionTrust
    /// See rationale in `PipelineStage+Rationale.swift`.
    case argumentAttribution
    /// See `ToolRoundTrip+StructuralSkips.swift`: recorded as `.skipped` on every path, because
    /// the gateway hands this app at most one tool call per hop.
    case toolCallScheduling
    case toolDispatch
    /// See `ToolOutcomeCheck.swift`: checks each tool *result* against the tool's outcome
    /// contract, and adds a receipt for the model when one is broken. Never withholds a result.
    case outcomeMonitor
    /// See `ToolResultBoundary.swift`: frames each tool result the model reads inside a
    /// ContentBoundaryKit envelope, so the result cannot forge its own end. Fails closed.
    case contentBoundary
    case agentLoop
    /// See `ToolLoopWatch.swift`: watches one turn's tool hops for a call the model keeps
    /// repeating, nudges it once, and stops the turn before another paid hop if it does not listen.
    case loopGuard
    /// See `ToolProgressCheck.swift`: when the model answers after tool hops, checks that the
    /// answer's implied "done" is supported by evidence, i.e. that no tool's latest result broke
    /// its outcome contract. An unsupported answer still publishes, under a refusal banner.
    case progressGate
    case batchInference
    /// Recording the finished turn as a golden-case candidate for the eval suite.
    case transcriptCapture

    // Accounting for what happened
    /// See `PostModelPipeline+HiddenText.swift`: the same, for the answer, before it is shown,
    /// cached, titled or written to the history every later turn re-sends.
    case hiddenTextOutput
    /// See `PostModelPipeline+LinkEgress.swift`: every link the answer writes, judged for where it
    /// goes and what it carries before the session tokens in it are restored into real values.
    case linkEgress
    /// See `PostModelPipeline+SessionMask.swift`: the answer's session tokens turned back into
    /// values just before the output guardrail screens them.
    case sessionRestore
    case guardrailOutput
    /// See `PostModelPipeline+StanceGuard.swift`: whether the answer gave up the previous answer's
    /// position after a user message that brought no new evidence.
    case stanceGuard
    /// See `PostModelPipeline+NumberBinding.swift`: whether every number in the answer is one a tool,
    /// a retrieved source or the user actually gave this turn.
    case numberBinding
    /// See `PostModelPipeline+InstructionCompliance.swift`: whether the answer kept the instructions a
    /// program can check (length, lists, words, case, openings, endings, formats), standing ones included.
    case instructionCompliance
    /// See `PostModelPipeline+CalendarCheck.swift`: whether the answer's date arithmetic holds
    /// (weekdays, offsets, spans, business days, leap years, dates that do not exist).
    case calendarCheck
    /// See `PostModelPipeline+LanguageMatch.swift`: whether the answer is in the language the user wrote
    /// in or asked for, sentence by sentence and word by word.
    case languageMatch
    /// See `PostModelPipeline+PackageCheck.swift`: whether the packages the answer's commands and manifests
    /// install exist, on the right registry, at the pinned version, and are not days old or look-alikes.
    case packageCheck
    /// See `PostModelPipeline+ArithmeticCheck.swift`: whether the arithmetic the answer works out on its
    /// own (equations, percentages, percentage changes) holds once it is done exactly.
    case arithmeticCheck
    /// See `PostModelPipeline+UnitCheck.swift`: whether the unit conversions the answer makes on its own
    /// (distances, temperatures, recipes, data sizes) hold once they are done exactly.
    case unitCheck
    /// See `PostModelPipeline+RegexCheck.swift`: whether the regular expressions the answer gives do what
    /// it says they do (its examples, its tables, its commented lines of code), once they are run.
    case regexCheck
    /// See `PostModelPipeline+StringCheck.swift`: whether what the answer says about strings (letter
    /// counts, lengths, encodings, digests, code results) holds once it is run.
    case stringCheck
    /// See `PostModelPipeline+JSONCheck.swift`: whether what the answer says about JSON (a block labeled
    /// `json`, a `json.dumps` or `JSON.parse` result, jq output) holds once it is parsed and run.
    case jsonCheck
    /// See `PostModelPipeline+YAMLCheck.swift`: whether what the answer says about YAML (a block labeled
    /// `yaml`, how an unquoted value reads, a `yaml.safe_load` result) holds once parsed and loaded.
    case yamlCheck
    /// See `PostModelPipeline+TOMLCheck.swift`: whether what the answer says about TOML (a block labeled
    /// `toml`, how an unquoted value reads, a `tomllib.load` result) holds once parsed and loaded.
    case tomlCheck
    /// See `PostModelPipeline+SQLCheck.swift`: whether what the answer says its SQL returns (a table of
    /// output, a row count, a value in a comment) holds once the SQL runs on the data the answer shows.
    case sqlCheck
    /// See `PostModelPipeline+RangeCheck.swift`: whether what the answer says about version ranges (which
    /// versions `^0.2.3` admits, what `~=1.4` means, a specifier in a manifest) holds by the package
    /// manager's own rules.
    case rangeCheck
    /// See `PostModelPipeline+IgnoreCheck.swift`: whether what the answer says about .gitignore rules (which
    /// paths a pattern ignores, whether a `!` line brings a file back, whether listing a committed file
    /// untracks it) holds by git's own matching.
    case ignoreCheck
    /// See `PostModelPipeline+DockerignoreCheck.swift`: whether what the answer says about .dockerignore
    /// rules (which paths are left out of the build context, whether a `!` line brings a file back, where the
    /// file is read) holds by Docker's own matching.
    case dockerignoreCheck
    /// See `PostModelPipeline+DockerfileCheck.swift`: whether what the answer says about a Dockerfile
    /// (where `COPY` puts a file, whether `RUN cd` lasts, which stage sees an `ARG` or `ENV`) holds by
    /// Docker's rules.
    case dockerfileCheck
    /// See `PostModelPipeline+EntrypointCheck.swift`: whether what the answer says a container runs (what
    /// `docker run` arguments and `--entrypoint` do to `CMD` and `ENTRYPOINT`, exec versus shell form) holds
    /// by Docker's rules.
    case entrypointCheck
    /// See `PostModelPipeline+ComposeCheck.swift`: whether what the answer says about a compose project
    /// (which port is reachable from where, `localhost` in a container, `${VAR}` substitution, `.env` and
    /// `env_file` precedence, `depends_on`) holds by compose's and Docker's rules.
    case composeCheck
    /// See `PostModelPipeline+ComposeMergeCheck.swift`: whether what the answer says a base compose file
    /// and its override (or a `-f` list) do together (appended `ports`, `environment` merged by key,
    /// `ports: []`, what `-f` reads) holds by compose's merge rules.
    case mergeCheck
    /// See `PostModelPipeline+ComposeCommandCheck.swift`: whether what the answer says a compose service runs
    /// (a `command:` string read as run through a shell, `$VAR` read from `environment:`, an `entrypoint:`
    /// read as keeping the image's `CMD`) holds by compose's reading of `command:` and `entrypoint:`.
    case commandCheck
    /// See `PostModelPipeline+HealthcheckCheck.swift`: whether what the answer says about a container
    /// healthcheck (the exec form read as a shell, an unhealthy container said to be restarted, a `test:`
    /// variable read from `environment:`, a default) holds by compose's and the engine's rules.
    case healthcheckCheck
    /// See `PostModelPipeline+VolumeCheck.swift`: whether what the answer says about compose volumes and bind
    /// mounts (`down` said to delete named volumes, a rebuild said to refresh a volume, a bare name read as a
    /// folder, a volume's real name) holds by compose's and the engine's rules.
    case volumeCheck
    /// See `PostModelPipeline+SecretCheck.swift`: whether what the answer says about compose secrets and
    /// configs (a secret said to be an environment variable, Swarm said to be needed, a path compose does
    /// not use, `mode` said to restrict a bind-mounted file) holds by what plain `docker compose` does.
    case secretCheck
    /// See `PostModelPipeline+ProfileCheck.swift`: whether what the answer says compose `profiles` start
    /// (`--profile x` said to start only `x`, a dependency's profile said to come along, a command compose
    /// refuses said to work, `--profile a,b` or a flag after `up`) holds on the chat's compose file.
    case profileCheck
    /// See `PostModelPipeline+DependsOnCheck.swift`: whether what the answer says compose `depends_on` does
    /// (`restart: true` said to follow a crash, a condition said to keep watching, a finished job said to be
    /// skipped, a service said to wait for health it does not wait for, a `depends_on` section compose
    /// refuses) holds by Docker Compose 2.32.4 and the chat's compose file.
    case dependsOnCheck
    /// See `PostModelPipeline+RestartCheck.swift`: whether what the answer says about restart policies
    /// (`on-failure` said to restart a clean exit, a manual stop said to be undone, `restart:` said to win
    /// over `deploy.restart_policy`, a service said to come back when its policy does not bring it back, a
    /// policy the engine refuses) holds by Docker Compose 2.32.4, Engine 27.4 and the chat's compose file.
    case restartCheck
    /// See `PostModelPipeline+StopCheck.swift`: whether what the answer says about stopping containers
    /// (`docker stop` said to kill at once, `docker kill` said to be graceful, a default other than 10
    /// seconds, `stop_grace_period` said to beat `-t`, PID 1 said to die on an unhandled SIGTERM, a service
    /// said to get another grace period or signal than its file gives, a stop setting compose refuses) holds
    /// by Docker Compose 2.32.4, Engine 27.4 and the chat's compose file.
    case stopCheck
    /// See `PostModelPipeline+NetworkCheck.swift`: whether what the answer says about which Compose
    /// services reach which (routing between networks, `depends_on` as a connection, a service that left
    /// `default`, `internal: true`, external networks, `network_mode`) holds by Docker Compose 2.32.4,
    /// Engine 27.4 and the chat's file.
    case networkCheck
    /// See `PostModelPipeline+PublishCheck.swift`: whether what the answer says about publishing ports
    /// (container-only entries, `docker compose run`, replicas on one host port, the bind address,
    /// protocols, `restart` after an edit) holds by Docker Compose 2.32.4 and Engine 27.4.
    case publishCheck
    /// See `PostModelPipeline+BuildCheck.swift`: whether what the answer says about building images
    /// with Compose (build args against runtime environment, when `up` rebuilds, `restart`, the
    /// `dockerfile:` path, `COPY` and the context, `image:` with `build:`) holds by Docker Compose 2.32.4
    /// with both builders.
    case buildCheck
    /// See `PostModelPipeline+EnvFileCheck.swift`: whether what the answer says about env-file line syntax
    /// (quotes, ` # comments`, `export`, `${NAME}`, values of a shown file) holds for the parser that reads
    /// it: Compose's (`.env`, `env_file:`) or `docker run --env-file`'s, measured on Compose 2.32.4.
    case envFileCheck
    /// See `PostModelPipeline+ProjectCheck.swift`: whether what the answer says about how Compose finds and
    /// names a project (where the name comes from and which source wins, refused against normalised names,
    /// which file is found, where `.env` is read, `COMPOSE_FILE`, container names) holds by Compose 2.32.4.
    case projectCheck
    /// See `PostModelPipeline+IncludeCheck.swift`: whether what the answer says about Compose's top-level
    /// `include:` (redefinitions that conflict, relative paths, the included `.env`, `env_file:`, missing
    /// files, ignored keys) holds by Compose 2.32.4.
    case includeCheck
    /// See `PostModelPipeline+ExtendsCheck.swift`: whether what the answer says about a Compose service's
    /// `extends:` (what is inherited and merged, base files, `.env`, override files, `-f`) holds by Compose
    /// 2.32.4.
    case extendsCheck
    /// See `PostModelPipeline+ResourcesCheck.swift`: whether what the answer says about a Compose service's
    /// resource limits (`deploy.resources` without Swarm, both forms set, reservations, swap, units, `cpus`,
    /// `cpu_shares`, OOM kills, GPUs) holds by Compose 2.32.4 and Engine 27.4.
    case resourcesCheck
    /// See `PostModelPipeline+LoggingCheck.swift`: whether what the answer says about a Compose service's
    /// `logging:` block (default rotation, `docker logs` with remote drivers, which drivers take `max-size`,
    /// quoting, `restart` versus `up -d`) holds by Compose 2.32.4 and Engine 27.4.
    case loggingCheck
    /// See `PostModelPipeline+HardeningCheck.swift`: whether what the answer says about a Compose service's
    /// hardening keys (`read_only`, `tmpfs`, `cap_add`/`cap_drop`, `privileged`, `no-new-privileges`, `user`)
    /// holds by Compose 2.32.4 and Engine 27.4.
    case hardeningCheck
    /// See `PostModelPipeline+KernelCheck.swift`: whether what the answer says about a Compose service's
    /// `ulimits`, `sysctls` and `shm_size` holds by Compose 2.32.4 and Engine 27.4.
    case kernelCheck
    /// See `PostModelPipeline+NamespaceCheck.swift`: whether what the answer says about a Compose service's
    /// `pid:`, `ipc:`, `uts:` and `cgroup:` holds by Compose 2.32.4 and Engine 27.4.
    case namespaceCheck
    /// See `PostModelPipeline+HookCheck.swift`: whether what the answer says about a Compose service's
    /// `post_start` and `pre_stop` hooks holds by Compose 2.32.4 and Engine 27.4.
    case hookCheck
    case metering
    /// See `LiveUsageRecovery.swift`: a call that streamed and never reported its usage, bounded,
    /// held at the upper bound, and settled from OpenRouter's billing record.
    case usageRecovery
    case budgetSettle
    case tracing
}
