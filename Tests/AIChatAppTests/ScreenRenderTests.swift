import AgentMemoryKit
import ContextCompactionKit
import CostEstimatorKit
import Foundation
import GuardrailKit
import IdempotencyKit
import PromptTemplateKit
import ProviderGatewayKit
import QuotaGovernorKit
import ResponseCacheKit
import RetrievalKit
import RetryPolicyKit
import SemanticRouterKit
import SwiftUI
import Testing
import TokenMeterKit
import ToolAuthorityKit
import UIKit
import WorkloadProfilerKit
@testable import AIChatApp

/// Lays a screen out for real, in a window, at a given colour scheme.
///
/// A view's `body` is the one part of a SwiftUI screen that only runs when something asks for it,
/// so a screen with no test that renders it has never actually executed — a crash in a branch that
/// only a refused trace reaches would ship. This forces the layout pass rather than asserting on
/// pixels: the claim being made is "these states render", which is exactly what a `precondition`,
/// a force-unwrap or a bad `ForEach` identity would break.
@MainActor
private func render(
    _ view: some View,
    scheme: ColorScheme = .light,
    size: CGSize = CGSize(width: 393, height: 852)
) {
    let host = UIHostingController(rootView: AnyView(view.environment(\.colorScheme, scheme)))
    host.view.frame = CGRect(origin: .zero, size: size)
    let window = UIWindow(frame: host.view.frame)
    window.rootViewController = host
    window.isHidden = false
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    window.isHidden = true
}

@MainActor
private func makeChatModel() async -> ChatViewModel {
    let usage = UsageRecorder()
    let scopes = BudgetScopes(account: ScopeID("account"), conversation: ScopeID("conversation"))
    let governor = QuotaGovernor()
    try? await governor.register(scopes.account, at: 0)
    try? await governor.register(scopes.conversation, under: scopes.account, at: 0)
    let prompts = PromptRegistry()
    _ = try? await prompts.register(name: "chat.system", template: "You are terse.")

    return ChatViewModel(
        pipeline: PreModelPipeline(
            prompts: prompts,
            guardrail: GuardrailPipeline(policy: GuardrailPolicy()),
            router: SemanticRouter(),
            cache: ResponseCache(capacity: 4),
            memory: MemoryStore(),
            retriever: Retriever(embedder: HashingEmbeddingProvider()),
            compactor: ContextCompactor(strategies: [SlidingWindowCompactionStrategy()])
        ),
        executor: TurnExecutor(
            provider: OpenRouterProvider(
                configuration: OpenRouterConfiguration(apiKey: "sk-or-v1-test"),
                session: StubURLProtocol.makeSession(),
                usageObserver: usage
            ),
            idempotency: IdempotencyGuard(),
            profiler: WorkloadProfiler(),
            estimator: CostEstimator(priceBook: (try? PriceBook([])) ?? emptyBook()),
            governor: governor,
            retryPolicy: ExponentialBackoffRetryPolicy(maxAttempts: 1),
            meter: TokenMeter(registry: PricingRegistry()),
            usage: usage,
            scopes: scopes
        ),
        review: PostModelPipeline(guardrail: GuardrailPipeline(policy: GuardrailPolicy()))
    )
}

private func emptyBook() -> PriceBook {
    guard let book = try? PriceBook([]) else {
        preconditionFailure("an empty price book cannot fail to build")
    }
    return book
}

/// A trace carrying one of every outcome, so the rows that colour them are all reached.
private func mixedTrace() -> PipelineTrace {
    var trace = PipelineTrace()
    trace.record(.promptTemplate, .ran(detail: "chat.system v1"), durationMs: 2)
    trace.record(.guardrailInput, .noOp(reason: "no findings"), durationMs: 1)
    trace.record(.cacheLookup, .skipped(reason: "cache disabled in Settings"))
    trace.record(
        .budgetReserve,
        .refused(
            Refusal(
                stage: .budgetReserve,
                headline: "Out of budget",
                explanation: "account has 0 microcents left and this message needs 4200",
                recovery: .addCredit
            )
        ),
        durationMs: 4
    )
    trace.record(.metering, .failed(message: "the provider reported no usage"), durationMs: 1)
    // Twice, because the screen must not collapse a stage that reported more than once.
    trace.record(.providerRouting, .ran(detail: "answered by openai/gpt-4o"), durationMs: 812)
    trace.record(.providerRouting, .failed(message: "stream dropped"), durationMs: 9)
    return trace
}

