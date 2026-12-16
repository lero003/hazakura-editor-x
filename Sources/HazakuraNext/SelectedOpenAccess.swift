import Foundation
import HazakuraNextCore

/// Owns an explicit system selection, native drop, or resumed workspace.
/// A validated descendant borrows the scope of its retained selection.
final class SelectedOpenAccess {
    let url: URL
    private let needsStop: Bool
    private var folderSelection: SelectedOpenAccess?
    var hasFolderSelection: Bool { folderSelection != nil }

    /// A file delivered by Finder or a picker keeps its own scope. The caller
    /// has also matched the explicitly selected workspace to this file.
    func retainWorkspace(_ folder: SelectedOpenAccess) {
        folderSelection = folder
    }

    /// A save panel may grant only the leaf while a prior folder grant makes
    /// the atomic write possible. Keep only the matching parent for later saves.
    func retainSaveFolder(from prior: SelectedOpenAccess?, sidebar: SelectedOpenAccess?) {
        guard folderSelection == nil else { return }
        folderSelection = [prior?.folderSelection, sidebar].compactMap { $0 }.first {
            $0 !== self && SelectedTextCopyWriter.matchesSaveParent($0.url, of: url)
        }
    }

    /// NSOpenPanel has already started the implicit scope for its accepted URL.
    /// A resumed workspace supplies whether it explicitly started a scope.
    init(url: URL, needsStop: Bool = true) {
        self.url = url
        self.needsStop = needsStop
        folderSelection = nil
    }

    /// A native drop is not an NSOpenPanel response. Balance only a scope started here.
    /// A false return supplies no grant; the reader still needs ordinary OS access.
    init(droppedURL: URL) {
        url = droppedURL
        needsStop = droppedURL.startAccessingSecurityScopedResource()
        folderSelection = nil
    }

    init(validatedDescendant url: URL, retaining folder: SelectedOpenAccess) {
        self.url = url
        needsStop = false
        folderSelection = folder
    }

    deinit {
        if needsStop { url.stopAccessingSecurityScopedResource() }
    }
}
