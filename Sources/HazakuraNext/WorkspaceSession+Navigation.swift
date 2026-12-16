import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct SourceNavigationRequest: Identifiable {
        let id = UUID()
        let documentID: UUID
        let revision: UInt64
        let title: String
        let origin: NSRange?
        var originalSelections: [NSRange] = []
        let initialQuery: String
        let language: WorkspaceMenuLanguage
        fileprivate let initialHeadingOffset: Int?

        init(documentID: UUID, revision: UInt64, title: String, initialQuery: String = "",
                         language: WorkspaceMenuLanguage = .japanese, initialHeadingOffset: Int? = nil, origin: NSRange? = nil) {
            self.documentID = documentID
            self.revision = revision
            self.title = title
            self.origin = origin
            self.initialQuery = initialQuery
            self.language = language
            self.initialHeadingOffset = initialHeadingOffset
        }
    }

    struct SourceHeading: Identifiable, Sendable {
        let id: Int // Verified UTF-16 offset in the request's source snapshot.
        let line: Int
        let level: Int
        let title: String
        var canMoveUp = false
        var canMoveDown = false
    }

    enum SourceHeadings: Sendable {
        case available([SourceHeading])
        case unavailable(MarkdownPreview.Limit)
    }

    struct SourceSearchReport: Identifiable {
        let id: UUID
        let results: SourceSearch.Results
        let query: String
    }

    typealias SourceMatchDirection = SourceSearch.Direction

    struct RecentSourceMatches {
        let request: SourceNavigationRequest
        // A native edit keeps only the query. Rebuild offsets lazily on the next repeat.
        let results: SourceSearch.Results?
        let query: String
        var location: Int
    }

    struct SourceReplacement {
        let request: SourceNavigationRequest
        let source: String
        let range: NSRange
        let text: String
        let result: String
        var movedHeading: Int?
    }

    struct SourceReveal {
        let id: UUID
        let documentID: UUID
        let revision: UInt64
        let source: String
        let range: NSRange
        let changedNotice: String
        var focusesEditor = false
    }
    var readySourceReplacementID: UUID? { pendingSourceReplacement?.request.id }

    var readySourceRevealID: UUID? {
        guard markdownPreview == nil, bookPreviewRequest == nil, lineJumpRequest == nil,
              headingJumpRequest == nil, sourceSearchRequest == nil else { return nil }
        return sourceReveal?.id
    }

    func sourceRevealNeedsFocus(_ id: UUID, documentID: UUID) -> Bool {
        readySourceRevealID == id && sourceReveal?.documentID == documentID && sourceReveal?.focusesEditor == true
    }

    func requestBookReveal(_ id: UUID, chapterID: UUID, offset: Int) -> Bool {
        guard bookPreviewRequest?.id == id, sourceReveal == nil, !tabs.isComposing, !hasNativeMarkedText,
              (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              let input = confirmedBookInput, let revision = input.revisions[chapterID],
              let source = input.sources.first(where: { $0.id == chapterID })?.text,
              let tab = tabs.tabs.first(where: { $0.id == chapterID }), tab.document.revision == revision,
              SourceEquality.matches(tab.document.source, source), Self.isValidSourceOffset(offset, in: source),
              activateTab(chapterID) else { return false }
        prepareSourceEditor()
        sourceReveal = SourceReveal(id: id, documentID: chapterID, revision: revision, source: source,
                                    range: NSRange(location: offset, length: 0),
                                    changedNotice: "原稿が変わったため、見出しに移動していません。", focusesEditor: true)
        dismissBookPreview(id)
        return true
    }

    func requestMarkdownReveal(_ previewID: UUID, offset: Int) -> Bool {
        guard let preview = markdownPreview, preview.id == previewID, sourceReveal == nil,
              !tabs.isComposing, !hasNativeMarkedText,
              (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              let selected = tabs.selectedTab, selected.id == preview.documentID,
              selected.document.revision == preview.revision, Self.isValidSourceOffset(offset, in: preview.source) else { return false }
        remember(currentSelection(in: selected), in: selected, before: offset)
        prepareSourceEditor()
        sourceReveal = SourceReveal(id: previewID, documentID: preview.documentID, revision: preview.revision,
                                    source: preview.source, range: NSRange(location: offset, length: 0),
                                    changedNotice: "原稿が変わったため、原文に移動していません。", focusesEditor: true)
        return true
    }

    private static func isValidSourceOffset(_ offset: Int, in source: String) -> Bool {
        guard offset >= 0 else { return false }
        let units = source.utf16
        guard let target = units.index(units.startIndex, offsetBy: offset, limitedBy: units.endIndex) else { return false }
        return target != units.endIndex && String.Index(target, within: source) != nil
    }

    private var canOpenSourceNavigation: Bool {
        guard canStartPresentationAction, let tab = tabs.selectedTab else { return false }
        return tab.document.source.utf8.count <= SourceSearch.sourceByteLimit
    }

    var canRequestLineJump: Bool { canOpenSourceNavigation }
    var lineJumpHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func requestLineJump() {
        guard canRequestLineJump, let tab = tabs.selectedTab else { return }
        sourceReveal = nil
        present(.lineJump(SourceNavigationRequest(documentID: tab.id, revision: tab.document.revision, title: Self.title(for: tab), origin: currentSelection(in: tab))))
    }

    func cancelLineJump(_ id: UUID) {
        // Let the field editor finish handling its IME candidate before closing the sheet.
        guard !lineJumpHasMarkedText else { return }
        dismissLineJump(id)
    }

    func dismissLineJump(_ id: UUID) {
        guard lineJumpRequest?.id == id else { return }
        dismissPresentation(id)
    }

    func confirmLineJump(_ id: UUID, line: Int) -> Bool {
        guard let request = lineJumpRequest, request.id == id, matchesSourceNavigation(request),
              !lineJumpHasMarkedText,
              let tab = tabs.selectedTab,
              let offset = SourceLineLookup.utf16Offset(of: line, in: tab.document.source) else { return false }
        remember(request.origin, in: tab, before: offset)
        prepareSourceEditor()
        sourceReveal = SourceReveal(id: id, documentID: tab.id, revision: request.revision,
                                    source: tab.document.source, range: NSRange(location: offset, length: 0),
                                    changedNotice: "原稿が変わったため、指定の行に移動していません。", focusesEditor: true)
        dismissPresentation(id)
        return true
    }

    var canRequestHeadingJump: Bool { canOpenSourceNavigation }

    func requestHeadingJump() {
        guard canRequestHeadingJump, let tab = tabs.selectedTab else { return }
        sourceReveal = nil
        let source = tab.document.source
        let offset: Int?
        if let window, source.utf8.prefix(MarkdownPreview.standardInputByteLimit + 1).count <= MarkdownPreview.standardInputByteLimit {
            offset = TextKitEditor.captureSelectionStart(in: window, documentID: tab.id, source: source)
        } else {
            offset = nil
        }
        present(.headingJump(SourceNavigationRequest(documentID: tab.id, revision: tab.document.revision,
                                                     title: Self.title(for: tab), initialHeadingOffset: offset, origin: currentSelection(in: tab))))
    }

    func dismissHeadingJump(_ id: UUID) {
        guard headingJumpRequest?.id == id else { return }
        dismissPresentation(id)
        sourceHeadings = []
    }

    func loadSourceHeadings(_ id: UUID) async -> SourceHeadings? {
        guard let request = headingJumpRequest, request.id == id, matchesSourceNavigation(request),
              let source = tabs.selectedTab?.document.source else { return nil }
        guard let headings = try? await Self.projectSourceHeadings(source), !Task.isCancelled,
              headingJumpRequest?.id == id, matchesSourceNavigation(request) else { return nil }
        if case .available(let items) = headings { sourceHeadings = items }
        return headings
    }

    @concurrent private nonisolated static func projectSourceHeadings(_ source: String) async throws -> SourceHeadings {
        let outline = ManuscriptOutline(source)
        var headings: [SourceHeading]
        switch try await MarkdownPreview.render(source) {
        case .unavailable(.inputTooLarge):
            guard let outline else { return .unavailable(.inputTooLarge) }
            headings = outline.rows.enumerated().compactMap { index, row in
                guard row.sectionLevel > 0 else { return nil }
                let title = row.body.drop(while: { $0 == " " }).dropFirst(row.level).trimmingCharacters(in: .whitespaces)
                return SourceHeading(id: row.line.start, line: index + 1, level: row.sectionLevel, title: title)
            }
        case .unavailable(let limit): return .unavailable(limit)
        case .rendered(let blocks):
            headings = blocks.compactMap { block in
                guard case .heading(let level) = block.kind, let location = block.headingLocation else { return nil }
                return SourceHeading(id: location.utf16Offset, line: location.line, level: level,
                                     title: block.runs.map(\.text).joined())
            }
        }
        guard let outline else { return .available(headings) }
        let movable = Dictionary(uniqueKeysWithValues: outline.sectionSwaps.map {
            (outline.rows[$0.first].line.start, outline.rows[$0.second].line.start)
        })
        var ancestors: [Int] = []
        for i in headings.indices {
            let level = headings[i].level
            while let last = ancestors.last, headings[last].level > level { ancestors.removeLast() }
            if let sibling = ancestors.last, headings[sibling].level == level {
                ancestors.removeLast()
                if movable[headings[sibling].id] == headings[i].id {
                    headings[sibling].canMoveDown = true
                    headings[i].canMoveUp = true
                }
            }
            ancestors.append(i)
        }
        return .available(headings)
    }

    func initialSourceHeadingID(_ id: UUID) -> Int? {
        guard let request = headingJumpRequest, request.id == id, matchesSourceNavigation(request) else { return nil }
        if let offset = request.initialHeadingOffset,
           let current = sourceHeadings.last(where: { $0.id <= offset }) {
            return current.id
        }
        return sourceHeadings.first?.id
    }

    func moveHeadingSection(_ id: UUID, headingID: Int, up: Bool) -> Bool {
        guard let request = headingJumpRequest, request.id == id, matchesSourceNavigation(request),
              !sourceSearchHasMarkedText, !hasUnconfirmedReviewedEdit, pendingSourceReplacement == nil,
              let tab = tabs.selectedTab, !tab.isReadOnly,
              sourceHeadings.contains(where: { $0.id == headingID && (up ? $0.canMoveUp : $0.canMoveDown) }) else { return false }
        let source = tab.document.source
        guard let outline = ManuscriptOutline(source),
              let section = outline.section(at: headingID), outline.rows[section.lowerBound].line.start == headingID,
              let edit = outline.moveSection(up: up, selection: NSRange(location: headingID, length: 0)),
              let range = Range(edit.range, in: source) else { return false }
        let result = source.replacingCharacters(in: range, with: edit.replacement)
        guard !SourceEquality.matches(result, source), EditorSourceAdmission.rejection(for: result) == nil else { return false }
        prepareSourceEditor()
        pendingSourceReplacement = SourceReplacement(request: request, source: source, range: edit.range,
                                                     text: edit.replacement, result: result,
                                                     movedHeading: edit.range.location + edit.selectionInReplacement.location)
        dismissHeadingJump(id)
        return true
    }

    func confirmHeadingJump(_ id: UUID, headingID: Int) -> Bool {
        guard let request = headingJumpRequest, request.id == id, matchesSourceNavigation(request),
              (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              let tab = tabs.selectedTab, sourceHeadings.contains(where: { $0.id == headingID }) else { return false }
        remember(request.origin, in: tab, before: headingID)
        prepareSourceEditor()
        sourceReveal = SourceReveal(id: id, documentID: tab.id, revision: request.revision, source: tab.document.source,
                                    range: NSRange(location: headingID, length: 0),
                                    changedNotice: savedMenuLanguage.title("原稿が変わったため、見出しに移動していません。",
                                        "The draft changed. The cursor was not moved.", "げんこうがかわったため、みだしにいどうしていません。"),
                                    focusesEditor: true)
        dismissHeadingJump(id)
        return true
    }

    private func currentSelection(in tab: ScratchTabs.Tab) -> NSRange? {
        guard let window else { return nil }
        return TextKitEditor.navigationSelection(in: window, documentID: tab.id, source: tab.document.source)
    }

    private func remember(_ range: NSRange?, in tab: ScratchTabs.Tab, before offset: Int) {
        guard let range, range.location != offset || range.length > 0 else { return }
        var history = navigationHistory[tab.id]?.ranges ?? []
        guard history.last != range else { return }
        history.append(range)
        navigationHistory[tab.id] = (tab.document.revision, Array(history.suffix(32)))
    }

    /// Called synchronously immediately before the matching native commit.
    /// Any other revision change is still invalidated by the tabs observer.
    func prepareNavigationHistory(for id: UUID, changes: [EditorTextChange], source: String) {
        guard let tab = tabs.selectedTab, tab.id == id, !tab.isReadOnly else { return }
        if let recent = recentSourceMatches, recent.request.documentID == id,
           recent.request.revision == tab.document.revision {
            cancelRepeatedSourceLookup()
            let request = SourceNavigationRequest(documentID: id, revision: tab.document.revision + 1,
                                                  title: recent.request.title, language: recent.request.language)
            recentSourceMatches = RecentSourceMatches(request: request, results: nil, query: recent.query, location: 0)
        }
        guard let history = navigationHistory[id], !history.ranges.isEmpty,
              tab.document.revision == history.revision, !changes.isEmpty else { return }
        var length = tab.document.source.utf16.count
        var ranges = history.ranges
        for edit in changes {
            guard edit.removed.location >= 0, edit.removed.location <= length,
                  edit.removed.length >= 0, edit.removed.length <= length - edit.removed.location,
                  edit.insertedLength >= 0 else { return }
            length += edit.insertedLength - edit.removed.length
            ranges = ranges.compactMap(edit.relocating)
        }
        guard length == source.utf16.count else { return }
        // A splice can join neighboring graphemes. Check boundaries at the jump,
        // avoiding up to 32 document traversals for each keystroke.
        navigationHistory[id] = ranges.isEmpty ? nil : (history.revision + 1, ranges)
    }

    var canReturnToPosition: Bool {
        guard canOpenSourceNavigation, sourceReveal == nil, let tab = tabs.selectedTab,
              let history = navigationHistory[tab.id] else { return false }
        return history.revision == tab.document.revision && !history.ranges.isEmpty
    }

    func returnToPosition() {
        guard canReturnToPosition, let tab = tabs.selectedTab else { return }
        let current = currentSelection(in: tab)
        while let range = navigationHistory[tab.id]?.ranges.popLast() {
            guard range != current, TextKitEditor.characterRange(range, in: tab.document.source) != nil else { continue }
            revealEditor(range, in: tab)
            break
        }
    }

    func editPreviewBlock(_ block: MarkdownPreview.Block, revision: MarkdownPreviewRevision) {
        guard canOpenSourceNavigation, canOfferMarkdownPaneAction(for: revision), let tab = tabs.selectedTab,
              let offset = block.paneSourceOffset, Self.isValidSourceOffset(offset, in: tab.document.source) else { return }
        remember(currentSelection(in: tab), in: tab, before: offset)
        revealEditor(NSRange(location: offset, length: 0), in: tab)
    }

    func revealEditor(_ range: NSRange, in tab: ScratchTabs.Tab) {
        previewFindID = nil
        previewWasLastActive = false
        revealSourceSearchRange(range, id: UUID(), in: tab, language: savedMenuLanguage, focusesEditor: true)
    }

    private var targetsPreview: Bool {
        (isPreviewOnly || (previewWasLastActive && markdownPreviewRevision != nil)) && paneComparisonReport == nil
    }

    var canRequestSourceSearch: Bool { canOpenSourceNavigation && (targetsPreview ? canSearchPreview : !isPreviewOnly) }
    var sourceSearchHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
            || (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func requestSourceSearch() {
        guard canRequestSourceSearch, let tab = tabs.selectedTab else { return }
        if manuscriptReview != nil { dismissManuscriptNotice() }
        if targetsPreview {
            sourceReveal = nil
            let surface = window?.firstResponder as? PreviewSelectionView
            previewFindSeed = surface?.searchSeed(in: self)
            if previewFindID == nil || previewFindSeed != nil { previewFindID = UUID() }
            else { previewFindFocusID = UUID() }
            return
        }
        let selections = window.flatMap {
            TextKitEditor.navigationSelections(in: $0, documentID: tab.id, source: tab.document.source)
        } ?? []
        let origin = selections.count == 1 ? selections.first : nil
        var query = lastSourceQueryByTab[tab.id] ?? ""
        if let origin, origin.length > 0, origin.length <= SourceSearch.inputByteLimit,
           let range = Range(origin, in: tab.document.source) {
            let selected = String(tab.document.source[range])
            if SourceSearch.canSearch(selected) { query = selected }
        }
        // Cancel any pending reveal or lookup, but keep the last selected match
        // when the user opens and dismisses Find without changing the search.
        sourceReveal = nil
        let language = savedMenuLanguage
        var request = SourceNavigationRequest(documentID: tab.id, revision: tab.document.revision,
                                              title: tabDisplayTitle(for: tab, in: language),
                                              initialQuery: query, language: language, origin: origin)
        request.originalSelections = selections
        present(.sourceSearch(request))
    }

    /// Scrolls and highlights a match in the active editor without dismissing the docked search bar.
    func previewSourceSearchMatch(_ id: UUID, range: NSRange) {
        guard let request = sourceSearchRequest, request.id == id,
              !sourceSearchHasMarkedText, matchesSourceNavigation(request),
              let window else { return }
        guard let tab = tabs.selectedTab, let report = sourceSearchReport,
              report.results.highlights.range(at: range.location) == range else { return }
        let highlights = report.results.highlights
        sourceSearchAutoSelection = range
        recentSourceMatches = RecentSourceMatches(request: request, results: report.results, query: report.query,
                                                  location: range.location)
        if request.origin != range { remember(request.origin, in: tab, before: range.location) }
        sourceMarkers = SearchMarkers(offsets: highlights.offsets, length: tab.document.source.utf16.count,
                                      active: range.location)
        TextKitEditor.previewSourceSelection(in: window, documentID: request.documentID, range: range, highlights: highlights)
    }

    func matchesSourceNavigation(_ request: SourceNavigationRequest) -> Bool {
        !tabs.isComposing && !hasNativeMarkedText && tabs.selectedID == request.documentID &&
            tabs.selectedTab?.document.revision == request.revision
    }

    /// Keep Escape with the sheet's field editor while composition is active.
    func cancelSourceSearch(_ id: UUID) {
        guard !sourceSearchHasMarkedText, let request = sourceSearchRequest, request.id == id else { return }
        dismissSourceSearch(id)
        if let window, matchesSourceNavigation(request) {
            TextKitEditor.focusAfterFind(in: window, documentID: request.documentID)
        }
    }

    func dismissSourceSearch(_ id: UUID) {
        guard sourceSearchRequest?.id == id else { return }
        // Keep a successful match for Find Next. While typing, reset only
        // the marks so the editor doesn't jump to the origin on every key.
        let previous = sourceSearchAutoSelection
        sourceSearchAutoSelection = nil
        if sourceSearchReport?.results.highlights.isEmpty != false,
           let previous, let request = sourceSearchRequest, previous != request.origin,
           let window, matchesSourceNavigation(request), let tab = tabs.selectedTab, currentSelection(in: tab) == previous {
            TextKitEditor.restoreFindSelections(in: window, documentID: request.documentID, ranges: request.originalSelections)
        }
        resetSourceSearch(id)
        dismissPresentation(id)
    }

    func resetSourceSearch(_ id: UUID) {
        guard sourceSearchRequest?.id == id else { return }
        if let window, let request = sourceSearchRequest {
            TextKitEditor.clearFindMarks(in: window, documentID: request.documentID)
        }
        sourceSearchRunID = nil
        sourceMarkers = nil
        sourceSearchReport = nil
    }

    func searchSource(
        _ id: UUID, query: String,
        scan: (@MainActor (String, String) async -> SourceSearch.Results?)? = nil
    ) async -> SourceSearchReport? {
        guard !Task.isCancelled, !sourceSearchHasMarkedText, let request = sourceSearchRequest, request.id == id,
              matchesSourceNavigation(request), let source = tabs.selectedTab?.document.source else { return nil }
        let runID = UUID()
        sourceSearchRunID = runID
        sourceMarkers = nil
        sourceSearchReport = nil
        guard SourceSearch.canSearch(query) else { return nil }
        let results: SourceSearch.Results?
        if let scan {
            results = await scan(source, query)
        } else {
            results = await Self.scanSource(source, for: query, preferredMatch: request.origin)
        }
        guard !Task.isCancelled, !sourceSearchHasMarkedText, sourceSearchRunID == runID,
              sourceSearchRequest?.id == id, matchesSourceNavigation(request), let results else { return nil }
        let report = SourceSearchReport(id: runID, results: results, query: query)
        if let recent = recentSourceMatches, recent.request.documentID == request.documentID,
           !recent.query.utf8.elementsEqual(query.utf8) {
            // Search is byte-exact, even for canonically equivalent Unicode spellings.
            recentSourceMatches = nil
        }
        lastSourceQueryByTab[request.documentID] = query
        sourceSearchReport = report
        return report
    }

    @concurrent private nonisolated static func scanSource(_ source: String, for query: String, preferredMatch: NSRange?) async -> SourceSearch.Results? {
        SourceSearch.search(query, in: source, collectingForReplacement: true, collectingHighlights: true,
                            preferredMatch: preferredMatch)
    }

    func selectSourceSearchMatch(_ id: UUID, reportID: UUID, matchID: Int) -> Bool {
        guard !sourceSearchHasMarkedText, let request = sourceSearchRequest, request.id == id,
              matchesSourceNavigation(request), let tab = tabs.selectedTab, let report = sourceSearchReport, report.id == reportID,
              let range = report.results.highlights.range(at: matchID) else { return false }
        if request.origin != range { remember(request.origin, in: tab, before: matchID) }
        recentSourceMatches = RecentSourceMatches(request: request, results: report.results, query: report.query, location: matchID)
        revealSourceSearchRange(range, id: id, in: tab, language: request.language, focusesEditor: true)
        dismissSourceSearch(id)
        return true
    }

    private var currentRepeatedSearch: RecentSourceMatches? {
        guard !isPreviewOnly, previewFindID == nil, repeatedSourceLookup == nil, sourceReveal == nil, canStartPresentationAction,
              let recent = recentSourceMatches, matchesSourceNavigation(recent.request),
              recent.results?.matches.isEmpty != true else { return nil }
        return recent
    }

    func canRepeatSourceSearch(_: SourceMatchDirection) -> Bool { canStepReview || currentRepeatedSearch != nil }

    @discardableResult
    func repeatSourceSearch(
        _ direction: SourceMatchDirection,
        scan: @escaping @MainActor (String, String, Int, SourceMatchDirection) async -> SourceSearch.Match? = WorkspaceSession.scanAdjacentSource
    ) -> Task<Void, Never>? {
        if canStepReview {
            stepReview(backward: direction == .previous)
            return nil
        }
        guard let recent = currentRepeatedSearch, let tab = tabs.selectedTab else { return nil }
        guard let results = recent.results else {
            return repeatAfterEdit(recent, in: tab, direction: direction)
        }
        let hits = results.highlights
        if results.hasCompleteHighlights, !hits.isEmpty {
            let index = hits.lowerBound(recent.location)
            guard hits.indices.contains(index), hits[index].location == recent.location else { return nil }
            let next = (index + direction.rawValue + hits.count) % hits.count
            revealRepeatedSourceMatch(hits[next], in: tab)
            return nil
        }
        // Only a bounded report can need an adjacent-match scan.
        let completeMatches = results.allMatches
        let matches = completeMatches ?? results.matches
        if let index = matches.firstIndex(where: { $0.id == recent.location }) {
            let offset = index + direction.rawValue
            if matches.indices.contains(offset) {
                revealRepeatedSourceMatch(matches[offset].range, in: tab)
                return nil
            }
            if completeMatches != nil || !results.hasMore {
                revealRepeatedSourceMatch(matches[offset < 0 ? matches.count - 1 : 0].range, in: tab)
                return nil
            }
        }

        // Leave the list and replacement limits alone. A navigation command needs
        // just one match, and the bounded source scan must not block the editor.
        let source = tab.document.source
        let lookupID = UUID()
        let task = Task { [weak self] in
            let match = await scan(source, recent.query, recent.location, direction)
            guard let self, self.repeatedSourceLookup?.id == lookupID else { return }
            self.repeatedSourceLookup = nil
            guard !Task.isCancelled, let match, let current = self.currentRepeatedSearch,
                  current.request.id == recent.request.id, current.location == recent.location,
                  let selected = self.tabs.selectedTab else { return }
            self.revealRepeatedSourceMatch(match.range, in: selected)
        }
        repeatedSourceLookup = (lookupID, task)
        return task
    }

    private func repeatAfterEdit(_ recent: RecentSourceMatches, in tab: ScratchTabs.Tab,
                                 direction: SourceMatchDirection) -> Task<Void, Never>? {
        guard let origin = currentSelection(in: tab) else { return nil }
        let lookupID = UUID()
        let source = tab.document.source
        let task = Task { [weak self] in
            let results = await Self.scanSource(source, for: recent.query, preferredMatch: nil)
            guard let self, self.repeatedSourceLookup?.id == lookupID else { return }
            self.repeatedSourceLookup = nil
            guard !Task.isCancelled, let results, self.currentRepeatedSearch?.request.id == recent.request.id,
                  let selected = self.tabs.selectedTab, self.currentSelection(in: selected) == origin else { return }
            let hits = results.highlights
            guard !hits.isEmpty else { return }
            let next = direction == .next ? hits.lowerBound(origin.upperBound) : hits.lowerBound(origin.location) - 1
            let range = hits[(next + hits.count) % hits.count]
            self.recentSourceMatches = RecentSourceMatches(request: recent.request, results: results,
                                                           query: recent.query, location: range.location)
            self.revealRepeatedSourceMatch(range, in: selected)
        }
        repeatedSourceLookup = (lookupID, task)
        return task
    }

    @concurrent private nonisolated static func scanAdjacentSource(
        _ source: String, _ query: String, _ location: Int, _ direction: SourceMatchDirection
    ) async -> SourceSearch.Match? {
        SourceSearch.adjacentMatch(query, in: source, from: location, direction: direction)
    }

    func cancelRepeatedSourceLookup() {
        repeatedSourceLookup?.task.cancel()
        repeatedSourceLookup = nil
    }

    private func revealRepeatedSourceMatch(_ range: NSRange, in tab: ScratchTabs.Tab) {
        recentSourceMatches?.location = range.location
        revealSourceSearchRange(range, id: UUID(), in: tab, language: savedMenuLanguage, focusesEditor: false)
    }

    private func revealSourceSearchRange(_ range: NSRange, id: UUID, in tab: ScratchTabs.Tab,
                                         language: WorkspaceMenuLanguage, focusesEditor: Bool) {
        prepareSourceEditor()
        sourceReveal = SourceReveal(id: id, documentID: tab.id, revision: tab.document.revision,
                                    source: tab.document.source, range: range,
                                    changedNotice: language.title("原稿が変わったため、検索結果に移動していません。",
                                        "The manuscript changed. The cursor was not moved to the match.",
                                        "げんこうがかわったため、けんさくけっかにいどうしていません。"),
                                    focusesEditor: focusesEditor)
    }

    // Keep the field editor attached while it owns a marked range. Composition
    // temporarily prevents submission without changing the available controls.
    var showsSourceReplacementControls: Bool {
        guard let request = sourceSearchRequest, let tab = tabs.selectedTab else { return false }
        return !tab.isReadOnly && !hasUnconfirmedReviewedEdit && tab.id == request.documentID &&
            tab.document.revision == request.revision
    }

    var canReplaceSourceSearchMatch: Bool {
        showsSourceReplacementControls && !tabs.isComposing && !sourceSearchHasMarkedText
    }

    func requestSourceReplacement(_ id: UUID, reportID: UUID, matchID: Int, text: String,
                                  onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in }) -> Bool {
        requestSourceReplacement(id, reportID: reportID, scope: .match(matchID), text: text, onLimitExceeded: onLimitExceeded)
    }

    func requestAllSourceReplacements(_ id: UUID, reportID: UUID, text: String,
                                      onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in }) -> Bool {
        requestSourceReplacement(id, reportID: reportID, scope: .all, text: text, onLimitExceeded: onLimitExceeded)
    }

    private enum SourceReplacementScope {
        case match(Int), all
    }

    private func requestSourceReplacement(_ id: UUID, reportID: UUID, scope: SourceReplacementScope, text: String,
                                          onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void) -> Bool {
        guard canReplaceSourceSearchMatch, let request = sourceSearchRequest, request.id == id,
              pendingSourceReplacement == nil,
              let report = sourceSearchReport, report.id == reportID,
              let source = tabs.selectedTab?.document.source, SourceSearch.canUseReplacement(text) else { return false }
        let matches: [NSRange]
        switch scope {
        case .match(let matchID):
            guard let match = report.results.highlights.range(at: matchID) else { return false }
            matches = [match]
        case .all:
            guard let complete = report.results.allMatches else { return false }
            matches = complete.map(\.range)
        }
        guard let edit = Self.makeSourceReplacement(request: request, source: source, matches: matches, text: text) else {
            return false
        }
        // A decoded Japanese manuscript can exceed the on-disk save limit.
        // Match TextKit's editing and recovery limits before closing Find.
        if let rejection = EditorSourceAdmission.rejection(for: edit.result, editing: source.utf8.count) {
            onLimitExceeded(rejection)
            return false
        }
        if case .sourceReplacementRejected = currentFileNotice { currentFileNotice = nil }
        pendingSourceReplacement = edit
        dismissSourceSearch(id)
        return true
    }

    private static func makeSourceReplacement(
        request: SourceNavigationRequest, source: String, matches: [NSRange], text: String
    ) -> SourceReplacement? {
        guard let first = matches.first else { return nil }
        let units = source.utf16
        var cursor = source.startIndex
        var offset = 0
        var start: String.Index?
        var replacement = ""
        var changed = false
        for range in matches {
            guard range.location >= offset, range.length > 0,
                  let lowerUnit = units.index(cursor, offsetBy: range.location - offset, limitedBy: units.endIndex),
                  let upperUnit = units.index(lowerUnit, offsetBy: range.length, limitedBy: units.endIndex),
                  let lower = String.Index(lowerUnit, within: source),
                  let upper = String.Index(upperUnit, within: source) else { return nil }
            if start == nil {
                start = lower
            } else {
                replacement.append(contentsOf: source[cursor..<lower])
            }
            if !source[lower..<upper].utf8.elementsEqual(text.utf8) { changed = true }
            replacement.append(contentsOf: text)
            cursor = upper
            offset = range.location + range.length
        }
        guard changed, let start else { return nil }
        // Keep the gaps byte-for-byte and submit one native replacement so Undo and
        // recovery observe one committed edit, not a series of partial mutations.
        var result = String(source[..<start])
        result.append(contentsOf: replacement)
        result.append(contentsOf: source[cursor...])
        let span = NSRange(location: first.location, length: offset - first.location)
        return SourceReplacement(request: request, source: source, range: span, text: replacement, result: result)
    }

    /// Called from the active native editor after the sheet has detached and the window is key again.
    func performSourceReplacement(_ id: UUID, documentID: UUID, in editor: NSTextView) {
        guard let pending = pendingSourceReplacement, pending.request.id == id, pending.request.documentID == documentID,
              let window, editor.window === window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        func targetIsCurrent() -> Bool {
            self.window === window && editor.window === window && window.isVisible && window.isKeyWindow
                && window.attachedSheet == nil && sourceSearchRequest == nil && canEditSource
                && !hasUnconfirmedReviewedEdit && matchesSourceNavigation(pending.request)
                && tabs.selectedTab?.isReadOnly == false && !editor.hasMarkedText()
        }
        // Focus can synchronously notify observers. Keep the request live until it returns so
        // changes of tab, revision or window during that notification retire it as well.
        let ready = targetIsCurrent() && SourceEquality.matches(editor.string, pending.source)
            && (window.firstResponder === editor || window.makeFirstResponder(editor))
            && window.firstResponder === editor
        guard pendingSourceReplacement?.request.id == id else { return }
        pendingSourceReplacement = nil
        guard ready, targetIsCurrent(), !isBusy,
              TextKitEditor.applyReviewedEdit(in: window, documentID: documentID, expectedSource: pending.source,
                                             selection: pending.range, replacement: pending.text,
                                             resultingSource: pending.result,
                                             stillCurrent: { targetIsCurrent() && !self.isBusy }) else {
            currentFileNotice = .sourceReplacementRejected(pending.request.language)
            return
        }
        if let offset = pending.movedHeading, let tab = tabs.selectedTab, tab.id == documentID,
           SourceEquality.matches(editor.string, pending.result), SourceEquality.matches(tab.document.source, pending.result) {
            let caret = NSRange(location: offset, length: 0)
            editor.setSelectedRange(caret)
            editor.scrollRangeToVisible(caret)
            present(.headingJump(SourceNavigationRequest(documentID: tab.id, revision: tab.document.revision,
                                                         title: Self.title(for: tab), initialHeadingOffset: offset)))
        }
    }

    func cancelSourceNavigation() {
        recentSourceMatches = nil
        pendingSourceReplacement = nil
        if let id = lineJumpRequest?.id { dismissPresentation(id) }
        if let id = headingJumpRequest?.id { dismissHeadingJump(id) }
        if let id = sourceSearchRequest?.id { dismissSourceSearch(id) }
        sourceReveal = nil
    }

    /// Called by the active AppKit editor only after the sheet and native input gates allow navigation.
    func takeSourceReveal(_ id: UUID, documentID: UUID, editorSource: String) -> NSRange? {
        guard readySourceRevealID == id, let reveal = sourceReveal,
               documentID == reveal.documentID, let selected = tabs.selectedTab,
               selected.id == documentID else { return nil }
        sourceReveal = nil
        guard !isBusy, !tabs.isComposing else { return nil }
        guard selected.document.revision == reveal.revision,
               SourceEquality.matches(editorSource, reveal.source) else {
            recentSourceMatches = nil
            fileNotice = reveal.changedNotice
            return nil
        }
        return reveal.range
    }

    var hasSourceReplacementReservation: Bool { pendingSourceReplacement != nil }

    func invalidateWindowSourceNavigation() {
        pendingSourceReplacement = nil
        recentSourceMatches = nil
        lastSourceQueryByTab.removeAll()
        if let id = sourceSearchRequest?.id { dismissSourceSearch(id) }
        if let id = headingJumpRequest?.id { dismissHeadingJump(id) }
    }
}