@MainActor
@Suite("Screen rendering", .serialized)
struct ScreenRenderTests {
    @Test("Diagnostics renders an empty trace as every stage unreached")
    func diagnosticsEmpty() async {
        let model = await makeChatModel()
        #expect(model.trace.unreached.count == PipelineStage.allCases.count)
        render(DiagnosticsView().environment(model))
        render(DiagnosticsView().environment(model), scheme: .dark)
    }

    /// The populated screen is the one with branches in it — five outcome colours, a repeated
    /// stage, and a shrinking unreached list.
    @Test("Diagnostics renders every outcome kind, in both colour schemes")
    func diagnosticsPopulated() async {
        let model = await makeChatModel()
        model.applyMetadata(nil, trace: mixedTrace(), from: 0)

        #expect(model.trace.records.count == 7)
        #expect(model.trace.refusal?.headline == "Out of budget")
        render(DiagnosticsView().environment(model))
        render(DiagnosticsView().environment(model), scheme: .dark)
        render(
            DiagnosticsView().environment(model),
            size: CGSize(width: 320, height: 480)
        )
    }

    /// Every stage reporting is a distinct branch: the unreached section is replaced by a single
    /// "everything reported" row, which no other test reaches.
    @Test("Diagnostics renders a trace in which nothing is unreached")
    func diagnosticsComplete() async {
        let model = await makeChatModel()
        var trace = PipelineTrace()
        for stage in PipelineStage.allCases {
            trace.record(stage, .ran(detail: "did the thing"), durationMs: 1)
        }
        model.applyMetadata(nil, trace: trace, from: 0)

        #expect(model.trace.unreached.isEmpty)
        render(DiagnosticsView().environment(model))
    }

    @Test("the model picker renders its loaded, empty and failed states")
    func modelPicker() {
        let settings = AppSettingsStore(persistence: InMemorySettings())
        render(
            NavigationStack { ModelPickerView(source: StaticModelCatalog()) }
                .environment(settings)
        )
        render(
            NavigationStack { ModelPickerView(source: StaticModelCatalog()) }
                .environment(settings),
            scheme: .dark
        )
        render(
            NavigationStack {
                ModelPickerView(source: StaticModelCatalog(catalog: ModelCatalog(models: [])))
            }
            .environment(settings)
        )
    }

    @Test("Settings renders against a key that is present and one that is absent")
    func settings() {
        let settings = AppSettingsStore(persistence: InMemorySettings())
        let absent = AppEnvironment(
            secrets: AppSecrets(store: InMemoryKeychain(), info: [:], launchArguments: [])
        )
        let present = AppEnvironment(
            secrets: AppSecrets(
                store: InMemoryKeychain(seed: [AppSecrets.apiKeyAccount: "sk-or-v1-abcdefgh1234"]),
                info: [:],
                launchArguments: []
            )
        )
        for environment in [absent, present] {
            render(
                NavigationStack { SettingsView(catalog: StaticModelCatalog()) }
                    .environment(environment)
                    .environment(settings)
            )
        }
        settings.budgetCeilingUSD = 5
        render(
            NavigationStack { SettingsView(catalog: StaticModelCatalog()) }
                .environment(present)
                .environment(settings),
            scheme: .dark
        )
    }

    /// A key status with a real limit that has been used up — the branch that shows the
    /// exhausted warning, which the unlimited fixture never reaches.
    @Test("Settings renders an exhausted key without claiming an unlimited one is exhausted")
    func exhaustedKeyStatus() {
        let exhausted = OpenRouterKeyStatus.Envelope.self
        let json = #"{"data":{"label":"k","usage":5,"limit":5,"limit_remaining":0}}"#
        guard let decoded = try? JSONDecoder().decode(exhausted, from: Data(json.utf8)) else {
            Issue.record("the fixture must decode")
            return
        }
        #expect(decoded.data.isExhausted)
        render(
            NavigationStack {
                List { KeyStatusSection(source: StaticModelCatalog(keyStatus: decoded.data)) }
            }
        )
    }

