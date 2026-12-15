import HazakuraNextCore
import SwiftUI

struct CopyFilePathAction: View {
    let path: String?
    let language: WorkspaceMenuLanguage

    var body: some View {
        if let path {
            Button(language.title("フルパスをコピー", "Copy Full Path", "ふるぱすをこぴー"), systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
    }
}
