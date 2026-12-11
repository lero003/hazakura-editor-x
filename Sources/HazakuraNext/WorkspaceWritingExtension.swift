import AppKit
import HazakuraNextCore
import Observation
import SwiftUI

@MainActor
protocol WorkspaceWritingExtension: AnyObject, Observable {
    var hasPresentedSheet: Bool { get }
    var sheet: WorkspaceExtensionSheet? { get }
    var notice: String? { get set }
    var tool: WorkspaceExtensionTool? { get }
    func settings(_ preferences: Binding<WritingOptions>, language: WorkspaceMenuLanguage, requestID: UUID) -> WorkspaceExtensionSettings
    func preferencesWillChange(to options: WritingOptions)
    func tabsChanged(_ tabs: ScratchTabs)
    func dismissPresentedSheets()
    func windowChanged()
    func stop()
    func abandon()
}

@MainActor
struct WorkspaceExtensionSheet: Identifiable {
    let id: UUID
    let dismiss: () -> Void
    let content: (Color, @escaping () -> Void) -> AnyView
}

struct WorkspaceExtensionSheetContent: View {
    let sheet: WorkspaceExtensionSheet
    @Environment(\.hazakuraTheme) private var theme

    var close: (() -> Void)? = nil

    var body: some View { sheet.content(theme.paper, close ?? sheet.dismiss) }
}

struct WorkspaceExtensionSettings {
    enum Row {
        case toggle(String, Binding<Bool>)
        case note(String)
        case command(String, () -> WorkspaceExtensionSheet?)
    }

    let title: String
    let rows: [Row]
}

struct WorkspaceExtensionTool {
    let title: String
    let accessibilityLabel: String
    let help: String
    let activate: () -> Bool?
    let guide: (Binding<Bool>, @escaping (String, @escaping () -> Void) -> AnyView) -> AnyView
}

@MainActor
struct WorkspaceExtensionCommand {
    let title: String
    var isEnabled: (WorkspaceSession) -> Bool
    var perform: (WorkspaceSession) -> Void
}

@MainActor
struct WorkspaceExtensionConfiguration {
    var makeExtension: (WorkspaceSession) -> any WorkspaceWritingExtension
    var editCommands: (WorkspaceMenuLanguage, Bool) -> [WorkspaceExtensionCommand]
    var developmentCommands: (WorkspaceMenuLanguage) -> [WorkspaceExtensionCommand]
}