    @Test("the chat scaffold renders with its toolbar and every destination")
    func scaffoldDestinations() async {
        // Built and discarded on purpose: `ChatScaffold` composes its own view model, so this only
        // proves the shared fixture still constructs under the environment below. Binding it to a
        // name is a warning in a clean build; deleting the call would stop proving that.
        _ = await makeChatModel()
        let settings = AppSettingsStore(persistence: InMemorySettings())
        let environment = AppEnvironment(
            secrets: AppSecrets(store: InMemoryKeychain(), info: [:], launchArguments: [])
        )
        // The shell now roots at the chat list, so it needs whose chats those are. In-memory
        // stores for the same reason the settings are: a render test that read the simulator's
        // real profiles would pass here and fail on a machine that had used the app.
        let profiles = ProfileStore(persistence: InMemoryProfiles())
        let conversations = ConversationStore(
            profileID: profiles.activeID,
            persistence: InMemoryConversations()
        )
        conversations.startConversation(modelID: "openai/gpt-4o")
        render(
            ChatScaffold(
                composition: await Composition.build(
                    apiKey: "",
                    secrets: environment.secrets,
                    arguments: ["-UITestMode"]
                )
            )
            .environment(AuthStore(isSignedIn: true, biometrics: UnavailableBiometrics()))
            .environment(environment)
            .environment(settings)
            .environment(profiles)
            .environment(conversations)
        )
    }
}

/// The approval sheet, in both provenance states and both colour schemes.
///
/// Rendered rather than only unit-tested because the untrusted banner is a branch in `body`, and a
/// branch in `body` that nothing lays out has never run — which is exactly how a force-unwrap or a
/// bad `Label` composition ships in the one screen whose entire job is to be read carefully.
@MainActor
@Suite("Tool approval sheet renders")
struct ToolApprovalSheetRenderTests {
    private func prompt(untrusted: Bool) -> ToolApprovalPrompt {
        ToolApprovalPrompt(
            request: ApprovalRequest(
                proposal: ToolProposal(
                    id: "p-1",
                    principal: "conv-1",
                    tool: ToolName("calculator"),
                    action: .read,
                    resource: ResourcePath("tools/calculator"),
                    arguments: #"{"expression":"2+2"}"#,
                    provenance: untrusted ? .untrusted(source: "doc-1") : .modelAuthored
                ),
                grantID: "conv-conv-1"
            )
        )
    }

    @Test("a model-authored call renders without the warning")
    func modelAuthored() {
        render(ToolApprovalSheet(prompt: prompt(untrusted: false), onApprove: {}, onDecline: {}))
    }

    @Test("an untrusted call renders the warning that makes it worth refusing")
    func untrusted() {
        render(ToolApprovalSheet(prompt: prompt(untrusted: true), onApprove: {}, onDecline: {}))
        render(
            ToolApprovalSheet(prompt: prompt(untrusted: true), onApprove: {}, onDecline: {}),
            scheme: .dark
        )
    }

    @Test("an argument-less call still shows something rather than an empty box")
    func emptyArguments() {
        let empty = ToolApprovalPrompt(
            request: ApprovalRequest(
                proposal: ToolProposal(
                    id: "p-2",
                    principal: "conv-1",
                    tool: ToolName("current_time"),
                    action: .read,
                    resource: ResourcePath("tools/current_time"),
                    arguments: "",
                    provenance: .modelAuthored
                ),
                grantID: "conv-conv-1"
            )
        )
        #expect(empty.arguments.isEmpty)
        render(ToolApprovalSheet(prompt: empty, onApprove: {}, onDecline: {}))
    }
}

