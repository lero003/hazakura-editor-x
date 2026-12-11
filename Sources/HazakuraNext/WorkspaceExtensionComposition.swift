import AppKit

@MainActor
enum WorkspaceExtensionComposition {
    #if HAZAKURA_DIRECT_RELEASE
    static let development: WorkspaceExtensionConfiguration? = nil
    static func configurationForCandidate(isDirect: Bool) -> WorkspaceExtensionConfiguration? { nil }
    #else
    static let development: WorkspaceExtensionConfiguration? = .assist()

    static func configurationForCandidate(isDirect: Bool) -> WorkspaceExtensionConfiguration? {
        isDirect ? nil : .assist(coordinator: systemCoordinator())
    }

    static func configurationForRunningHost() -> WorkspaceExtensionConfiguration {
        let coreAI = CoreAIHostConfiguration.integrationForRunningHost()
        let coordinator = makeDevelopmentAssistCoordinator(bundleID: Bundle.main.bundleIdentifier) { coreAI?.generate }
        return .assist(coordinator: coordinator, management: coreAI?.management)
    }

    static func makeDevelopmentAssistCoordinator(
        bundleID: String?, configuredCoreAI: () -> AssistGenerationBackends.CoreAI?
    ) -> AssistGenerationCoordinator? {
        guard bundleID == EditorApplicationIdentity.developmentBundleID else { return nil }
        return systemCoordinator(coreAI: configuredCoreAI())
    }

    private static func systemCoordinator(coreAI: AssistGenerationBackends.CoreAI? = nil) -> AssistGenerationCoordinator {
        AssistGenerationCoordinator(backends: .init(system: { await AssistSystemBackend.generate($0) }, coreAI: coreAI))
    }

    static func makeDemo() -> AssistReviewDemoDelegate {
        AssistReviewDemoDelegate(session: WorkspaceSession(source: AssistReviewDemoDelegate.source))
    }
    #endif
}

#if !HAZAKURA_DIRECT_RELEASE
import HazakuraNextCore
import HazakuraNextAssist
import HazakuraNextAssistUI
import Observation
import SwiftUI

@MainActor @Observable
final class WorkspaceAssistIntegration: WorkspaceWritingExtension {
    private weak var session: WorkspaceSession?
    let coordinator: AssistGenerationCoordinator?
    private let coreAIManagementAccess: CoreAIModelManagement.Access?
    @ObservationIgnored private weak var activeReview: AssistReviewHandoff?
    let controller: WorkspaceAssistController?

    var notice: String?
    // One confirmed receipt for this window. Not a replay token, journal, or saved baseline.
    private var latestAppliedAssist: AssistNativeReview.Receipt?
    private(set) var appliedAssistReview: AppliedAssistReview?
    private(set) var assistReviewSample: AssistReviewSample?
    private(set) var coreAIManagementRequest: CoreAIManagementRequest?

    init(session: WorkspaceSession, coordinator: AssistGenerationCoordinator?, management: CoreAIModelManagement.Access?) {
        self.session = session
        self.coordinator = coordinator
        coreAIManagementAccess = management
        controller = coordinator != nil && session.hasRecovery && !session.recoveryUnavailable
            ? WorkspaceAssistController(session: session) : nil
    }

    func register(_ handoff: AssistReviewHandoff) {
        activeReview?.cancel()
        activeReview = handoff
    }

    func release(_ handoff: AssistReviewHandoff) {
        if activeReview === handoff { activeReview = nil }
    }

    func tabsChanged(_ tabs: ScratchTabs) {
        activeReview?.invalidateIfTargetChanged(.init(tabs))
        if let latestAppliedAssist, !tabs.tabs.contains(where: { $0.id == latestAppliedAssist.documentID }) {
            self.latestAppliedAssist = nil
        }
        if let appliedAssistReview, tabs.selectedID != appliedAssistReview.receipt.documentID || tabs.isComposing {
            self.appliedAssistReview = nil
        }
    }

    func dismissPresentedSheets() {
        if let id = coreAIManagementRequest?.id { dismissCoreAIManagement(id) }
        if let id = assistReviewSample?.id { dismissAssistReviewSample(id) }
        if let id = appliedAssistReview?.id { dismissAppliedAssistReview(id) }
    }

    func windowChanged() {
        activeReview?.cancel()
        latestAppliedAssist = nil
        appliedAssistReview = nil
        if let id = coreAIManagementRequest?.id { dismissCoreAIManagement(id) }
    }

