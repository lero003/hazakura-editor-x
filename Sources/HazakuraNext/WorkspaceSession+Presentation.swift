import Foundation

extension WorkspaceSession {
    /// One foreground presentation. Cancelled asynchronous work keeps its own reservation
    /// until the task exits, so releasing the sheet never releases a file operation early.
    enum Presentation: Identifiable {
        case markdown(MarkdownPreviewSnapshot)
        case book(BookPreviewRequest)
        case workspaceBook(WorkspaceBookRequest)
        case settings(AppearanceSettingsRequest)
        case lineJump(SourceNavigationRequest)
        case headingJump(SourceNavigationRequest)
        case sourceSearch(SourceNavigationRequest)
        case okf(OKFRequest)
        case recovery(UUID)

        var id: UUID {
            switch self {
            case .markdown(let request): request.id
            case .book(let request): request.id
            case .workspaceBook(let request): request.id
            case .settings(let request): request.id
            case .lineJump(let request): request.id
            case .headingJump(let request): request.id
            case .sourceSearch(let request): request.id
            case .okf(let request): request.id
            case .recovery(let id): id
            }
        }

        var blocksSourceEditing: Bool {
            switch self {
            case .okf, .recovery: false
            case .markdown, .book, .workspaceBook, .settings, .lineJump, .headingJump, .sourceSearch: true
            }
        }
    }

    func dismissWorkspacePresentation(_ id: UUID) {
        guard let presentation, presentation.id == id else { return }
        switch presentation {
        case .markdown: dismissMarkdownPreview(id)
        case .book: dismissBookPreview(id)
        case .workspaceBook: dismissWorkspaceBook(id)
        case .settings: dismissAppearanceSettings(id)
        case .lineJump: dismissLineJump(id)
        case .headingJump: dismissHeadingJump(id)
        case .sourceSearch: dismissSourceSearch(id)
        case .okf, .recovery: dismissPresentation(id)
        }
    }

    var showsRecovery: Bool {
        get {
            if case .recovery = presentation { return true }
            return false
        }
        set {
            if newValue {
                present(.recovery(UUID()))
            } else if case .recovery(let id) = presentation {
                dismissPresentation(id)
            }
        }
    }

    var markdownPreview: MarkdownPreviewSnapshot? {
        if case .markdown(let request) = presentation { return request }
        return nil
    }

    var bookPreviewRequest: BookPreviewRequest? {
        if case .book(let request) = presentation { return request }
        return nil
    }

    var workspaceBookRequest: WorkspaceBookRequest? {
        if case .workspaceBook(let request) = presentation { return request }
        return nil
    }

    var appearanceSettingsRequest: AppearanceSettingsRequest? {
        if case .settings(let request) = presentation { return request }
        return nil
    }

    var lineJumpRequest: SourceNavigationRequest? {
        if case .lineJump(let request) = presentation { return request }
        return nil
    }

    var headingJumpRequest: SourceNavigationRequest? {
        if case .headingJump(let request) = presentation { return request }
        return nil
    }

    var sourceSearchRequest: SourceNavigationRequest? {
        if case .sourceSearch(let request) = presentation { return request }
        return nil
    }

    var okfRequest: OKFRequest? {
        if case .okf(let request) = presentation { return request }
        return nil
    }
}