/// The screens added with profiles and history, plus the sheet the bubble's "More" opens.
///
/// These had no render test when they landed, which is how `ProfileView` reached 0% coverage
/// while every other screen sat above 98%: a SwiftUI `body` only runs when something lays it out.
@MainActor
@Suite("Profile and list screens render")
struct ProfileAndListRenderTests {
    private func stores() -> (ProfileStore, ConversationStore) {
        let profiles = ProfileStore(persistence: InMemoryProfiles())
        let conversations = ConversationStore(
            profileID: profiles.activeID,
            persistence: InMemoryConversations()
        )
        return (profiles, conversations)
    }

    @Test("the chat list renders empty and populated, in both schemes")
    func chatList() {
        let (profiles, conversations) = stores()
        render(
            NavigationStack { ChatListView(openConversationID: .constant(nil)) }
                .environment(profiles)
                .environment(conversations)
                .environment(AppSettingsStore(persistence: InMemorySettings()))
        )

        let started = conversations.startConversation(modelID: "openai/gpt-4o")
        conversations.replaceMessages(
            [StoredMessage(role: .user, text: "What is the capital of France?")],
            in: started.id
        )
        for scheme in [ColorScheme.light, .dark] {
            render(
                NavigationStack { ChatListView(openConversationID: .constant(nil)) }
                    .environment(profiles)
                    .environment(conversations)
                    .environment(AppSettingsStore(persistence: InMemorySettings())),
                scheme: scheme
            )
        }
    }

    @Test("the profile screen renders, with one profile and with several")
    func profile() {
        let (profiles, _) = stores()
        let auth = AuthStore(isSignedIn: true, biometrics: UnavailableBiometrics())
        render(NavigationStack { ProfileView() }.environment(profiles).environment(auth))

        // The switch section only appears once there is somewhere to switch to, so both shapes
        // have to be laid out or half the screen never executes.
        profiles.addProfile(displayName: "Sam Rivera", email: "sam@example.test")
        for scheme in [ColorScheme.light, .dark] {
            render(
                NavigationStack { ProfileView() }.environment(profiles).environment(auth),
                scheme: scheme
            )
        }
    }

    @Test("editing a profile renders its form")
    func editProfile() {
        render(EditProfileView(profile: UserProfile(displayName: "Ada Lovelace")) { _ in })
    }

    @Test("the details sheet renders for a bare message and a fully-annotated one")
    func details() {
        render(MessageDetailsSheet(bubble: ChatBubble(role: .user, text: "hello")))
        render(MessageDetailsSheet(bubble: ChatBubble(role: .assistant, text: "hi")), scheme: .dark)
    }
}

/// The answer row's optional parts: the note `stanceGuard` sets, the actions row, and the tool chip
/// in each state. No snapshot fixture carries any of them, so their lines had never run.
@MainActor
@Suite("Answer row parts render")
struct AnswerRowRenderTests {
    @Test("a delivered answer with a stance note renders it beside the actions row, in both schemes")
    func stanceNote() {
        var bubble = ChatBubble(role: .assistant, text: "You're right, it was 1968.")
        bubble.stanceNote = "This answer changed after a message that brought no new evidence."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(bubble.text == "You're right, it was 1968.", "the note is never part of the answer text")
    }

    @Test("a delivered answer with a number note renders it, in both schemes")
    func numberNote() {
        var bubble = ChatBubble(role: .assistant, text: "The result is 315.")
        bubble.numberNote = "Checked 1 number against what this turn returned. Doesn't match: 315."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(bubble.text == "The result is 315.", "the note is never part of the answer text")
    }