    func preferencesWillChange(to options: WritingOptions) {
        controller?.stopIfDisabled(systemEnabled: options.localAssistEnabled, coreAIEnabled: options.coreAIEnabled)
    }

    func stop() { controller?.stop() }
    func abandon() { controller?.abandon() }

    var hasPresentedSheet: Bool {
        coreAIManagementRequest != nil || appliedAssistReview != nil || assistReviewSample != nil
    }

    var sheet: WorkspaceExtensionSheet? {
        if let request = coreAIManagementRequest {
            return .init(id: request.id, dismiss: { [weak self] in self?.dismissCoreAIManagement(request.id) }) { _, close in
                AnyView(CoreAIModelManagementView(management: request.management, language: request.language, close: close))
            }
        }
        if let sample = assistReviewSample {
            return .init(id: sample.id, dismiss: { [weak self] in self?.dismissAssistReviewSample(sample.id) }) { paper, _ in
                AnyView(AssistReviewSampleView().environment(\.assistReviewPaper, paper))
            }
        }
        if let review = appliedAssistReview {
            return .init(id: review.id, dismiss: { [weak self] in self?.dismissAppliedAssistReview(review.id) }) { paper, _ in
                AnyView(AppliedAssistReviewView(receipt: review.receipt).environment(\.assistReviewPaper, paper))
            }
        }
        return nil
    }

    var tool: WorkspaceExtensionTool? {
        guard let session, let controller else { return nil }
        let language = session.savedMenuLanguage
        return WorkspaceExtensionTool(
            title: language.title("推敲", "Assist", "すいこう"), accessibilityLabel: "Local Assist",
            help: language.title("Local Assist で選択範囲を推敲", "Refine the selection with Local Assist", "えらんだぶんをととのえる"),
            activate: { [weak session, weak controller] in
                guard let session, let controller else { return nil }
                if !session.writingOptions.localAssistEnabled, session.canRequestAppearanceSettings {
                    session.requestAppearanceSettings(opensAssist: true)
                    return nil
                }
                return !controller.openPanel()
            },
            guide: { [weak session, weak controller] visible, settingsButton in
                AnyView(AssistGuide(language: language, canStop: controller?.canStop == true,
                                    settingsButton: settingsButton,
                                    stop: { controller?.stop() },
                                    openSettings: { session?.requestAppearanceSettings(opensAssist: true) },
                                    isVisible: visible))
            }
        )
    }

    struct AppliedAssistReview: Identifiable {
        let id = UUID()
        let receipt: AssistNativeReview.Receipt
    }

    var canOpenAssistReviewSample: Bool { session?.canStartPresentationAction == true }
    var canShowAppliedAssistReview: Bool {
        guard let session, let latestAppliedAssist, session.window != nil, !session.hasUnconfirmedReviewedEdit else { return false }
        return latestAppliedAssist.documentID == session.tabs.selectedID && session.canStartPresentationAction
    }

    func recordAppliedAssist(_ receipt: AssistNativeReview.Receipt) {
        guard let session, receipt.origin == .workspace, receipt.confirmation == .nativeCallback,
              session.window != nil, let document = session.tabs.selectedTab?.document,
              receipt.documentID == document.id, receipt.appliedRevision == document.revision else { return }
        latestAppliedAssist = receipt
    }

    func requestAppliedAssistReview() {
        guard canShowAppliedAssistReview, let latestAppliedAssist else { return }
        appliedAssistReview = AppliedAssistReview(receipt: latestAppliedAssist)
    }

    func dismissAppliedAssistReview(_ id: UUID) {
        guard appliedAssistReview?.id == id else { return }
        appliedAssistReview = nil
    }
    func requestAssistReviewSample() {
        guard canOpenAssistReviewSample else { return }
        assistReviewSample = AssistReviewSample()
    }

    func dismissAssistReviewSample(_ id: UUID) {
        guard assistReviewSample?.id == id else { return }
        assistReviewSample = nil
    }

    struct CoreAIManagementRequest: Identifiable {
        let id = UUID()
        let management: CoreAIModelManagement
        let language: WorkspaceMenuLanguage
    }

    func modelManagementForSettings(_ id: UUID) -> CoreAIModelManagement? {
        guard let session, session.appearanceSettingsRequest?.id == id, let coreAIManagementAccess,
              session.hasRecovery, !session.recoveryUnavailable, coordinator?.hasCoreAI == true else { return nil }
        return CoreAIModelManagement(access: coreAIManagementAccess)
    }

