import Foundation
import HazakuraNextCore
import Testing

struct ManuscriptCheckTests {
    @Test func checksWorkspaceRelativeLinksWithoutOpeningDestinations() throws {
        let source = "[章](../a.md) ![図](fig.png) [外](https://example.org)\n```\n[x](bad.md)\n```"
        let outline = try #require(ManuscriptOutline(source))
        let ranges = ManuscriptChecks.unlistedLinks(in: outline, relativeParent: ["chapters"], files: [Data("a.md".utf8)])
        #expect(ranges == [(source as NSString).range(of: "fig.png")])
    }

    @Test func flagsCoexistingSpellingsAndThirdRepeatedEndingOnlyInProse() throws {
        let source = "インターフェイスです。別です。これもです。\nインターフェース\n```\n取り扱い 取扱い\n```"
        let outline = try #require(ManuscriptOutline(source))
        #expect(ManuscriptChecks.japanese(in: outline).map { (source as NSString).substring(with: $0) } == ["インターフェイス", "です。", "インターフェース"])
    }
}
