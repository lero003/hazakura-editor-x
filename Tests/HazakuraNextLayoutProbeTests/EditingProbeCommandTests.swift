import Foundation
import Testing
@testable import HazakuraNextLayoutProbe

struct EditingProbeCommandTests {
    @Test @MainActor
    func resizeProbeSeparatesTheFirstChangeFromRepeatedWidths() throws {
        #expect(EditingProbeCommand.resizeProfile(for: ["--measure-resize", "2m-single-line"]) == nil)
        #expect(EditingProbeCommand.resizeProfile(for: ["--measure-resize", "256k-japanese", "2"]) == nil)
        let profile = try #require(EditingProbeCommand.resizeProfile(for: ["--measure-resize", "256k-japanese"]))
        let report = try #require(EditingProbeCommand.measure(profile, repeatedResize: true))
        let steps = try #require(report.sample.resizeSteps)
        try #require(steps.count == 31)
        #expect(steps.first?.total == report.sample.resizeAndLayoutMicroseconds)
        for (i, step) in steps.enumerated() {
            #expect(step.width == (i.isMultiple(of: 2) ? 550 : 900))
            #expect(step.setContentSizeMicroseconds >= 0 && step.layoutSubtreeMicroseconds >= 0 && step.viewportMicroseconds >= 0)
        }
        let single = try #require(EditingProbeCommand.measure(profile))
        #expect(single.sample.resizeSteps == nil)
    }

    @Test(arguments: EditingProbeCommand.Position.allCases)
    func typingAcceptsOnlyKnownPositionsAndAdmittedFixtures(_ position: EditingProbeCommand.Position) throws {
        let args = ["--measure-typing", "10m-japanese-paragraphs", position.rawValue]
        let request = try #require(EditingProbeCommand.Typing.request(args))
        #expect(request.0 == .tenMiBJapaneseParagraphs && request.1 == position)
        #expect(EditingProbeCommand.Typing.request(args + ["extra"]) == nil)
        #expect(EditingProbeCommand.Typing.request(["--measure-typing", "2m-single-line", position.rawValue]) == nil)
        #expect(EditingProbeCommand.Typing.request(["--measure-typing", "256k-japanese", "unknown"]) == nil)
    }

    @Test(arguments: EditingProbeCommand.Profile.allCases)
    func fixedFixturesHaveEqualByteCountsPerSizeAndDifferentLineShapes(_ profile: EditingProbeCommand.Profile) {
        let source = profile.makeSource()
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        let expectedByteCount = switch profile.rawValue.split(separator: "-").first {
        case "256k": 262_144
        case "1023k": 1_047_552
        case "2m": 2_097_152
        case "5m": 5_242_880
        case "10m": 10_485_760
        default: 0
        }
        #expect(source.utf8.count == expectedByteCount)
        #expect(lines.last?.isEmpty == false)
        switch profile {
        case .smallShort, .limitShort:
            #expect(lines.count > 1_000)
            #expect(lines.first?.utf8.count == 63)
            #expect(lines.map { $0.utf8.count }.max() == 64)
        case .smallJapanese, .limitJapanese:
            #expect(lines.count > 1_000)
            #expect(lines.first?.hasPrefix("春の川辺") == true)
            #expect(lines.map { $0.utf8.count }.max() == 72)
        case .nearLimitJapanese:
            #expect(lines.count == 1)
            #expect(source.hasPrefix("春の川辺"))
            #expect(source.utf8.count + "今日も川辺を歩いた。".utf8.count < 1_048_576)
        case .singleJapanese:
            #expect(lines.count == 1)
            let original = EditingProbeCommand.Profile.smallJapanese.makeSource()
            #expect(source.utf8.elementsEqual(original.utf8.map { $0 == 10 ? 32 : $0 }))
        case .smallSingleLine, .limitSingleLine:
            #expect(lines.count == 1)
            #expect(source.utf16.count == source.utf8.count)
        case .twoMiBJapaneseParagraphs, .fiveMiBJapaneseParagraphs, .tenMiBJapaneseParagraphs:
            #expect((2...100_000).contains(lines.count))
            let allLinesHaveComparableParagraphs = lines.allSatisfy {
                (206...207).contains($0.utf8.count) && $0.hasPrefix("朝の川辺") && $0.hasSuffix("。")
            }
            #expect(allLinesHaveComparableParagraphs)
        }
    }

    @Test(arguments: [[], ["--measure"], ["--measure-editing"], ["--measure-editing", "/not/an/input"],
                      ["--measure-editing", "2m-short", "extra"], ["--measure-editing", "8m-single-line"],
                      ["--measure-editing", "5m-single-line"], ["--measure-editing", "10m-single-line"]])
    func rejectsNonFixedInputs(_ arguments: [String]) {
        #expect(EditingProbeCommand.profile(for: arguments) == nil)
    }

    @Test(arguments: EditingProbeCommand.Profile.allCases)
    func acceptsOnlyTheExplicitProfile(_ profile: EditingProbeCommand.Profile) {
        #expect(EditingProbeCommand.profile(for: ["--measure-editing", profile.rawValue]) == profile)
    }
}