    var canRequestCoreAIManagement: Bool {
        coreAIManagementAccess != nil && session?.hasRecovery == true && session?.recoveryUnavailable == false &&
            coordinator?.hasCoreAI == true && session?.canSetAppearance == true
    }

    func requestCoreAIManagement() {
        guard let session, canRequestCoreAIManagement, let coreAIManagementAccess else { return }
        coreAIManagementRequest = .init(management: CoreAIModelManagement(access: coreAIManagementAccess),
                                        language: session.savedMenuLanguage)
    }

    func dismissCoreAIManagement(_ id: UUID) {
        guard let request = coreAIManagementRequest, request.id == id else { return }
        request.management.invalidate()
        coreAIManagementRequest = nil
    }

    func settings(_ preferences: Binding<WritingOptions>, language: WorkspaceMenuLanguage,
                  requestID: UUID) -> WorkspaceExtensionSettings {
        let hasCoreAI = coordinator?.hasCoreAI == true
        func text(_ key: String) -> String { language.interfaceText(key) }
        var rows: [WorkspaceExtensionSettings.Row] = [
            .toggle(text("Local Assist を使用する"), preferences.localAssistEnabled),
            .toggle(text("推敲候補の差分を開いて表示"), preferences.assistDiffExpanded),
            .note(text(AssistSettingsCopy.systemModelStatus(hasCoordinator: coordinator != nil)))
        ]
        if hasCoreAI {
            rows.append(.toggle(text("Gemma 4 E4B でローカル推敲する"), preferences.coreAIEnabled))
            rows.append(.note(text("初回は「モデルを管理…」でモデルを取得します。設定を保存した後、本文を選択してツールバーの「推敲」をクリックしてください。")))
            rows.append(.command(text("モデルを管理…"), { [weak self] in
                guard let management = self?.modelManagementForSettings(requestID) else { return nil }
                return WorkspaceExtensionSheet(id: UUID(), dismiss: management.invalidate) { _, close in
                    AnyView(CoreAIModelManagementView(management: management, language: language,
                                                      close: close))
                }
            }))
        } else {
            rows.append(.note(text("Gemma 4 E4B の推敲には、Appleシリコン、macOS 27.2以降、モデル配信に対応したビルドが必要です。")))
        }
        return .init(title: "Local Assist", rows: rows)
    }
}

extension WorkspaceSession: AssistDemoHost {
    func setDemoComposing(_ composing: Bool, documentID: UUID) { setEditorComposition(composing, in: documentID) }

    var assistIntegration: WorkspaceAssistIntegration? { writingExtension as? WorkspaceAssistIntegration }
    var hasRecovery: Bool { recovery != nil }
    var assistIsEnabled: Bool { writingOptions.localAssistEnabled }
    var assistCoreAIIsEnabled: Bool { writingOptions.coreAIEnabled }
    var assistDiffIsExpanded: Bool { writingOptions.assistDiffExpanded }
    var assistSystemCoordinator: AssistGenerationCoordinator? { assistIntegration?.coordinator }
    var assistSystemNotice: String? {
        get { assistIntegration?.notice }
        set { assistIntegration?.notice = newValue }
    }

    var assistSelection: AssistSelectionSnapshot { .init(tabs) }
    var assistTargetTitle: String {
        tabs.selectedTab.map { Self.title(for: $0, language: savedMenuLanguage) } ?? ""
    }
    func assistEditLimitNotice(_ rejection: EditorSourceAdmission.Rejection) -> String {
        Self.editorReplacementLimitNotice(rejection, language: savedMenuLanguage)
    }

    func registerAssistReview(_ handoff: AssistReviewHandoff) { assistIntegration?.register(handoff) }
    func releaseAssistReview(_ handoff: AssistReviewHandoff) { assistIntegration?.release(handoff) }
    func recordAppliedAssist(_ receipt: AssistNativeReview.Receipt) { assistIntegration?.recordAppliedAssist(receipt) }
}

extension WorkspaceExtensionConfiguration {
    static func assist(coordinator: AssistGenerationCoordinator? = nil,
                       management: CoreAIModelManagement.Access? = nil) -> Self {
        Self(makeExtension: { WorkspaceAssistIntegration(session: $0, coordinator: coordinator, management: management) },
             editCommands: { language, canRecover in
                 guard coordinator != nil, canRecover else { return [] }
                 return assistEditCommands(language, hasCoreAI: coordinator?.hasCoreAI == true,
                                           hasManagement: management != nil)
             },
             developmentCommands: { language in
                 [.init(title: language.title("提案差分の表示サンプル…", "Suggestion Diff Sample…", "ていあんさぶんのひょうじさんぷる…"),
                        isEnabled: { $0.assistIntegration?.canOpenAssistReviewSample == true },
                        perform: { $0.assistIntegration?.requestAssistReviewSample() })]
             })
    }

