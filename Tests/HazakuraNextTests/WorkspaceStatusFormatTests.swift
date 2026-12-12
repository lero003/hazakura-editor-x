import Darwin
import Foundation
import Testing
@testable import HazakuraNext
@testable import HazakuraNextCore

@MainActor
struct WorkspaceStatusFormatTests {
    @Test func summaryCountsGraphemesAndOnlyPhysicalLineBreaks() throws {
        let source = "か\u{3099}\r\n👩‍💻\n\r行\u{2028}末"
        let summary = try WorkspaceStatusBar.countSource(source)
        #expect(summary.characters == 8)
        #expect(summary.lines == 4)
        #expect(summary.bytes == source.utf8.count)
        #expect(summary.lineEndings == .mixed)
    }

    @Test func quitListsOnlyDirtyTabsWithKnownConflictsFirst() throws {
        let session = WorkspaceSession(source: "")
        let first = try #require(session.tabs.selectedID)
        session.applyCommittedSource("一", to: first)
        #expect(session.exitDraftList(in: .japanese) == nil)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.applyCommittedSource("二", to: second)
        session.newTab()
        session.recordOriginalSaveConflict(.init(id: UUID(), language: .japanese), for: second)
        let lines = try #require(session.exitDraftList(in: .japanese)).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.first?.contains("競合あり") == true)
        #expect(lines.last?.contains("競合あり") == false)
    }

    @Test func suggestOnlyBoundedStandaloneHeadingNames() {
        let suggest = WorkspaceFilePanels.suggestedDraftFilename
        #expect(suggest("\n  ## 雨あがりの手紙 ###\r\n本文") == "雨あがりの手紙.md")
        #expect(suggest("# Test.md") == "Test.md")
        #expect(suggest("# " + String(repeating: "風", count: 100))?.utf8.count == 153)
        #expect(suggest("# 👩‍💻と原稿") == "👩‍💻と原稿.md")
        for source in ["# .\u{301}hidden", "# ~\u{301}user", "# \u{200D}", "# ../窓", "# .hidden", "# /tmp", "# A:B", "# A\\B", "    # code", "#\t###",
                       "#not", "本文\n# 見出し", "# A\u{202E}txt", "# " + String(repeating: "あ", count: 4_096)] {
            #expect(suggest(source) == nil)
        }
    }

    @Test(arguments: [SelectedTextFile.LineEndings?.some(.mixed), nil])
    func editedOriginalUsesCurrentDetectionEvenWhenPending(_ detected: SelectedTextFile.LineEndings?) throws {
        let file = crlfSnapshot()
        var tabs = ScratchTabs(source: "")
        let opened = tabs.openEditable(file)
        let id = try #require(opened)
        let editedSource = file.source + "追記\n"
        tabs.applyCommittedSource(editedSource, to: id)

        let tab = try #require(tabs.selectedTab)
        try #require(tab.isDirty)
        try #require(tab.document.source == editedSource)
        try #require(tab.originalSaveBaseline?.format.lineEndings == .crlf)

        let displayed = WorkspaceStatusBar.statusLineEndings(for: tab, detectedEndings: detected)
        #expect(displayed == detected)
    }

    @Test(arguments: [false, true])
    func cleanAndReadOnlyTabsUseStoredEndingsWithoutDetection(readOnly: Bool) throws {
        let file = crlfSnapshot()
        var tabs = ScratchTabs(source: "")
        let opened = readOnly ? tabs.openReadOnly(file) : tabs.openEditable(file)
        try #require(opened != nil)
        let tab = try #require(tabs.selectedTab)
        try #require(tab.isReadOnly == readOnly)
        try #require(tab.isDirty == false)

        func unexpectedDetection() -> SelectedTextFile.LineEndings? {
            Issue.record("A clean or read-only tab should reuse stored line endings.")
            return .lf
        }

        let displayed = WorkspaceStatusBar.statusLineEndings(for: tab, detectedEndings: unexpectedDetection())
        #expect(displayed == .crlf)
    }

    private func crlfSnapshot() -> SelectedTextFile {
        let source = "原本\r\n次の行\r\n"
        let bytes = Data(source.utf8)
        var info = stat()
        info.st_size = off_t(bytes.count)
        return SelectedTextFile(name: "原本.md", source: source, format: .init(encoding: .utf8, lineEndings: .crlf),
                                originalBytes: bytes, version: .init(info), selectedParentVersion: nil)
    }
}