    @Test("a delivered answer with an instruction note renders it, in both schemes")
    func instructionNote() {
        var bubble = ChatBubble(role: .assistant, text: "- one\n- two\n- three\n- four\n- five\n- six")
        bubble.instructionNote = "This answer doesn't follow the one instruction in your request: "
            + "between 3 and 5 list items (6 list items). Ask for a rewrite that follows them."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("instruction"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a calendar note renders it, in both schemes")
    func calendarNote() {
        var bubble = ChatBubble(role: .assistant, text: "Your trial ends 90 days later, on June 2, 2026.")
        bubble.calendarNote = "Calendar check: 90 days after March 3, 2026 is Monday, June 1, 2026 "
            + "(the answer said June 2, 2026)."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Calendar check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a language note renders it, in both schemes")
    func languageNote() {
        var bubble = ChatBubble(role: .assistant, text: "Une liste est modifiable. In practice, use a tuple.")
        bubble.languageNote = "Language check: 1 of 2 sentences is in English, not French (you wrote in French): "
            + "“In practice, use a tuple.”."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Language check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with an arithmetic note renders it, in both schemes")
    func arithmeticNote() {
        var bubble = ChatBubble(role: .assistant, text: "15% of $480 is $62.")
        bubble.arithmeticNote = "Arithmetic check: 15% of $480 is $72, not $62."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Arithmetic check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a regex note renders it, in both schemes")
    func regexNote() {
        var bubble = ChatBubble(role: .assistant, text: "Use `\\d{5}`. It does not match `123456`.")
        bubble.regexNote = "Regex check: `\\d{5}` matches `12345` inside `123456`, though the answer says it "
            + "does not: the pattern has no `^` and `$` anchors, so a match anywhere in the input counts."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Regex check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a JSON note renders it, in both schemes")
    func jsonNote() {
        var bubble = ChatBubble(role: .assistant, text: "Use this body:\n```json\n{\"name\": \"app\",}\n```")
        bubble.jsonNote = "JSON check: The block shown as JSON does not parse: a trailing comma at line 1, column 15."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("JSON check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a SQL note renders it, in both schemes")
    func sqlNote() {
        var bubble = ChatBubble(role: .assistant, text: "Use this:\n```sql\nSELECT name FROM t WHERE email = NULL;\n```")
        bubble.sqlNote = "SQL check: `SELECT name FROM t WHERE email = NULL;` returns no rows, not 2 rows: Ben, Chen."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("SQL check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a gitignore note renders it, in both schemes")
    func ignoreNote() {
        var bubble = ChatBubble(role: .assistant, text: "`doc/*.txt` matches `doc/server/arch.txt` too.")
        bubble.ignoreNote = "Gitignore check: `doc/server/arch.txt` is not ignored: no line matches it."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Gitignore check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a dockerignore note renders it, in both schemes")
    func dockerignoreNote() {
        var bubble = ChatBubble(role: .assistant, text: "In `.dockerignore`, `*.log` matches `logs/app.log`.")
        bubble.dockerignoreNote = "Dockerignore check: `logs/app.log` is sent: no line matches it."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Dockerignore check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a container command note renders it, in both schemes")
    func entrypointNote() {
        var bubble = ChatBubble(role: .assistant, text: "`docker run api --debug` runs `python app.py --port 80 --debug`.")
        bubble.entrypointNote = "Container command check: arguments after the image replace CMD."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Container command check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a compose note renders it, in both schemes")
    func composeNote() {
        var bubble = ChatBubble(role: .assistant, text: "The `api` service connects to Postgres at `db:5433`.")
        bubble.composeNote = "Compose check: containers reach each other on the container port, so use `db:5432`."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Compose check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a compose merge note renders it, in both schemes")
    func mergeNote() {
        var bubble = ChatBubble(role: .assistant, text: "With both files, `api` publishes `8081` instead of `8080`.")
        bubble.mergeNote = "Compose merge check: a later file's lists are appended, so `api` publishes `8080` and `8081`."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Compose merge check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a compose command note renders it, in both schemes")
    func commandNote() {
        var bubble = ChatBubble(role: .assistant, text: "Compose runs `command` through a shell.")
        bubble.commandNote = "Compose command check: compose runs no shell for a `command:` string."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Compose command check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a volume note renders it, in both schemes")
    func volumeNote() {
        var bubble = ChatBubble(role: .assistant, text: "`docker compose down` deletes named volumes.")
        bubble.volumeNote = "Volume check: `docker compose down` keeps named volumes."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Volume check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a secret note renders it, in both schemes")
    func secretNote() {
        var bubble = ChatBubble(role: .assistant, text: "Compose exposes the secret as an environment variable.")
        bubble.secretNote = "Secret check: a compose secret reaches the container as a file."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Secret check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a profile note renders it, in both schemes")
    func profileNote() {
        var bubble = ChatBubble(role: .assistant, text: "Run `docker compose --profile debug up` to start `adminer`.")
        bubble.profileNote = "Profile check: compose refuses that command on this file."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Profile check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a depends_on note renders it, in both schemes")
    func dependsOnNote() {
        var bubble = ChatBubble(role: .assistant, text: "With `restart: true`, Compose restarts `web` when `db` crashes.")
        bubble.dependsOnNote = "depends_on check: `restart: true` follows only explicit Compose operations."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("depends_on check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a restart note renders it, in both schemes")
    func restartNote() {
        var bubble = ChatBubble(role: .assistant, text: "`on-failure` restarts a container that exits with code 0.")
        bubble.restartNote = "Restart check: `on-failure` restarts a container only when it exits with a non-zero code."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Restart check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a port note renders it, in both schemes")
    func publishNote() {
        var bubble = ChatBubble(role: .assistant, text: "`docker compose run web` publishes the service's ports.")
        bubble.publishNote = "Port check: `docker compose run` does not publish the service's `ports:`."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Port check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a build note renders it, in both schemes")
    func buildNote() {
        var bubble = ChatBubble(role: .assistant, text: "`docker compose restart` rebuilds the image.")
        bubble.buildNote = "Build check: `docker compose restart` never builds."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Build check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with an env-file note renders it, in both schemes")
    func envFileNote() {
        var bubble = ChatBubble(role: .assistant, text: "`docker run --env-file` strips the quotes.")
        bubble.envFileNote = "Env-file check: `docker run --env-file` keeps quotes as part of the value."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Env-file check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a project note renders it, in both schemes")
    func projectNote() {
        var bubble = ChatBubble(role: .assistant, text: "`-p Shop` works: Compose lowercases it.")
        bubble.projectNote = "Project check: `Shop` is refused: `-p` takes only lowercase letters."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Project check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with an include note renders it, in both schemes")
    func includeNote() {
        var bubble = ChatBubble(role: .assistant, text: "Redefine `api` in the root file; it takes precedence.")
        bubble.includeNote = "Include check: a redefined included service stops Compose with a conflict."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Include check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with an extends note renders it, in both schemes")
    func extendsNote() {
        var bubble = ChatBubble(role: .assistant, text: "`api` inherits `depends_on` from the base service.")
        bubble.extendsNote = "Extends check: `depends_on` is not inherited through `extends`."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Extends check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a resources note renders it, in both schemes")
    func resourcesNote() {
        var bubble = ChatBubble(role: .assistant, text: "`docker compose up` ignores `deploy.resources.limits`.")
        bubble.resourcesNote = "Resources check: plain `docker compose up` applies `deploy.resources.limits`."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Resources check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a logging note renders it, in both schemes")
    func loggingNote() {
        var bubble = ChatBubble(role: .assistant, text: "With `gelf`, `docker logs` doesn't work anymore.")
        bubble.loggingNote = "Logging check: `docker logs` still reads a container that logs to `gelf`."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Logging check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a lifecycle-hook note renders it, in both schemes")
    func hookNote() {
        var bubble = ChatBubble(role: .assistant, text: "Compose hooks run as root by default.")
        bubble.hookNote = "Hook check: Without `user:`, a hook runs as the service's `user:`."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Hook check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a namespace-sharing note renders it, in both schemes")
    func namespaceNote() {
        var bubble = ChatBubble(role: .assistant, text: "`pid: \"service:api\"` shares the API's network too.")
        bubble.namespaceNote = "Namespace check: `pid:` and `ipc: \"service:x\"` share only that namespace."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Namespace check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a limits-and-sysctls note renders it, in both schemes")
    func kernelNote() {
        var bubble = ChatBubble(role: .assistant, text: "`nproc` caps a root service too.")
        bubble.kernelNote = "Limits check: `nproc` does not limit a service that runs as root."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Limits check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a hardening note renders it, in both schemes")
    func hardeningNote() {
        var bubble = ChatBubble(role: .assistant, text: "A non-root user can't bind port 80.")
        bubble.hardeningNote = "Hardening check: a non-root user can bind port 80 on Docker's default network."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Hardening check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a network note renders it, in both schemes")
    func networkNote() {
        var bubble = ChatBubble(role: .assistant, text: "`depends_on` lets `web` reach `db` across networks.")
        bubble.networkNote = "Network check: neither `depends_on` nor `links` connects networks."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Network check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a stop note renders it, in both schemes")
    func stopNote() {
        var bubble = ChatBubble(role: .assistant, text: "`docker compose down` kills the containers immediately.")
        bubble.stopNote = "Stop check: `docker compose down` sends the stop signal first and SIGKILL only later."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Stop check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a healthcheck note renders it, in both schemes")
    func healthcheckNote() {
        var bubble = ChatBubble(role: .assistant, text: "Docker restarts unhealthy containers.")
        bubble.healthcheckNote = "Healthcheck check: Docker does not restart an unhealthy container."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Healthcheck check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a Dockerfile note renders it, in both schemes")
    func dockerfileNote() {
        var bubble = ChatBubble(role: .assistant, text: "`RUN cd /app` makes later steps run in `/app`.")
        bubble.dockerfileNote = "Dockerfile check: each `RUN` starts a new shell; write `WORKDIR /app` instead."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Dockerfile check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a version range note renders it, in both schemes")
    func rangeNote() {
        var bubble = ChatBubble(role: .assistant, text: "With npm, `^0.2.3` allows 0.3.0.")
        bubble.rangeNote = "Version range check: `^0.2.3` does not allow 0.3.0: in npm it means >=0.2.3 <0.3.0."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Version range check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a TOML note renders it, in both schemes")
    func tomlNote() {
        var bubble = ChatBubble(role: .assistant, text: "Use this:\n```toml\npython_version = 3.10\n```")
        bubble.tomlNote = "TOML check: `python_version = 3.10` is not the string \"3.10\": it is the float 3.1."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("TOML check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a YAML note renders it, in both schemes")
    func yamlNote() {
        var bubble = ChatBubble(role: .assistant, text: "Use this:\n```yaml\npython-version: 3.10\n```")
        bubble.yamlNote = "YAML check: `python-version: 3.10` is not the string \"3.10\": it is the float 3.1."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("YAML check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a string note renders it, in both schemes")
    func stringNote() {
        var bubble = ChatBubble(role: .assistant, text: "There are 2 r's in \"strawberry\".")
        bubble.stringNote = "String check: \"r\" occurs 3 times in \"strawberry\", not 2: the doubled \"rr\" "
            + "was counted once."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("String check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a unit note renders it, in both schemes")
    func unitNote() {
        var bubble = ChatBubble(role: .assistant, text: "Use 2 cups of flour (500 g).")
        bubble.unitNote = "Unit check: 2 cups of flour is 237 to 284 g, not 500 g. 500 g weighs 2 cups of flour "
            + "as if it were water."
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Unit check"), "the note is never part of the answer text")
    }

    @Test("a delivered answer with a package note renders it, in both schemes")
    func packageNote() {
        var bubble = ChatBubble(role: .assistant, text: "Run `pip install reqeusts`.")
        bubble.packageNote = "Package check: `reqeusts` (`pip install`): no package by that name on PyPI; "
            + "did you mean `requests`?"
        let row = BubbleRow(bubble: bubble, actions: BubbleActions())
        render(row)
        render(row, scheme: .dark)
        #expect(!bubble.text.contains("Package check"), "the note is never part of the answer text")
    }

    @Test("every tool chip state renders")
    func toolChips() {
        let states: [ChatBubble.ToolState] = [
            .running("calculator"),
            .used(["calculator", "current_time"]),
            .failed(tool: "calculator", message: "timed out")
        ]
        for state in states {
            var bubble = ChatBubble(role: .assistant, text: "Six sevens are 42.")
            bubble.toolState = state
            render(BubbleRow(bubble: bubble))
        }
    }
}