    private static func assistEditCommands(_ language: WorkspaceMenuLanguage, hasCoreAI: Bool,
                                           hasManagement: Bool) -> [WorkspaceExtensionCommand] {
        var commands: [WorkspaceExtensionCommand] = []
        let backend = AssistGenerationRequest.Backend.coreAI(.gemma4E4BProviderV2)
        let systemTitle = hasCoreAI
            ? language.title("選択範囲を System で整える", "Refine Selection with System", "えらんだぶんを System でととのえる")
            : language.title("選択範囲を自然な文に整える（オンデバイス）", "Refine Selection (On Device)", "えらんだぶんをしぜんにととのえる（おんでばいす）")
        commands.append(assistCommand(systemTitle,
            isEnabled: { $0.canRequest }, perform: { $0.request() }))
        let conciseSystemTitle = hasCoreAI
            ? language.title("選択範囲を System で短く整える", "Shorten Selection with System", "えらんだぶんを System でみじかくととのえる")
            : language.title("選択範囲を短く整える（オンデバイス）", "Shorten Selection (On Device)", "えらんだぶんをみじかくととのえる（おんでばいす）")
        commands.append(assistCommand(conciseSystemTitle,
            isEnabled: { $0.canRequest }, perform: { $0.requestConciseSystemRewrite() }))
        let systemInstructionTitle = hasCoreAI
            ? language.title("選択範囲を System で整える（指示を入力）…", "Refine Selection with Custom Instructions (System)…",
                             "えらんだぶんを System でととのえる（しじをいれる）…")
            : language.title("選択範囲を指示に沿って整える（オンデバイス）…", "Refine Selection with Custom Instructions (On Device)…",
                             "えらんだぶんをしじにそってととのえる（おんでばいす）…")
        commands.append(assistCommand(systemInstructionTitle,
            isEnabled: { $0.canRequest }, perform: { $0.requestInstruction() }))
        if hasCoreAI {
            commands.append(assistCommand(language.title("選択範囲を Core AI で整える（Gemma 4 E4B v2）",
                                      "Refine Selection with Core AI (Gemma 4 E4B v2)",
                                      "えらんだぶんを Core AI でととのえる（Gemma 4 E4B v2）"),
            isEnabled: { $0.canRequest(backend: backend) }, perform: { $0.request(backend: backend) }))
            commands.append(assistCommand(language.title("選択範囲を Core AI で整える（指示を入力）…",
                                      "Refine Selection with Custom Instructions (Core AI)…",
                                      "えらんだぶんを Core AI でととのえる（しじをいれる）…"),
            isEnabled: { $0.canRequest(backend: backend) }, perform: { $0.requestInstruction(backend: backend) }))
        }
        commands.append(assistCommand(language.title("候補の生成を中止", "Stop Generating Suggestion", "こうほをつくるのをやめる"),
            isEnabled: { $0.canStop }, perform: { $0.stop() }))
        commands.append(.init(title: language.title("直近の採用差分…", "Last Applied Diff…", "さいごにさいようしたさぶん…"),
                              isEnabled: { $0.assistIntegration?.controller?.canPresentAppliedReview == true &&
                                  $0.assistIntegration?.canShowAppliedAssistReview == true },
                              perform: { $0.assistIntegration?.requestAppliedAssistReview() }))
        if hasCoreAI && hasManagement {
            commands.append(.init(title: language.title("Core AIモデルを管理…", "Manage Core AI Model…", "Core AIもでるをかんり…"),
                                  isEnabled: { $0.assistIntegration?.canRequestCoreAIManagement == true },
                                  perform: { $0.assistIntegration?.requestCoreAIManagement() }))
        }
        return commands
    }

    private static func assistCommand(_ title: String, isEnabled: @escaping (WorkspaceAssistController) -> Bool,
                                      perform: @escaping (WorkspaceAssistController) -> Void) -> WorkspaceExtensionCommand {
        .init(title: title,
              isEnabled: { $0.assistIntegration?.controller.map(isEnabled) == true },
              perform: { if let controller = $0.assistIntegration?.controller { perform(controller) } })
    }
}
#endif
