import Foundation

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
    /// Set when what the answer says about publishing ports does not hold by the engine or compose.
    var publishNote: String?
    /// Set when what the answer says about building images with Compose does not hold by compose.
    var buildNote: String?
    /// Set when what the answer says about env-file syntax does not hold for the parser that reads the file.
    var envFileNote: String?
    /// Set when what the answer says about how Compose finds and names a project does not hold.
    var projectNote: String?
    /// Set when what the answer says about Compose's `include:` does not hold.
    var includeNote: String?
    /// Set when what the answer says about a Compose service's `extends:` does not hold.
    var extendsNote: String?
    /// Set when what the answer says about a Compose service's resource limits does not hold.
    var resourcesNote: String?
    /// Set when what the answer says about a Compose service's `logging:` block does not hold.
    var loggingNote: String?
    /// Set when what the answer says about a Compose service's hardening keys does not hold.
    var hardeningNote: String?
    /// Set when what the answer says about a service's `ulimits`, `sysctls` or `shm_size` does not hold.
    var kernelNote: String?
    /// Set when what the answer says about a service's `pid:`, `ipc:`, `uts:` or `cgroup:` does not hold.
    var namespaceNote: String?
    /// Set when what the answer says about a service's `post_start` or `pre_stop` hooks does not hold.
    var hookNote: String?
}
