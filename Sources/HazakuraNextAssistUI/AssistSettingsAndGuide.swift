import HazakuraNextCore
import SwiftUI

package enum AssistSettingsCopy {
    @MainActor package static func systemModelStatus(hasCoordinator: Bool) -> String {
        guard hasCoordinator else { return "このビルドではシステムの推敲を利用できません。" }
        return switch AssistSystemBackend.status() {
        case .available: "Apple Intelligence の推敲を利用できます。"
        case .deviceNotEligible: "このMacは Apple Intelligence の対象外です。"
        case .appleIntelligenceNotEnabled: "Apple Intelligence はシステム設定でオフになっています。"
        case .modelNotReady: "システムのモデルを準備中です。"
        case .localeUnsupported: "現在の言語はシステムのモデルに対応していません。"
        case .unavailable: "現在システムのモデルを利用できません。"
        }
    }
}

package struct AssistGuide: View {
    let language: WorkspaceMenuLanguage
    let canStop: Bool
    let settingsButton: (String, @escaping () -> Void) -> AnyView
    let stop: () -> Void
    let openSettings: () -> Void
    @Binding private var isVisible: Bool

    package init(language: WorkspaceMenuLanguage, canStop: Bool, settingsButton: @escaping (String, @escaping () -> Void) -> AnyView,
                 stop: @escaping () -> Void, openSettings: @escaping () -> Void, isVisible: Binding<Bool>) {
        self.language = language
        self.canStop = canStop
        self.settingsButton = settingsButton
        self.stop = stop
        self.openSettings = openSettings
        _isVisible = isVisible
    }

    package var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").accessibilityHidden(true)
            if canStop {
                Button(language.title("候補の生成を中止", "Stop generating", "こうほづくりをやめる")) {
                    isVisible = false
                    stop()
                }
            } else {
                Text(language.title("本文を選択して「推敲」をクリックしてください。",
                                    "Select text and click Assist.", "ほんぶんをえらんで、すいこうをおしてください。"))
            }
            Spacer()
            settingsButton(language.title("推敲の設定…", "Assist Settings…", "すいこうのせってい…")) {
                isVisible = false
                openSettings()
            }
            Button { isVisible = false } label: { Image(systemName: "xmark") }
                .accessibilityLabel(language.title("閉じる", "Close", "とじる"))
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
    }
}
