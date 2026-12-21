import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct OriginalFileWriterTests {
    @Test(arguments: [false, true])
    func privateStageLeavesNoSiblingDuringSaveOrConflict(externalEdit: Bool) async throws {
        try await withOriginal { url, baseline in
            let root = url.deletingLastPathComponent().appending(path: "Recovery", directoryHint: .isDirectory)
            let lease = try DraftRecoveryStore.claimApplicationSession(in: root)
            defer { withExtendedLifetime(lease) {} }
            let source = "春の雨🌸\r\n"
            let result = try OriginalFileWriter.save(source: source, baseline: baseline, at: url, stagingRoot: root,
                beforeFinalCheck: {
                    #expect(try Self.names(nextTo: url).sorted() == ["Recovery", "original.md"])
                    let stage = try Self.stagedOriginal(nextTo: root.appending(path: "manifest"))
                    #expect(try Data(contentsOf: stage) == Data(("\u{FEFF}" + source).utf8))
                    if externalEdit { try Data("外部の版".utf8).write(to: url) }
                }, afterReplacement: {})
            if externalEdit {
                guard case .conflict = result else { Issue.record("Expected conflict"); return }
                #expect(try Data(contentsOf: url) == Data("外部の版".utf8))
            } else {
                guard case .saved(let saved) = result else { Issue.record("Expected save"); return }
                #expect(saved.originalBytes == Data(("\u{FEFF}" + source).utf8))
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["application.lock"])
        }
    }

    @Test(arguments: [false, true])
    func linkedOrExecutableOriginalUsesASiblingStage(executable: Bool) async throws {
        try await withOriginal { url, _ in
            let root = url.deletingLastPathComponent().appending(path: "Recovery", directoryHint: .isDirectory)
            let lease = try DraftRecoveryStore.claimApplicationSession(in: root)
            defer { withExtendedLifetime(lease) {} }
            let alias = url.deletingLastPathComponent().appending(path: "alias.md")
            if executable {
                try #require(chmod(url.path, 0o700) == 0)
            } else {
                try FileManager.default.linkItem(at: url, to: alias)
            }
            let baseline = try await SelectedTextFile.readForEditing(from: url)
            let result = try OriginalFileWriter.save(source: "更新", baseline: baseline, at: url, stagingRoot: root,
                beforeFinalCheck: {
                    let stage = try Self.stagedOriginal(nextTo: url)
                    #expect(try Data(contentsOf: stage) == Data("\u{FEFF}更新".utf8))
                    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["application.lock"])
                }, afterReplacement: {})
            guard case .saved = result else { Issue.record("Expected a verified save"); return }
            #expect(try Self.names(nextTo: url).contains { $0.hasPrefix(".hazakura-save-") } == false)
            if executable {
                var file = stat()
                try #require(lstat(url.path, &file) == 0)
                #expect(file.st_mode & 0o777 == 0o700)
            } else {
                #expect(try Data(contentsOf: alias) == baseline.originalBytes)
            }
        }
    }

    @Test func launchOnlyRemovesEmptyStageDirectoriesAndKeepsUnverifiedOriginal() async throws {
        try await withOriginal { url, baseline in
            let manager = FileManager.default
            let root = url.deletingLastPathComponent().appending(path: "Recovery", directoryHint: .isDirectory)
            try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let result = try OriginalFileWriter.save(source: "更新", baseline: baseline, at: url, stagingRoot: root,
                beforeFinalCheck: {}, afterReplacement: { throw CancellationError() })
            guard case let .unverifiedAfterReplacement(retained, .cancelled) = result else {
                Issue.record("Expected retained original")
                return
            }
            #expect(retained.deletingLastPathComponent().path == root.path)
            let empty = root.appending(path: ".hazakura-save-" + UUID().uuidString)
            let other = root.appending(path: ".hazakura-save-other")
            let link = root.appending(path: ".hazakura-save-" + UUID().uuidString)
            try manager.createDirectory(at: empty, withIntermediateDirectories: false)
            try manager.createDirectory(at: other, withIntermediateDirectories: false)
            try manager.createSymbolicLink(at: link, withDestinationURL: other)
            let lease = try DraftRecoveryStore.claimApplicationSession(in: root)
            defer { withExtendedLifetime(lease) {} }
            #expect(lease.retainedStages.count == 1)
            let stage = try #require(lease.retainedStages.first)
            #expect(stage.originalName == url.lastPathComponent)
            #expect(stage.contents.path == retained.appending(path: "contents").path)
            #expect(!manager.fileExists(atPath: empty.path))
            #expect(manager.fileExists(atPath: other.path))
            #expect(manager.fileExists(atPath: link.path))
            #expect(try Data(contentsOf: retained.appending(path: "contents")) == baseline.originalBytes)
        }
    }

    @Test func launchFindsLegacyContentsButDoesNotFollowLinksOrRestoreAnything() async throws {
        try await withOriginal { url, baseline in
            let manager = FileManager.default
            let root = url.deletingLastPathComponent().appending(path: "Recovery", directoryHint: .isDirectory)
            try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            func makeStage() throws -> URL {
                let directory = root.appending(path: ".hazakura-save-" + UUID().uuidString, directoryHint: .isDirectory)
                try manager.createDirectory(at: directory, withIntermediateDirectories: false)
                return directory.appending(path: "contents")
            }
            let legacy = try makeStage()
            let linked = try makeStage()
            let bytes = Data("以前の原稿".utf8)
            try bytes.write(to: legacy)
            try manager.createSymbolicLink(at: linked, withDestinationURL: url)
            let lease = try DraftRecoveryStore.claimApplicationSession(in: root)
            #expect(lease.retainedStages.map(\.contents) == [legacy])
            #expect(lease.retainedStages.first?.originalName == nil)
            #expect(try Data(contentsOf: legacy) == bytes)
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(manager.fileExists(atPath: linked.path))
        }
    }

    @Test func replacesOnlyTheSelectedVersionAndReturnsTheNewBaseline() async throws {
        try await withOriginal { url, baseline in
            let source = "新しい原稿\r\n二行目\n"
            let proposed = Data(("\u{FEFF}" + source).utf8)
            let originalAttributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let outcome = try await OriginalFileWriter.save(source: source, baseline: baseline, at: url)
            guard case let .saved(saved) = outcome else { Issue.record("Expected a verified save"); return }
            #expect(saved.originalBytes == proposed)
            #expect(saved.source == source)
            #expect(saved.format.encoding == .utf8BOM)
            #expect(saved.format.lineEndings == .mixed)
            #expect(saved.version != baseline.version)
            #expect(baseline.hasObservedParent == false)
            #expect(saved.hasObservedParent)
            #expect(try Data(contentsOf: url) == proposed)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attributes[.posixPermissions] as? Int == 0o640)
            #expect(attributes[.creationDate] as? Date == originalAttributes[.creationDate] as? Date)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
            let second = try await OriginalFileWriter.save(source: source + "続き", baseline: saved, at: url)
            guard case .saved = second else { Issue.record("The returned baseline did not support the next save"); return }
            #expect(try Data(contentsOf: url) == Data(("\u{FEFF}" + source + "続き").utf8))
        }
    }

    @Test(arguments: [false, true])
    func metadataRetryRechecksTheOriginalBeforePublishing(externalEdit: Bool) async throws {
        try await withOriginal { url, baseline in
            var attempts = 0
            var exchanges = 0
            let result = try OriginalFileWriter.save(source: "変更", baseline: baseline, at: url, beforeFinalCheck: {
                attempts += 1
                if attempts == 1 {
                    if externalEdit { try Data("外部の版".utf8).write(to: url) }
                    throw OriginalFileWriter.AttributeSnapshotChanged()
                }
            }, afterReplacement: { exchanges += 1 })
            if externalEdit {
                guard case .conflict = result else { Issue.record("Expected a conflict"); return }
                #expect(exchanges == 0)
                #expect(try Data(contentsOf: url) == Data("外部の版".utf8))
            } else {
                guard case let .saved(saved) = result else { Issue.record("Expected save after retry"); return }
                #expect(saved.source == "変更")
                #expect(attempts == 2 && exchanges == 1)
            }
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func metadataArrivingWhileSavingIsPreservedOnRetry() async throws {
        try await withOriginal { url, baseline in
            var checks = 0
            let tag = Data("同期".utf8)
            let result = try OriginalFileWriter.save(source: "変更", baseline: baseline, at: url, beforeFinalCheck: {
                checks += 1
                if checks == 1 { try Self.setFinderTags(tag, at: url) }
            }, afterReplacement: {})
            guard case let .saved(saved) = result else { Issue.record("Expected a verified save"); return }
            #expect(checks == 2)
            #expect(saved.source == "変更")
            #expect(try Self.finderTags(at: url, count: tag.count) == tag)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func repeatedPermissionChangesStopBeforeExchangeAndKeepTheOriginal() async throws {
        try await withOriginal { url, baseline in
            var checks = 0
            #expect(throws: OriginalFileWriter.SaveError.unsupportedMetadata(.changing)) {
                try OriginalFileWriter.save(source: "変更", baseline: baseline, at: url, beforeFinalCheck: {
                    checks += 1
                    let mode: mode_t = checks.isMultiple(of: 2) ? 0o600 : 0o644
                    try #require(chmod(url.path, mode) == 0)
                }, afterReplacement: { Issue.record("Unexpected exchange") })
            }
            let bytes = try Data(contentsOf: url)
            let names = try Self.names(nextTo: url)
            #expect(checks == 3)
            #expect(bytes == baseline.originalBytes)
            #expect(names == [url.lastPathComponent])
        }
    }

    @Test func repeatedUnknownXattrChangesStillSaveVerifiedTextAfterOneRetry() async throws {
        try await withOriginal { url, baseline in
            var checks = 0
            let outcome = try OriginalFileWriter.save(source: "変更", baseline: baseline, at: url, beforeFinalCheck: {
                checks += 1
                let value = Data("同期中\(checks)".utf8)
                let status = value.withUnsafeBytes {
                    setxattr(url.path, "com.example.unknown-sync", $0.baseAddress, $0.count, 0, 0)
                }
                try #require(status == 0)
            }, afterReplacement: {})
            guard case let .saved(saved) = outcome else { Issue.record("Expected save despite sync xattr churn"); return }
            #expect(checks == 2)
            #expect(saved.source == "変更")
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}変更".utf8))
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func concurrentSavesFromTheSameBaselineKeepTheFirstPublishedEdit() async throws {
        try await withOriginal { url, baseline in
            async let a = OriginalFileWriter.save(source: "Aの編集", baseline: baseline, at: url)
            async let b = OriginalFileWriter.save(source: "Bの編集", baseline: baseline, at: url)
            let results = try await [a, b]
            let saved = results.compactMap { outcome -> SelectedTextFile? in
                if case let .saved(file) = outcome { return file }
                return nil
            }
            #expect(saved.count == 1)
            #expect(results.count { if case .conflict = $0 { true } else { false } } == 1)
            #expect(try Data(contentsOf: url) == saved.first?.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func verifiesPublishedBytesWhenSyncAddsALinkAfterExchange() async throws {
        try await withOriginal { url, baseline in
            let synced = url.deletingLastPathComponent().appending(path: "同期先.md")
            let outcome = try OriginalFileWriter.save(source: "更新", baseline: baseline, at: url,
                                                      beforeFinalCheck: {}, afterReplacement: {
                try FileManager.default.linkItem(at: url, to: synced)
            })
            guard case let .saved(saved) = outcome else { Issue.record("Expected verified publication"); return }
            #expect(saved.source == "更新")
            #expect(try Data(contentsOf: synced) == saved.originalBytes)
            #expect(Set(try Self.names(nextTo: url)) == Set([url.lastPathComponent, synced.lastPathComponent]))
        }
    }

    @Test(arguments: [false, true])
    func linkDuringVerificationDoesNotBlockVerifiedSave(displaced: Bool) async throws {
        try await withOriginal { url, baseline in
            var swaps = 0
            var observations = 0
            let outcome = try OriginalFileWriter.save(source: "改稿", baseline: baseline, at: url,
                beforeFinalCheck: {}, afterReplacement: { swaps += 1 }, duringVerification: {
                    observations += 1
                    if observations == 1 {
                        let source = try displaced ? Self.stagedOriginal(nextTo: url) : url
                        let link = url.deletingLastPathComponent().appending(path: "mirror-\(observations)")
                        try FileManager.default.linkItem(at: source, to: link)
                    }
                })
            #expect(swaps == 1)
            #expect(observations == (displaced ? 1 : 2))
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}改稿".utf8))
            guard case let .saved(saved) = outcome else { Issue.record("Expected verified save"); return }
            #expect(saved.version == (try await SelectedTextFile.read(from: url)).version)
        }
    }

    @Test func retryDoesNotAdoptAnExternalEdit() async throws {
        try await withOriginal { url, baseline in
            let external = Data("\u{FEFF}外部".utf8)
            var checks = 0
            let outcome = try OriginalFileWriter.save(source: "改稿", baseline: baseline, at: url,
                beforeFinalCheck: {}, afterReplacement: {}, duringVerification: {
                    checks += 1
                    if checks == 1 {
                        let fd = open(url.path, O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
                        try #require(fd >= 0)
                        defer { _ = close(fd) }
                        var current = stat()
                        try #require(fstat(fd, &current) == 0)
                        let written = external.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
                        try #require(written == external.count)
                        let times = [current.st_atimespec, current.st_mtimespec]
                        try #require(times.withUnsafeBufferPointer { futimens(fd, $0.baseAddress) } == 0)
                    }
                })
            guard case let .unverifiedAfterReplacement(retained, .newBytes) = outcome else {
                Issue.record("A changed publication must not be confirmed"); return
            }
            #expect(checks == 2)
            #expect(try Data(contentsOf: url) == external)
            #expect(try Data(contentsOf: retained.appending(path: "contents")) == baseline.originalBytes)
        }
    }

    @Test func savesAtTenMiBAndReusesTheCheckedBaselineWithoutAllowingOversizedWrites() async throws {
        try await withOriginal { url, baseline in
            let mark = Data([0xEF, 0xBB, 0xBF])
            let source = String(repeating: "a", count: 10 * 1024 * 1024 - mark.count)
            let expected = mark + Data(source.utf8)

            let outcome = try await OriginalFileWriter.save(source: source, baseline: baseline, at: url)
            guard case let .saved(saved) = outcome else { Issue.record("Expected a verified save at 10 MiB"); return }
            #expect(saved.originalBytes == expected)
            #expect(saved.format.encoding == .utf8BOM)

            await #expect(throws: SelectedTextCopyWriter.WriteError.tooLarge) {
                try await OriginalFileWriter.save(source: source + "!", baseline: saved, at: url)
            }
            let reopened = try await SelectedTextFile.read(from: url)
            #expect(reopened.originalBytes == expected)
            #expect(reopened.version == saved.version)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])

            let second = try await OriginalFileWriter.save(source: "次の版\r\n", baseline: saved, at: url)
            guard case let .saved(next) = second else {
                Issue.record("Expected to replace the 10 MiB baseline cleanly")
                return
            }
            #expect(next.originalBytes == mark + Data("次の版\r\n".utf8))
            #expect(try Data(contentsOf: url) == next.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true])
    func changeTimeDriftRequiresTheSameIdentityModificationTimeAndBytes(externalEdit: Bool) async throws {
        try await withOriginal { url, baseline in
            var initial = stat()
            try #require(lstat(url.path, &initial) == 0)
            var expectedBytes = baseline.originalBytes
            if externalEdit {
                expectedBytes[expectedBytes.count - 1] ^= 1
                try expectedBytes.write(to: url)
                let times = [initial.st_atimespec, initial.st_mtimespec]
                try #require(utimensat(AT_FDCWD, url.path, times, 0) == 0)
            }
            // Mirror the metadata-only stat change observed after Drive synchronizes.
            try #require(chmod(url.path, 0o600) == 0)
            var changed = stat()
            try #require(lstat(url.path, &changed) == 0)
            try #require(SelectedTextFile.Version(changed) != baseline.version)
            let outcome = try await OriginalFileWriter.save(source: "続けて保存", baseline: baseline, at: url)
            if externalEdit {
                guard case .conflict = outcome else { Issue.record("Same-size external edit was not protected"); return }
                #expect(try Data(contentsOf: url) == expectedBytes)
            } else {
                guard case .saved(let file) = outcome else { Issue.record("Metadata-only drift blocked saving"); return }
                #expect(file.source == "続けて保存")
                var final = stat()
                try #require(lstat(url.path, &final) == 0)
                #expect(final.st_mode & 0o777 == 0o600)
            }
        }
    }

    enum TimestampChange: CaseIterable { case timestampOnly, sameSizeEdit, identicalReplacement, modifiedReplacement }

    @Test(arguments: TimestampChange.allCases)
    func newerModificationTimeOrSyncRecreationRequiresExactBaselineBytes(_ change: TimestampChange) async throws {
        try await withOriginal { url, _ in
            let baseline = try await SelectedTextFile.readForEditing(from: url)
            var bytes = baseline.originalBytes
            switch change {
            case .timestampOnly: break
            case .sameSizeEdit:
                bytes = Data("\u{FEFF}外部\r\n".utf8)
                try #require(bytes.count == baseline.originalBytes.count)
                try bytes.write(to: url)
            case .identicalReplacement:
                try bytes.write(to: url, options: .atomic)
            case .modifiedReplacement:
                bytes = Data("\u{FEFF}外部\r\n".utf8)
                try #require(bytes.count == baseline.originalBytes.count)
                try bytes.write(to: url, options: .atomic)
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let time = try #require(attributes[.modificationDate] as? Date)
            try FileManager.default.setAttributes([.modificationDate: time.addingTimeInterval(60)], ofItemAtPath: url.path)
            let observed = try await SelectedTextFile.read(from: url)
            try #require(observed.version != baseline.version)
            let replaced = change == .identicalReplacement || change == .modifiedReplacement
            try #require(observed.version.identifiesSameObject(as: baseline.version) == !replaced)

            let outcome = try await OriginalFileWriter.save(source: "編集後", baseline: baseline, at: url)
            if change == .timestampOnly || change == .identicalReplacement {
                guard case let .saved(saved) = outcome else { Issue.record("Expected save when baseline bytes match"); return }
                #expect(saved.originalBytes == Data("\u{FEFF}編集後".utf8))
            } else {
                guard case .conflict = outcome else { Issue.record("Expected a conflict"); return }
                #expect(try Data(contentsOf: url) == bytes)
            }
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func modificationTimeChangingDuringStagingStillStopsTheSave() async throws {
        try await withOriginal { url, baseline in
            let result = try OriginalFileWriter.save(source: "変更", baseline: baseline, at: url, beforeFinalCheck: {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                let time = try #require(attributes[.modificationDate] as? Date)
                try FileManager.default.setAttributes([.modificationDate: time.addingTimeInterval(60)], ofItemAtPath: url.path)
            }, afterReplacement: { Issue.record("Unexpected exchange") })
            guard case .conflict = result else { Issue.record("Expected a conflict during staging"); return }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func rejectsDiskChangesBeforeCommitAndDoesNotLeaveStage() async throws {
        try await withOriginal { url, baseline in
            let external = Data("別の原稿\r\n".utf8)
            try external.write(to: url)
            let result = try await OriginalFileWriter.save(source: "上書きしない", baseline: baseline, at: url)
            guard case .conflict = result else { Issue.record("Expected a conflict"); return }
            #expect(try Data(contentsOf: url) == external)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func doesNotReplaceASecondNameForTheSameInode() async throws {
        try await withOriginal { url, _ in
            let alias = url.deletingLastPathComponent().appendingPathComponent("alias.md")
            try FileManager.default.linkItem(at: url, to: alias)
            let baseline = try await SelectedTextFile.read(from: url)
            let result = try await OriginalFileWriter.save(source: "更新", baseline: baseline, at: url)
            guard case let .saved(saved) = result else { Issue.record("Expected save"); return }
            #expect(try Data(contentsOf: url) == saved.originalBytes)
            #expect(try Data(contentsOf: alias) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url).count == 2)
        }
    }

    @Test func folderSnapshotCannotSaveThroughAnotherParentEvenWithTheSameFileVersion() async throws {
        try await withOriginal { url, _ in
            let folder = url.deletingLastPathComponent()
            let other = folder.appending(path: "other", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            let alias = other.appending(path: url.lastPathComponent)
            try FileManager.default.linkItem(at: url, to: alias)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let entry = try #require(catalog.entries.first)
            let baseline = try await catalog.readEntry(entry.id, from: folder)
            let aliasSnapshot = try await SelectedTextFile.read(from: alias)
            try #require(aliasSnapshot.version == baseline.version)

            let outcome = try await OriginalFileWriter.save(source: baseline.source, baseline: baseline, at: alias)
            guard case .conflict = outcome else {
                Issue.record("A folder selection must not bind the same inode through another parent.")
                return
            }
            #expect(try Data(contentsOf: alias) == baseline.originalBytes)
        }
    }

    @Test func identicalBytesStillCheckTheOriginalAndDoNotReplaceIt() async throws {
        try await withOriginal { url, baseline in
            let result = try await OriginalFileWriter.save(source: baseline.source, baseline: baseline, at: url)
            guard case .unchanged = result else { Issue.record("Expected unchanged without a replacement"); return }
            let current = try await SelectedTextFile.read(from: url)
            #expect(current.version == baseline.version)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func changesDuringStagingAreNotPublishedOver() async throws {
        try await withOriginal { url, baseline in
            let external = Data("別の編集\r\n".utf8)
            let result = try OriginalFileWriter.save(source: "保存しない", baseline: baseline, at: url, beforeFinalCheck: {
                // Deterministic second edit while a save is preparing, before its final check.
                try external.write(to: url)
            }, afterReplacement: {
                Issue.record("The final check must reject this save")
            })
            guard case .conflict = result else { Issue.record("Expected a conflict"); return }
            #expect(try Data(contentsOf: url) == external)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func changedWhileReadingBeforeExchangeIsAConflictWithoutPostReplacementSync() async throws {
        try await withOriginal { url, baseline in
            let result = try OriginalFileWriter.save(source: "保存しない", baseline: baseline, at: url, beforeFinalCheck: {
                throw SelectedTextFile.ReadError.changedWhileReading
            }, afterReplacement: {
                Issue.record("A pre-exchange conflict must not replace the original")
            }, syncAfterReplacement: { _ in
                Issue.record("Post-replacement sync must not run before exchange")
            })
            guard case .conflict = result else { Issue.record("Expected a conflict"); return }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    enum PostReplacementFailure: CaseIterable {
        case displacedDirectorySync, parentSync, observation, cancellation
    }

    @Test(arguments: PostReplacementFailure.allCases)
    func bothDirectoriesAreSyncedInOrderAndTheDisplacedVersionIsRetained(_ failure: PostReplacementFailure) async throws {
        try await withOriginal { url, baseline in
            // Cancel only the save's task, not the test running the fixture.
            let save = Task {
                let source = "確定稿\r\n"
                let proposed = Data(("\u{FEFF}" + source).utf8)
                var synced: [SelectedTextFile.Version] = []
                var observedExchange = false
                let result = try OriginalFileWriter.save(source: source, baseline: baseline, at: url, beforeFinalCheck: {},
                    afterReplacement: {
                        #expect(try Data(contentsOf: url) == proposed)
                        observedExchange = true
                        if failure == .observation { throw SelectedTextFile.ReadError.changedWhileReading }
                        if failure == .cancellation { withUnsafeCurrentTask { $0?.cancel() } }
                    }, syncAfterReplacement: { fd in
                        #expect(observedExchange)
                        #expect(Task.isCancelled == (failure == .cancellation))
                        var info = stat()
                        try #require(fstat(fd, &info) == 0)
                        #expect(info.st_mode & S_IFMT == S_IFDIR)
                        synced.append(.init(info))
                        switch (failure, synced.count) {
                        case (.displacedDirectorySync, 1), (.parentSync, 2):
                            throw OriginalFileWriter.SaveError.accessDenied
                        default:
                            #expect(Darwin.fsync(fd) == 0)
                        }
                    })
                guard case let .unverifiedAfterReplacement(retainedDirectory, issue) = result else {
                    Issue.record("Expected an unverified replacement"); return
                }
                let expected: OriginalFileWriter.VerificationIssue = switch failure {
                case .displacedDirectorySync: .stageSync
                case .parentSync: .parentSync
                case .observation: .observation
                case .cancellation: .cancelled
                }
                #expect(issue == expected)
                try #require(synced.count == 2)
                let parent = url.deletingLastPathComponent()
                #expect(synced[0].identifiesSameObject(as: try Self.directoryVersion(at: retainedDirectory)))
                #expect(synced[1].identifiesSameObject(as: try Self.directoryVersion(at: parent)))
                #expect(try Data(contentsOf: url) == proposed)
                #expect(try Data(contentsOf: retainedDirectory.appendingPathComponent("contents")) == baseline.originalBytes)
                let attributes = try FileManager.default.attributesOfItem(atPath: retainedDirectory.path)
                #expect(attributes[.posixPermissions] as? Int == 0o700)
            }
            try await save.value
        }
    }

    enum ChangedAfterSwap: CaseIterable { case executableBit, name }

    @Test(arguments: ChangedAfterSwap.allCases, [false, true])
    func verificationIssueIdentifiesStructuralProblemsAfterSwap(_ change: ChangedAfterSwap, displaced: Bool) async throws {
        try await withOriginal { url, baseline in
            let renamed = url.deletingLastPathComponent().appending(path: "renamed.md")
            let result = try OriginalFileWriter.save(source: "保存案", baseline: baseline, at: url,
                beforeFinalCheck: {}, afterReplacement: {
                    let file = try displaced ? Self.stagedOriginal(nextTo: url) : url
                    switch change {
                    case .executableBit:
                        try #require(chmod(file.path, 0o700) == 0)
                    case .name:
                        try FileManager.default.moveItem(at: file, to: renamed)
                    }
                })
            if displaced && change == .executableBit {
                guard case let .saved(saved) = result else {
                    Issue.record("Displaced-only mode changes must not block a verified save"); return
                }
                #expect(saved.source == "保存案")
                return
            }
            guard case let .unverifiedAfterReplacement(directory, issue) = result else {
                Issue.record("A structural post-swap mismatch must not be confirmed"); return
            }
            let expected: OriginalFileWriter.VerificationIssue = switch change {
            case .executableBit: .newPermissions
            case .name: displaced ? .oldName : .newName
            }
            #expect(issue == expected)
            let old = displaced && change == .name ? renamed : directory.appending(path: "contents")
            #expect(try Data(contentsOf: old) == baseline.originalBytes)
        }
    }

    @Test func aSyncedModificationDateAfterExchangeIsAdoptedWhenBytesMatch() async throws {
        try await withOriginal { url, baseline in
            let syncedDate = Date(timeIntervalSince1970: 1_600_000_000)
            let result = try OriginalFileWriter.save(source: "確定稿\n", baseline: baseline, at: url, beforeFinalCheck: {}, afterReplacement: {
                try FileManager.default.setAttributes([.modificationDate: syncedDate], ofItemAtPath: url.path)
            })
            guard case let .saved(saved) = result else {
                Issue.record("A timestamp-only adjustment after exchange must not leave the save unverified"); return
            }
            #expect(saved.originalBytes == Data("\u{FEFF}確定稿\n".utf8))
            #expect(saved.version == (try await SelectedTextFile.read(from: url)).version)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true])
    func initialSavePreflightRestoresThreadPolicyEvenOnFailure(fails: Bool) throws {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let original = getiopolicy_np(type, scope)
        try #require(original >= 0)
        try #require(setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_ON) == 0)
        defer { #expect(setiopolicy_np(type, scope, original) == 0) }
        let run = {
            try OriginalFileWriter.withNonMaterializingPreflight {
                #expect(getiopolicy_np(type, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                if fails { throw CancellationError() }
                return "preflight"
            }
        }
        if fails {
            #expect(throws: CancellationError.self) { _ = try run() }
        } else {
            #expect(try run() == "preflight")
        }
        #expect(getiopolicy_np(type, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_ON)
    }

    @Test(arguments: [EACCES, EPERM])
    func initialPermissionErrnosDistinguishParentAndSelectedLeaf(_ code: Int32) {
        #expect(OriginalFileWriter.initialParentAccessError(code) == .parentAccessDenied)
        #expect(OriginalFileWriter.initialSelectionAccessError(code) == .selectionAccessDenied)
    }

    @Test func initialMaterializationErrnoIsNotPermissionDenial() {
        #expect(OriginalFileWriter.initialParentAccessError(EDEADLK) == .materializationUnavailable)
        #expect(OriginalFileWriter.initialSelectionAccessError(EDEADLK) == .materializationUnavailable)
    }

    @Test(arguments: [ENOENT, ELOOP, ENOTDIR, ENAMETOOLONG, EINTR, EIO, ENOSPC, EROFS])
    func otherInitialErrnosDoNotImplyPermissionDenial(_ code: Int32) {
        #expect(OriginalFileWriter.initialParentAccessError(code) == nil)
        #expect(OriginalFileWriter.initialSelectionAccessError(code) == nil)
    }

    enum InitialAccessCheck: CaseIterable {
        case parentOpen, originalStat, originalOpen
    }

    @Test(arguments: InitialAccessCheck.allCases)
    func initialPermissionDenialIdentifiesTheDeniedAccessAndDoesNotReachStaging(_ check: InitialAccessCheck) async throws {
        try await withOriginal { url, baseline in
            let parentPath = url.deletingLastPathComponent().path
            let (path, restricted, restored): (String, mode_t, mode_t) = switch check {
            case .parentOpen: (parentPath, 0o300, 0o700) // No directory read.
            case .originalStat: (parentPath, 0o400, 0o700) // Open is allowed; lookup is not.
            case .originalOpen: (url.path, 0o000, 0o640) // Lookup is allowed; file read is not.
            }
            let expected: OriginalFileWriter.SaveError = check == .parentOpen ? .parentAccessDenied : .selectionAccessDenied
            do {
                try #require(chmod(path, restricted) == 0)
                defer { #expect(chmod(path, restored) == 0) }
                #expect(throws: expected) {
                    try OriginalFileWriter.save(source: "書き込まない", baseline: baseline, at: url,
                                                beforeFinalCheck: { Issue.record("Unexpected staging") },
                                                afterReplacement: { Issue.record("Unexpected exchange") })
                }
            }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func permissionDenialReopeningParentAfterStagingKeepsTheOrdinaryError() async throws {
        try await withOriginal { url, baseline in
            let parentPath = url.deletingLastPathComponent().path
            do {
                defer { #expect(chmod(parentPath, 0o700) == 0) }
                #expect(throws: SelectedTextCopyWriter.WriteError.accessDenied) {
                    try OriginalFileWriter.save(source: "書き込まない", baseline: baseline, at: url, beforeFinalCheck: {
                        // Break only the later open for reading; keep the stage removable via the already open fd.
                        try #require(chmod(parentPath, 0o300) == 0)
                    }, afterReplacement: { Issue.record("Unexpected exchange") })
                }
            }
            let finalBytes = try Data(contentsOf: url)
            let finalNames = try Self.names(nextTo: url)
            #expect(finalBytes == baseline.originalBytes)
            #expect(finalNames == [url.lastPathComponent])
        }
    }

    @Test func readOnlyOriginalFailsWithoutTryingToReplaceIt() async throws {
        try await withOriginal { url, _ in
            try FileManager.default.setAttributes([.posixPermissions: 0o440], ofItemAtPath: url.path)
            let baseline = try await SelectedTextFile.read(from: url)
            await #expect(throws: OriginalFileWriter.SaveError.accessDenied) {
                try await OriginalFileWriter.save(source: "編集内容", baseline: baseline, at: url)
            }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func cancelsAfterStagingWithoutChangingTheOriginal() async throws {
        try await withOriginal { url, baseline in
            let save = Task {
                try OriginalFileWriter.save(source: "取消する編集", baseline: baseline, at: url, beforeFinalCheck: {
                    withUnsafeCurrentTask { $0?.cancel() }
                }, afterReplacement: {
                    Issue.record("Cancelled save must not replace the original")
                })
            }
            await #expect(throws: CancellationError.self) { try await save.value }
            let current = try await SelectedTextFile.read(from: url)
            #expect(current.version == baseline.version)
            #expect(current.originalBytes == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true])
    func preservesOrderedACLEntriesOnSuccessiveOriginalSaves(parentHasACL: Bool) async throws {
        try await withOriginal { url, _ in
            if parentHasACL {
                try Self.setACL(["deny:writeextattr"], at: url.deletingLastPathComponent())
            }
            try Self.setACL(["deny:execute", "allow:readattr"], at: url)
            let originalACL = try Self.observedACL(at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let first = try await OriginalFileWriter.save(source: "変更後\r\n", baseline: baseline, at: url)
            guard case let .saved(saved) = first else { Issue.record("Expected a verified save"); return }
            #expect(try Self.observedACL(at: url) == originalACL)
            let second = try await OriginalFileWriter.save(source: "追記\r\n", baseline: saved, at: url)
            guard case .saved = second else { Issue.record("Expected a verified second save"); return }
            #expect(try Self.observedACL(at: url) == originalACL)
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}追記\r\n".utf8))
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: ["write", "delete"])
    func aRestrictiveACLDoesNotPermitReplacement(permission: String) async throws {
        try await withOriginal { url, _ in
            try Self.setACL(["deny:\(permission)"], at: url)
            // The deny-delete fixture must not block its own test teardown.
            defer { try? Self.setACL(["allow:readattr"], at: url) }
            let originalACL = try Self.observedACL(at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let expected: OriginalFileWriter.SaveError = permission == "write" ? .accessDenied : .unsupportedMetadata(.acl)
            #expect(throws: expected) {
                try OriginalFileWriter.save(source: "保存不可", baseline: baseline, at: url,
                                            beforeFinalCheck: { Issue.record("Unexpected staging") },
                                            afterReplacement: { Issue.record("Unexpected exchange") })
            }
            #expect(try Self.observedACL(at: url) == originalACL)
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func folderOnlyReadPermissionDoesNotBlockOrSpreadToOriginalOrCopy() async throws {
        try await withOriginal { url, baseline in
            let parent = url.deletingLastPathComponent()
            try Self.setACL(["allow:read,readattr,readextattr,readsecurity,execute"], at: parent)
            let parentACL = try Self.observedACL(at: parent)
            let result = try await OriginalFileWriter.save(source: "変更", baseline: baseline, at: url)
            guard case let .saved(saved) = result else { Issue.record("Expected a verified save"); return }
            let copy = parent.appending(path: "copy.md")
            try await SelectedTextCopyWriter.write(source: saved.source, encoding: saved.format.encoding, to: copy)
            #expect(try Data(contentsOf: copy) == saved.originalBytes)
            #expect(try Self.observedACL(at: parent) == parentACL)
            for file in [url, copy] {
                let acl = acl_get_file(file.path, ACL_TYPE_EXTENDED)
                let error = errno
                defer { if let acl { _ = acl_free(UnsafeMutableRawPointer(acl)) } }
                #expect(acl == nil && error == ENOENT)
            }
        }
    }

    @Test func aDirectoryInheritingACLIsRejectedBeforeCreatingAStageDirectory() async throws {
        try await withOriginal { url, baseline in
            let parent = url.deletingLastPathComponent()
            try Self.setACL(["deny,directory_inherit:writeextattr"], at: parent)
            defer { try? Self.setACL(["deny:writeextattr"], at: parent) }
            let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            try #require(fd >= 0)
            defer { _ = close(fd) }
            // A direct file create does not inherit the directory-only rule.
            _ = try SelectedTextCopyWriter.trustedParentInfo(fd)
            #expect(throws: SelectedTextCopyWriter.WriteError.accessDenied) {
                try SelectedTextCopyWriter.trustedParentInfo(fd, createsPrivateDirectory: true)
            }
            await #expect(throws: SelectedTextCopyWriter.WriteError.accessDenied) {
                try await OriginalFileWriter.save(source: "保存不可", baseline: baseline, at: url)
            }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true]) func anACLChangeAfterExchangeOnlyBlocksOnPublishedFile(changeDisplaced: Bool) async throws {
        try await withOriginal { url, _ in
            try Self.setACL(["allow:readattr"], at: url)
            let originalACL = try Self.observedACL(at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let result = try OriginalFileWriter.save(source: "保存案", baseline: baseline, at: url,
                                                     beforeFinalCheck: {}, afterReplacement: {
                let changedURL = if changeDisplaced {
                    try Self.stagedOriginal(nextTo: url)
                } else {
                    url
                }
                try Self.setACL(["deny:execute"], at: changedURL)
            })
            if changeDisplaced {
                guard case let .saved(saved) = result else {
                    Issue.record("Displaced-only ACL change must not leave a verified publication unconfirmed"); return
                }
                #expect(saved.source == "保存案")
                #expect(try Self.observedACL(at: url) == originalACL)
            } else {
                guard case let .unverifiedAfterReplacement(retainedDirectory, .newACL) = result else {
                    Issue.record("Expected the changed published ACL to make the save unverified"); return
                }
                let displaced = retainedDirectory.appendingPathComponent("contents")
                #expect(try Data(contentsOf: displaced) == baseline.originalBytes)
                #expect(try Self.observedACL(at: displaced) == originalACL)
                #expect(try Self.observedACL(at: url) != originalACL)
            }
        }
    }

    @Test func preservesACLAlongsideFinderTagsWhenCloning() async throws {
        try await withOriginal { url, _ in
            let tags = try PropertyListSerialization.data(fromPropertyList: ["確認用\n6"], format: .binary, options: 0)
            try Self.setFinderTags(tags, at: url)
            try Self.setACL(["deny:execute", "allow:readattr"], at: url)
            let originalACL = try Self.observedACL(at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let outcome = try await OriginalFileWriter.save(source: "変更後\r\n", baseline: baseline, at: url)
            guard case let .saved(saved) = outcome else { Issue.record("Expected verified save"); return }
            #expect(saved.source == "変更後\r\n")
            #expect(try Self.observedACL(at: url) == originalACL)
            #expect(try Self.finderTags(at: url, count: tags.count) == tags)
        }
    }

    @Test func preservesFinderTagsOnSuccessiveOriginalSaves() async throws {
        try await withOriginal { url, _ in
            let tags = try PropertyListSerialization.data(fromPropertyList: ["確認用\n6", "草稿\n2"],
                                                          format: .binary, options: 0)
            try Self.setFinderTags(tags, at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let first = try await OriginalFileWriter.save(source: "変更後\r\n", baseline: baseline, at: url)
            guard case let .saved(saved) = first else { Issue.record("Expected a verified save"); return }
            #expect(try Self.finderTags(at: url, count: tags.count) == tags)
            let second = try await OriginalFileWriter.save(source: "追記\r\n", baseline: saved, at: url)
            guard case .saved = second else { Issue.record("Expected a verified second save"); return }
            #expect(try Self.finderTags(at: url, count: tags.count) == tags)
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}追記\r\n".utf8))
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func aTagOrLabelChangeAfterExchangeStillConfirmsVerifiedBytes() async throws {
        try await withOriginal { url, _ in
            let tags = try PropertyListSerialization.data(fromPropertyList: ["変更前\n6"], format: .binary, options: 0)
            let updated = try PropertyListSerialization.data(fromPropertyList: ["変更後\n6"], format: .binary, options: 0)
            var finderInfo = Data(count: 32)
            finderInfo[9] = 12
            var updatedInfo = finderInfo
            updatedInfo[9] = 4
            try Self.setFinderTags(tags, at: url)
            try Self.setFinderInfo(finderInfo, at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let result = try OriginalFileWriter.save(source: "保存案", baseline: baseline, at: url,
                                                     beforeFinalCheck: {}, afterReplacement: {
                try Self.setFinderTags(updated, at: url)
                try Self.setFinderInfo(updatedInfo, at: url)
            })
            guard case let .saved(saved) = result else {
                Issue.record("Post-swap Finder metadata changes must not fail a byte-verified save"); return
            }
            #expect(saved.source == "保存案")
            #expect(try Self.finderTags(at: url, count: updated.count) == updated)
            #expect(try Self.finderInfo(at: url) == updatedInfo)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true])
    func preservesFinderLabelWithOrWithoutTags(onTaggedFile: Bool) async throws {
        try await withOriginal { url, _ in
            let tags = try PropertyListSerialization.data(fromPropertyList: ["確認用\n6"], format: .binary, options: 0)
            if onTaggedFile { try Self.setFinderTags(tags, at: url) }
            var finderInfo = Data(count: 32)
            finderInfo[9] = 12 // FileInfo.finderFlags: legacy Finder color label (big-endian).
            try Self.setFinderInfo(finderInfo, at: url)
            let baseline = try await SelectedTextFile.read(from: url)

            let first = try await OriginalFileWriter.save(source: "追記一\r\n", baseline: baseline, at: url)
            guard case let .saved(saved) = first else { Issue.record("Expected a verified first save"); return }
            #expect(try Self.finderInfo(at: url) == finderInfo)
            let second = try await OriginalFileWriter.save(source: "追記二\r\n", baseline: saved, at: url)
            guard case .saved = second else { Issue.record("Expected a verified second save"); return }
            #expect(try Self.finderInfo(at: url) == finderInfo)
            if onTaggedFile { #expect(try Self.finderTags(at: url, count: tags.count) == tags) }
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}追記二\r\n".utf8))
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [0, 8, 9, 24])
    func preservesClonedFinderInfoThatAlsoContainsNonLabelBits(byte: Int) async throws {
        try await withOriginal { url, _ in
            let tags = try PropertyListSerialization.data(fromPropertyList: ["確認用\n6"], format: .binary, options: 0)
            try Self.setFinderTags(tags, at: url)
            var finderInfo = Data(count: 32)
            finderInfo[9] = 12
            finderInfo[byte] |= 1 // Outside the color bits: type, other flags, or extended flags.
            try Self.setFinderInfo(finderInfo, at: url)
            let baseline = try await SelectedTextFile.read(from: url)

            let result = try await OriginalFileWriter.save(source: "保存した原稿", baseline: baseline, at: url)
            guard case let .saved(saved) = result else { Issue.record("Expected save"); return }
            #expect(saved.source == "保存した原稿")
            #expect(try Self.finderTags(at: url, count: tags.count) == tags)
            #expect(try Self.finderInfo(at: url) == finderInfo)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func acceptsLocalDocumentStampsWhileKeepingQuarantineFlagsAndDownloadEvents() {
        let first = Data("0086;65000001;Hazakura;".utf8)
        let later = Data("0086;65000002;Hazakura;".utf8)
        #expect(OriginalFileWriter.canInheritQuarantine(from: nil, onNewFile: later))
        #expect(OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: later))
        #expect(OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: first))
        #expect(!OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: nil))
        for other in ["0086;65000002;Hazakura;event", "0086;notatime;Hazakura;"] {
            #expect(!OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: Data(other.utf8)))
        }
        #expect(OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: Data("0086;65000000;Other;".utf8)))
        // macOS makes its own quarantine record on the receiving machine.
        #expect(OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: Data("0082;65000002;Hazakura;".utf8)))
        let download = Data("0086;65000001;Browser;event".utf8)
        #expect(OriginalFileWriter.canInheritQuarantine(from: nil, onNewFile: download))
        #expect(!OriginalFileWriter.canInheritQuarantine(from: download, onNewFile: later))
        #expect(!OriginalFileWriter.canInheritQuarantine(from: Data([255]), onNewFile: later))
    }

    @Test func identifiesVolatileOSAndCloudSyncAttributes() {
        for volatile in [
            "com.apple.provenance",
            "com.apple.macl",
            "com.apple.lastuseddate#PS",
            "com.apple.decmpfs",
            "com.apple.fileprovider.fpfs#P",
            "com.google.drivefs.item-id#S",
            "com.dropbox.attrs",
            "com.microsoft.OneDrive.sync",
            "com.box.metadata",
            "com.apple.icloud.desktop",
            "com.apple.bird.state",
        ] {
            #expect(OriginalFileWriter.isVolatileSystemOrSyncAttribute(volatile))
        }
        for preserved in [
            "com.apple.metadata:_kMDItemUserTags",
            "com.apple.FinderInfo",
            "com.apple.quarantine",
            "com.example.hazakura-synthetic",
        ] {
            #expect(!OriginalFileWriter.isVolatileSystemOrSyncAttribute(preserved))
        }
    }

    @Test(arguments: [
        "0081;65f1c300;Chrome;11111111-2222-3333-4444-555555555555",
        "2082;65f1c300;Google Drive;",
        "0083;65f1c300;Safari;AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
    ])
    func nonExecutableManuscriptSavesDespiteExternalOrSyncedQuarantineRestamp(_ originalRecord: String) async throws {
        try await withOriginal { url, _ in
            let root = url.deletingLastPathComponent().appending(path: "Recovery", directoryHint: .isDirectory)
            let lease = try DraftRecoveryStore.claimApplicationSession(in: root)
            defer { withExtendedLifetime(lease) {} }
            func setQuarantine(_ value: String, at file: URL) throws {
                let bytes = Data(value.utf8)
                let status = bytes.withUnsafeBytes {
                    setxattr(file.path, Self.quarantineName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
                }
                try #require(status == 0)
            }
            try setQuarantine(originalRecord, at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let outcome = try OriginalFileWriter.save(
                source: "Googleドライブ上の更新\r\n", baseline: baseline, at: url, stagingRoot: root,
                beforeFinalCheck: {
                    let stage = try Self.stagedOriginal(nextTo: root.appending(path: "manifest"))
                    // Simulate macOS App Sandbox stamping the staged file differently from the original.
                    try setQuarantine("0086;65f1c301;HazakuraNext;", at: stage)
                }, afterReplacement: {
                    // Simulate FileProvider/macOS restamping both published and displaced files at swap.
                    let old = try Self.stagedOriginal(nextTo: root.appending(path: "manifest"))
                    try setQuarantine("2082;65f1c302;HazakuraNext;", at: url)
                    try setQuarantine("0086;65f1c302;HazakuraNext;", at: old)
                }
            )
            guard case let .saved(saved) = outcome else {
                Issue.record("Non-executable text save must succeed despite OS/sync quarantine changes"); return
            }
            #expect(saved.source == "Googleドライブ上の更新\r\n")
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}Googleドライブ上の更新\r\n".utf8))
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["application.lock"])
        }
    }

    @Test func volatileCloudSyncXattrsBeforeDuringAndAfterSwapDoNotBlockSaving() async throws {
        try await withOriginal { url, _ in
            func setAttr(_ name: String, _ text: String, at file: URL) throws {
                let bytes = Data(text.utf8)
                let status = bytes.withUnsafeBytes { setxattr(file.path, name, $0.baseAddress, $0.count, 0, 0) }
                try #require(status == 0)
            }
            try setAttr("com.google.drivefs.item-id#S", "drive-1", at: url)
            try setAttr("com.apple.fileprovider.fpfs#P", "fp-1", at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let outcome = try OriginalFileWriter.save(
                source: "同期中保存\r\n", baseline: baseline, at: url,
                beforeFinalCheck: {
                    try setAttr("com.google.drivefs.item-id#S", "drive-2", at: url)
                    try setAttr("com.apple.fileprovider.fpfs#P", "fp-2", at: url)
                }, afterReplacement: {
                    let old = try Self.stagedOriginal(nextTo: url)
                    try setAttr("com.google.drivefs.item-id#S", "drive-3", at: url)
                    try setAttr("com.google.drivefs.item-id#S", "drive-old", at: old)
                }
            )
            guard case let .saved(saved) = outcome else {
                Issue.record("Volatile cloud-sync xattrs must not block saving"); return
            }
            #expect(saved.source == "同期中保存\r\n")
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}同期中保存\r\n".utf8))
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func privateStageSwitchesToSiblingWhenSyncAddsHardLinkBeforeExchange() async throws {
        try await withOriginal { url, baseline in
            let root = url.deletingLastPathComponent().appending(path: "Recovery", directoryHint: .isDirectory)
            let lease = try DraftRecoveryStore.claimApplicationSession(in: root)
            defer { withExtendedLifetime(lease) {} }
            let syncMirror = url.deletingLastPathComponent().appending(path: "sync-mirror.md")
            var checks = 0
            let outcome = try OriginalFileWriter.save(
                source: "リンク追加後の保存\r\n", baseline: baseline, at: url, stagingRoot: root,
                beforeFinalCheck: {
                    checks += 1
                    if checks == 1 {
                        // Private stage was chosen; simulate Google Drive adding a hard link mid-save.
                        try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
                        try FileManager.default.linkItem(at: url, to: syncMirror)
                    } else {
                        // Retry switched cleanly to a sibling stage.
                        #expect(try Self.names(nextTo: url).contains { $0.hasPrefix(".hazakura-save-") })
                    }
                }, afterReplacement: {}
            )
            guard case let .saved(saved) = outcome else {
                Issue.record("Expected fallback to sibling stage to succeed"); return
            }
            #expect(checks == 2)
            #expect(saved.source == "リンク追加後の保存\r\n")
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}リンク追加後の保存\r\n".utf8))
            #expect(try Data(contentsOf: syncMirror) == baseline.originalBytes)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["application.lock"])
        }
    }

    @Test func preservesHiddenAndNodumpFlagsWithoutRejectingSave() async throws {
        try await withOriginal { url, _ in
            try #require(chflags(url.path, UInt32(UF_HIDDEN | UF_NODUMP)) == 0)
            let baseline = try await SelectedTextFile.read(from: url)
            let outcome = try await OriginalFileWriter.save(source: "隠し原稿\r\n", baseline: baseline, at: url)
            guard case let .saved(saved) = outcome else {
                Issue.record("UF_HIDDEN / UF_NODUMP must not block saving"); return
            }
            #expect(saved.source == "隠し原稿\r\n")
            var after = stat()
            try #require(lstat(url.path, &after) == 0)
            #expect(after.st_flags & UInt32(UF_HIDDEN | UF_NODUMP) == UInt32(UF_HIDDEN | UF_NODUMP))
        }
    }

    @Test func executableFileStillProtectsDownloadQuarantineAcrossSave() async throws {
        try await withOriginal { url, _ in
            try #require(chmod(url.path, 0o700) == 0)
            let download = Data("0081;65f1c300;Chrome;11111111-2222-3333-4444-555555555555".utf8)
            let setStatus = download.withUnsafeBytes {
                setxattr(url.path, Self.quarantineName, $0.baseAddress, $0.count, 0, XATTR_CREATE | XATTR_NOFOLLOW)
            }
            try #require(setStatus == 0)
            let baseline = try await SelectedTextFile.read(from: url)
            let outcome = try OriginalFileWriter.save(
                source: "#!/bin/sh\necho ok\n", baseline: baseline, at: url,
                beforeFinalCheck: {}, afterReplacement: {
                    // Stripping download quarantine on an executable must fail verification.
                    _ = removexattr(url.path, Self.quarantineName, XATTR_NOFOLLOW)
                }
            )
            guard case let .unverifiedAfterReplacement(retained, .newQuarantine) = outcome else {
                Issue.record("Executable file must still verify quarantine preservation"); return
            }
            #expect(try Data(contentsOf: retained.appending(path: "contents")) == baseline.originalBytes)
        }
    }

    @Test func preservesOriginalQuarantineAcrossRepeatedSaves() async throws {
        try await withOriginal { url, _ in
            try Self.attachFixtureQuarantine(to: url)
            var baseline = try await SelectedTextFile.read(from: url)
            for text in ["長い原稿を短くする", "稿"] {
                let outcome = try await OriginalFileWriter.save(source: text, baseline: baseline, at: url)
                guard case let .saved(saved) = outcome else { Issue.record("Expected a verified save"); return }
                #expect(saved.source == text)
                #expect(try Self.quarantine(at: url) == Self.fixtureQuarantine)
                #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
                baseline = saved
            }
        }
    }

    @Test func executableStageQuarantineTamperingDoesNotReachTheOriginal() async throws {
        try await withOriginal { url, _ in
            try #require(chmod(url.path, 0o700) == 0)
            try Self.attachFixtureQuarantine(to: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let result = try OriginalFileWriter.save(source: "保存しない", baseline: baseline, at: url,
                                                      beforeFinalCheck: {
                let stage = try Self.stagedOriginal(nextTo: url)
                // Stripping the executable's quarantine on the prepared stage must prevent exchange.
                try #require(removexattr(stage.path, Self.quarantineName, XATTR_NOFOLLOW) == 0)
            }, afterReplacement: {
                Issue.record("A nonmatching executable stage must not replace the original")
            })
            guard case .conflict = result else { Issue.record("Expected a conflict"); return }
            let current = try await SelectedTextFile.read(from: url)
            #expect(current.version == baseline.version)
            #expect(current.originalBytes == baseline.originalBytes)
            #expect(try Self.quarantine(at: url) == Self.fixtureQuarantine)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func syncedMetadataIsPreservedAcrossEditsFromSeparateOpenSessions() async throws {
        try await withOriginal { url, _ in
            let name = "com.example.hazakura-synthetic"
            let content = Data("残す属性".utf8)
            let status = content.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
            try #require(status == 0)
            for edit in ["Aで追記", "Bで変更", "再びAで保存"] {
                let reopened = try await SelectedTextFile.read(from: url)
                let outcome = try await OriginalFileWriter.save(source: edit, baseline: reopened, at: url)
                guard case let .saved(saved) = outcome else { Issue.record("Expected a verified save"); return }
                #expect(saved.source == edit)
            }
            var observed = Data(count: content.count)
            let count = observed.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
            #expect(count == content.count)
            #expect(observed == content)
            #expect(try await SelectedTextFile.read(from: url).source == "再びAで保存")
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true], [false, true])
    func displacedByteChangesAreNeverConfirmedOrDeleted(
        afterReplacement: Bool, restoreModificationTime: Bool
    ) async throws {
        try await withOriginal { url, baseline in
            var expectedDisplaced = baseline.originalBytes
            expectedDisplaced[0] ^= 0x01
            var mutated = false
            func mutateDisplaced() throws {
                guard !mutated else { return }
                mutated = true
                let stage = try Self.stagedOriginal(nextTo: url)
                let fd = open(stage.path, O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
                try #require(fd >= 0)
                defer { _ = close(fd) }
                var before = stat()
                try #require(fstat(fd, &before) == 0)
                let value = expectedDisplaced[0]
                let written = Swift.withUnsafeBytes(of: value) { pwrite(fd, $0.baseAddress, 1, 0) }
                try #require(written == 1)
                if restoreModificationTime {
                    let times = [before.st_atimespec, before.st_mtimespec]
                    try #require(times.withUnsafeBufferPointer { futimens(fd, $0.baseAddress) } == 0)
                }
            }

            let outcome = try OriginalFileWriter.save(
                source: "改稿", baseline: baseline, at: url,
                beforeFinalCheck: {},
                afterReplacement: { if afterReplacement { try mutateDisplaced() } },
                duringVerification: { if !afterReplacement { try mutateDisplaced() } }
            )
            guard case let .unverifiedAfterReplacement(directory, issue) = outcome else {
                Issue.record("A changed displaced inode must not be confirmed"); return
            }
            #expect(issue == .oldBytes)
            #expect(try Data(contentsOf: directory.appending(path: "contents")) == expectedDisplaced)
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}改稿".utf8))
        }
    }

    @Test func tornReadDuringFinalOriginalReadIsRetriedAndRejected() async throws {
        try await withOriginal { url, _ in
            let originalBytes = Data(String(repeating: "a", count: 70_000).utf8)
            try originalBytes.write(to: url)
            let baseline = try await SelectedTextFile.read(from: url)
            var before = stat()
            try #require(lstat(url.path, &before) == 0)
            var mutated = false
            let replacement = Data([0x62]) + originalBytes.dropFirst()

            let outcome = try OriginalFileWriter.save(
                source: "変更", baseline: baseline, at: url,
                beforeFinalCheck: {},
                afterReplacement: { Issue.record("A torn external edit must not be replaced") },
                afterFinalOriginalChunkRead: {
                    guard !mutated else { return }
                    mutated = true
                    let fd = open(url.path, O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
                    try #require(fd >= 0)
                    defer { _ = close(fd) }
                    let value: UInt8 = 0x62
                    let written = Swift.withUnsafeBytes(of: value) { pwrite(fd, $0.baseAddress, 1, 0) }
                    try #require(written == 1)
                    let times = [before.st_atimespec, before.st_mtimespec]
                    try #require(times.withUnsafeBufferPointer { futimens(fd, $0.baseAddress) } == 0)
                }
            )
            guard case .conflict = outcome else {
                Issue.record("A read torn by an external edit must be a conflict"); return
            }
            #expect(mutated)
            #expect(try Data(contentsOf: url) == replacement)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func hardLinkAddedDuringFinalOriginalReadRetriesAndSaves() async throws {
        try await withOriginal { url, baseline in
            let root = url.deletingLastPathComponent().appending(path: "Recovery", directoryHint: .isDirectory)
            let lease = try DraftRecoveryStore.claimApplicationSession(in: root)
            defer { withExtendedLifetime(lease) {} }
            let mirror = url.deletingLastPathComponent().appending(path: "sync-mirror.md")
            var added = false
            let outcome = try OriginalFileWriter.save(
                source: "改稿", baseline: baseline, at: url, stagingRoot: root,
                beforeFinalCheck: {}, afterReplacement: {},
                afterFinalOriginalChunkRead: {
                    guard !added else { return }
                    added = true
                    try FileManager.default.linkItem(at: url, to: mirror)
                }
            )
            guard case let .saved(saved) = outcome else {
                Issue.record("A metadata-only link added during read must retry and save"); return
            }
            #expect(added)
            #expect(saved.source == "改稿")
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}改稿".utf8))
            #expect(try Data(contentsOf: mirror) == baseline.originalBytes)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["application.lock"])
        }
    }

    @Test func unobservedParentRejectsRecreatedInodeWithSameBytes() async throws {
        try await withOriginal { originalURL, _ in
            let root = originalURL.deletingLastPathComponent()
            let folder = root.appending(path: "selected-\(UUID().uuidString)", directoryHint: .isDirectory)
            let moved = root.appending(path: "moved-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let url = folder.appending(path: "original.md")
            let original = Data("\u{FEFF}原稿\r\n".utf8)
            try original.write(to: url)
            let baseline = try await SelectedTextFile.read(from: url)
            try #require(baseline.selectedParentVersion == nil)

            try FileManager.default.moveItem(at: folder, to: moved)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try original.write(to: url)
            let replacement = try await SelectedTextFile.read(from: url)
            try #require(!replacement.version.identifiesSameObject(as: baseline.version))

            let outcome = try await OriginalFileWriter.save(source: "置換後", baseline: baseline, at: url)
            guard case .conflict = outcome else {
                Issue.record("An unobserved parent must not allow a new inode to be overwritten"); return
            }
            #expect(try Data(contentsOf: url) == original)
            #expect(try Data(contentsOf: moved.appending(path: "original.md")) == original)
        }
    }

    @Test func executableQuarantineOverLimitFailsClosed() async throws {
        try await withOriginal { url, _ in
            try #require(chmod(url.path, 0o700) == 0)
            let quarantine = Data(repeating: 0x41, count: 4 * 1024 + 1)
            let status = quarantine.withUnsafeBytes {
                setxattr(url.path, Self.quarantineName, $0.baseAddress, $0.count, 0, XATTR_CREATE)
            }
            try #require(status == 0)
            let original = try Data(contentsOf: url)
            let baseline = try await SelectedTextFile.read(from: url)
            await #expect(throws: OriginalFileWriter.SaveError.unsupportedMetadata(.quarantine)) {
                try await OriginalFileWriter.save(source: "変更", baseline: baseline, at: url)
            }
            #expect(try Data(contentsOf: url) == original)
            #expect(getxattr(url.path, Self.quarantineName, nil, 0, 0, 0) == quarantine.count)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func executableWithLargeXattrListNeverSilentlyLosesQuarantine() async throws {
        try await withOriginal { url, _ in
            try #require(chmod(url.path, 0o700) == 0)
            let originalQuarantine = Self.fixtureQuarantine
            let quarantineStatus = originalQuarantine.withUnsafeBytes {
                setxattr(url.path, Self.quarantineName, $0.baseAddress, $0.count, 0, XATTR_CREATE)
            }
            try #require(quarantineStatus == 0)
            for index in 0..<170 {
                let name = "com.example." + String(format: "%08d", index) + String(repeating: "a", count: 90)
                let value: UInt8 = UInt8(truncatingIfNeeded: index)
                let status = Swift.withUnsafeBytes(of: value) {
                    setxattr(url.path, name, $0.baseAddress, 1, 0, 0)
                }
                try #require(status == 0)
            }
            let original = try Data(contentsOf: url)
            let baseline = try await SelectedTextFile.read(from: url)
            do {
                let outcome = try await OriginalFileWriter.save(source: "変更", baseline: baseline, at: url)
                guard case .saved = outcome else {
                    Issue.record("Expected either a clone-backed save or a quarantine error"); return
                }
                #expect(try Self.quarantine(at: url) == originalQuarantine)
            } catch let error as OriginalFileWriter.SaveError {
                #expect(error == .unsupportedMetadata(.quarantine))
                #expect(try Data(contentsOf: url) == original)
                #expect(try Self.quarantine(at: url) == originalQuarantine)
            } catch {
                Issue.record("Unexpected xattr failure: \(error)")
            }
        }
    }

    enum PostVerificationChange: CaseIterable {
        case executable, writable, normalized, acl
    }

    @Test(arguments: PostVerificationChange.allCases)
    func permissionsAndACLChangedDuringVerificationAreRechecked(change: PostVerificationChange) async throws {
        try await withOriginal { url, baseline in
            var changed = false
            let outcome = try OriginalFileWriter.save(
                source: "改稿", baseline: baseline, at: url,
                beforeFinalCheck: {}, afterReplacement: {},
                duringVerification: {
                    guard !changed else { return }
                    changed = true
                    switch change {
                    case .executable:
                        try #require(chmod(url.path, 0o700) == 0)
                    case .writable:
                        try #require(chmod(url.path, 0o666) == 0)
                    case .normalized:
                        try #require(chmod(url.path, 0o644) == 0)
                    case .acl:
                        try Self.setACL(["allow:readattr"], at: url)
                    }
                }
            )
            if change == .normalized {
                guard case let .saved(saved) = outcome else {
                    Issue.record("0o644 normalization must remain accepted"); return
                }
                #expect(saved.source == "改稿")
                var final = stat()
                try #require(lstat(url.path, &final) == 0)
                #expect(final.st_mode & 0o777 == 0o644)
            } else {
                guard case let .unverifiedAfterReplacement(directory, issue) = outcome else {
                    Issue.record("A permission change during verification must not be confirmed"); return
                }
                #expect(issue == (change == .acl ? .newACL : .newPermissions))
                #expect(try Data(contentsOf: directory.appending(path: "contents")) == baseline.originalBytes)
                #expect(try Data(contentsOf: url) == Data("\u{FEFF}改稿".utf8))
            }
        }
    }

    @Test func preservesLargeResourceForkThroughClone() async throws {
        try await withOriginal { url, _ in
            var resourceFork = Data(repeating: 0xAB, count: 1024 * 1024 + 1)
            resourceFork[0] = 1
            resourceFork[resourceFork.count - 1] = 2
            let status = resourceFork.withUnsafeBytes {
                setxattr(url.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, XATTR_CREATE)
            }
            try #require(status == 0)
            let baseline = try await SelectedTextFile.read(from: url)
            let outcome = try await OriginalFileWriter.save(
                source: "リソースフォーク付き", baseline: baseline, at: url
            )
            guard case .saved = outcome else {
                Issue.record("A large resource fork must survive the save"); return
            }
            var actual = Data(count: resourceFork.count)
            let count = actual.withUnsafeMutableBytes {
                getxattr(url.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0)
            }
            #expect(count == resourceFork.count)
            #expect(actual == resourceFork)
        }
    }

    @Test(arguments: [false, true])
    func displacedChangeAfterItsReadbackIsDetected(restoreModificationTime: Bool) async throws {
        try await withOriginal { url, baseline in
            var mutated = baseline.originalBytes
            mutated[0] ^= 0x01
            var changed = false
            let outcome = try OriginalFileWriter.save(
                source: "改稿", baseline: baseline, at: url,
                beforeFinalCheck: {}, afterReplacement: {},
                afterPublishedRead: {
                    guard !changed else { return }
                    changed = true
                    let stage = try Self.stagedOriginal(nextTo: url)
                    try Self.overwriteByte(
                        at: stage, offset: 0, with: mutated[0],
                        restoreModificationTime: restoreModificationTime
                    )
                }
            )
            guard case let .unverifiedAfterReplacement(directory, issue) = outcome else {
                Issue.record("A displaced change after its readback must not be confirmed"); return
            }
            #expect(changed)
            #expect(issue == .oldBytes)
            #expect(try Data(contentsOf: directory.appending(path: "contents")) == mutated)
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}改稿".utf8))
        }
    }

    @Test func displacedMetadataChangeAfterItsReadbackRetriesAndSaves() async throws {
        try await withOriginal { url, baseline in
            let alias = url.deletingLastPathComponent().appending(path: "old-alias.md")
            var changed = false
            let outcome = try OriginalFileWriter.save(
                source: "改稿", baseline: baseline, at: url,
                beforeFinalCheck: {}, afterReplacement: {},
                afterPublishedRead: {
                    guard !changed else { return }
                    changed = true
                    let stage = try Self.stagedOriginal(nextTo: url)
                    try FileManager.default.linkItem(at: stage, to: alias)
                }
            )
            guard case .saved = outcome else {
                Issue.record("A metadata-only displaced change must retry and save"); return
            }
            #expect(changed)
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}改稿".utf8))
            #expect(try Data(contentsOf: alias) == baseline.originalBytes)
        }
    }

    @Test func publishedBytesChangedAfterReadbackAreUnverified() async throws {
        try await withOriginal { url, baseline in
            var changed = false
            let outcome = try OriginalFileWriter.save(
                source: "ZZ", baseline: baseline, at: url,
                beforeFinalCheck: {}, afterReplacement: {},
                afterPublishedRead: {
                    guard !changed else { return }
                    changed = true
                    try Self.overwriteByte(
                        at: url, offset: 4, with: 0x59, restoreModificationTime: true
                    )
                }
            )
            guard case let .unverifiedAfterReplacement(_, issue) = outcome else {
                Issue.record("A changed published byte after readback must not be confirmed"); return
            }
            #expect(changed)
            #expect(issue == .newBytes)
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}ZY".utf8))
        }
    }

    enum PostReadbackChange: CaseIterable {
        case hardLink, normalized
    }

    @Test(arguments: PostReadbackChange.allCases)
    func metadataChangeAfterPublishedReadbackRetriesAndSaves(change: PostReadbackChange) async throws {
        try await withOriginal { url, baseline in
            let mirror = url.deletingLastPathComponent().appending(path: "post-read-mirror.md")
            var changed = false
            let outcome = try OriginalFileWriter.save(
                source: "ZZ", baseline: baseline, at: url,
                beforeFinalCheck: {}, afterReplacement: {},
                afterPublishedRead: {
                    guard !changed else { return }
                    changed = true
                    switch change {
                    case .hardLink:
                        try FileManager.default.linkItem(at: url, to: mirror)
                    case .normalized:
                        try #require(chmod(url.path, 0o644) == 0)
                    }
                }
            )
            guard case let .saved(saved) = outcome else {
                Issue.record("Metadata-only changes after readback must retry and save"); return
            }
            #expect(changed)
            #expect(saved.originalBytes == Data("\u{FEFF}ZZ".utf8))
            if change == .hardLink {
                #expect(try Data(contentsOf: mirror) == Data("\u{FEFF}ZZ".utf8))
            } else {
                var final = stat()
                try #require(lstat(url.path, &final) == 0)
                #expect(final.st_mode & 0o777 == 0o644)
            }
        }
    }

    @Test func removingStageResourceForkBeforeExchangeIsAConflict() async throws {
        try await withOriginal { url, _ in
            let fork = Data("fork".utf8)
            let status = fork.withUnsafeBytes {
                setxattr(url.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, XATTR_CREATE)
            }
            try #require(status == 0)
            let baseline = try await SelectedTextFile.read(from: url)
            let outcome = try OriginalFileWriter.save(
                source: "改稿", baseline: baseline, at: url,
                beforeFinalCheck: {
                    let stage = try Self.stagedOriginal(nextTo: url)
                    try #require(removexattr(stage.path, "com.apple.ResourceFork", 0) == 0)
                },
                afterReplacement: { Issue.record("A stage without its resource fork must not be exchanged") }
            )
            guard case .conflict = outcome else {
                Issue.record("A missing stage resource fork must be a conflict"); return
            }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(getxattr(url.path, "com.apple.ResourceFork", nil, 0, 0, 0) == fork.count)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func resourceForkAddedWhileSavingIsPickedUpOnRetry() async throws {
        try await withOriginal { url, baseline in
            let fork = Data("late fork".utf8)
            var initial = stat()
            try #require(lstat(url.path, &initial) == 0)
            let times = [initial.st_atimespec, initial.st_mtimespec]
            var checks = 0
            let outcome = try OriginalFileWriter.save(
                source: "改稿", baseline: baseline, at: url,
                beforeFinalCheck: {
                    checks += 1
                    if checks == 1 {
                        let status = fork.withUnsafeBytes {
                            setxattr(url.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, XATTR_CREATE)
                        }
                        try #require(status == 0)
                        // Adding a resource fork updates mtime on APFS; restore it to isolate the retry hook.
                        try #require(times.withUnsafeBufferPointer {
                            utimensat(AT_FDCWD, url.path, $0.baseAddress, 0)
                        } == 0)
                    }
                },
                afterReplacement: {}
            )
            guard case .saved = outcome else {
                Issue.record("A resource fork arriving during staging must be picked up on retry"); return
            }
            #expect(checks == 2)
            var actual = Data(count: fork.count)
            let count = actual.withUnsafeMutableBytes {
                getxattr(url.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0)
            }
            #expect(count == fork.count)
            #expect(actual == fork)
        }
    }

    @Test func movedParentAfterPublishedReadbackIsUnverified() async throws {
        try await withOriginal { url, _ in
            let root = url.deletingLastPathComponent()
            let recovery = root.appending(path: "Recovery", directoryHint: .isDirectory)
            let lease = try DraftRecoveryStore.claimApplicationSession(in: recovery)
            defer { withExtendedLifetime(lease) {} }
            let workspace = root.appending(path: "workspace-\(UUID().uuidString)", directoryHint: .isDirectory)
            let parent = workspace.appending(path: "parent", directoryHint: .isDirectory)
            let movedParent = workspace.appending(path: "moved-parent", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let selected = parent.appending(path: "original.md")
            try Data("\u{FEFF}原稿\r\n".utf8).write(to: selected)
            let baseline = try await SelectedTextFile.readForEditing(from: selected)
            try #require(baseline.selectedParentVersion != nil)
            let external = Data("\u{FEFF}別本文\r\n".utf8)
            var changed = false
            let outcome = try OriginalFileWriter.save(
                source: "改稿", baseline: baseline, at: selected, stagingRoot: recovery,
                beforeFinalCheck: {}, afterReplacement: {},
                afterPublishedRead: {
                    guard !changed else { return }
                    changed = true
                    try FileManager.default.moveItem(at: parent, to: movedParent)
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                    try external.write(to: selected)
                }
            )
            guard case let .unverifiedAfterReplacement(directory, issue) = outcome else {
                Issue.record("A moved parent after readback must not be confirmed"); return
            }
            #expect(changed)
            #expect(issue == .parent)
            #expect(try Data(contentsOf: directory.appending(path: "contents")) == baseline.originalBytes)
            #expect(try Data(contentsOf: selected) == external)
            #expect(try Data(contentsOf: movedParent.appending(path: "original.md")) == Data("\u{FEFF}改稿".utf8))
        }
    }

    @Test(arguments: [false, true])
    func hardLinkOnEveryPostReadVerificationReportsNewRead(executable: Bool) async throws {
        try await withOriginal { url, baseline in
            if executable { try #require(chmod(url.path, 0o700) == 0) }
            let selectedBaseline = try await SelectedTextFile.read(from: url)
            let parent = url.deletingLastPathComponent()
            var checks = 0
            let outcome = try OriginalFileWriter.save(
                source: "ZZ", baseline: selectedBaseline, at: url,
                beforeFinalCheck: {}, afterReplacement: {},
                afterPublishedRead: {
                    checks += 1
                    let link = parent.appending(path: "retry-link-\(checks).md")
                    try FileManager.default.linkItem(at: url, to: link)
                }
            )
            guard case let .unverifiedAfterReplacement(directory, issue) = outcome else {
                Issue.record("Exhausted post-read retries must not be confirmed"); return
            }
            #expect(checks == 4)
            #expect(issue == .newRead)
            #expect(try Data(contentsOf: directory.appending(path: "contents")) == selectedBaseline.originalBytes)
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}ZZ".utf8))
        }
    }

    private static func overwriteByte(
        at url: URL, offset: off_t, with value: UInt8, restoreModificationTime: Bool
    ) throws {
        let fd = open(url.path, O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        try #require(fd >= 0)
        defer { _ = close(fd) }
        var before = stat()
        try #require(fstat(fd, &before) == 0)
        let written = Swift.withUnsafeBytes(of: value) { pwrite(fd, $0.baseAddress, 1, offset) }
        try #require(written == 1)
        if restoreModificationTime {
            let times = [before.st_atimespec, before.st_mtimespec]
            try #require(times.withUnsafeBufferPointer { futimens(fd, $0.baseAddress) } == 0)
        }
    }

    private static func setACL(_ entries: [String], at url: URL) throws {
        // Built-in everyone group; independent of the local account name.
        let rules = entries.map { "group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:::\($0)\n" }.joined()
        let acl = try #require(acl_from_text("!#acl 1\n" + rules))
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        let result = acl_set_file(url.path, ACL_TYPE_EXTENDED, acl)
        try #require(result == 0)
    }

    private static func observedACL(at url: URL) throws -> String {
        let acl = try #require(acl_get_file(url.path, ACL_TYPE_EXTENDED))
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        let serialized = try #require(acl_to_text(acl, nil))
        defer { _ = acl_free(serialized) }
        return String(cString: serialized)
    }

    private static func stagedOriginal(nextTo url: URL) throws -> URL {
        let entries = try names(nextTo: url).filter { $0.hasPrefix(".hazakura-save-") }
        try #require(entries.count == 1)
        return url.deletingLastPathComponent().appendingPathComponent(entries[0], isDirectory: true)
            .appendingPathComponent("contents")
    }

    private static let finderTagsName = "com.apple.metadata:_kMDItemUserTags"
    private static let finderInfoName = "com.apple.FinderInfo"
    private static let quarantineName = "com.apple.quarantine"
    private static let fixtureQuarantine = Data("0081;65f1c300;HazakuraTest;".utf8)

    private static func attachFixtureQuarantine(to url: URL) throws {
        let status = fixtureQuarantine.withUnsafeBytes {
            setxattr(url.path, quarantineName, $0.baseAddress, $0.count, 0, XATTR_CREATE | XATTR_NOFOLLOW)
        }
        try #require(status == 0)
        try #require(try quarantine(at: url) == fixtureQuarantine)
    }

    private static func quarantine(at url: URL) throws -> Data? {
        var data = Data(count: 256)
        let (size, error) = data.withUnsafeMutableBytes {
            let size = getxattr(url.path, quarantineName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
            return (size, errno)
        }
        if size == -1, error == ENOATTR { return nil }
        try #require(size >= 0 && size <= data.count)
        return data.prefix(size)
    }

    private static func setFinderInfo(_ data: Data, at url: URL) throws {
        let status = data.withUnsafeBytes { setxattr(url.path, finderInfoName, $0.baseAddress, $0.count, 0, 0) }
        try #require(status == 0)
    }

    private static func finderInfo(at url: URL) throws -> Data {
        var data = Data(count: 32)
        let size = data.withUnsafeMutableBytes { getxattr(url.path, finderInfoName, $0.baseAddress, $0.count, 0, 0) }
        try #require(size == data.count)
        return data
    }

    private static func setFinderTags(_ data: Data, at url: URL) throws {
        let status = data.withUnsafeBytes { setxattr(url.path, finderTagsName, $0.baseAddress, $0.count, 0, 0) }
        try #require(status == 0)
    }

    private static func finderTags(at url: URL, count: Int) throws -> Data {
        var data = Data(count: count)
        let size = data.withUnsafeMutableBytes { getxattr(url.path, finderTagsName, $0.baseAddress, $0.count, 0, 0) }
        try #require(size == count)
        return data
    }

    private static func directoryVersion(at url: URL) throws -> SelectedTextFile.Version {
        var info = stat()
        try #require(lstat(url.path, &info) == 0)
        try #require(info.st_mode & S_IFMT == S_IFDIR)
        return .init(info)
    }

    private static func names(nextTo url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
    }

    private func withOriginal(_ run: (URL, SelectedTextFile) async throws -> Void) async throws {
        let resolvedPath = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let path = try #require(resolvedPath)
        defer { free(path) }
        let root = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            .appendingPathComponent("next-original-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("original.md")
        try Data("\u{FEFF}原稿\r\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        try await run(url, SelectedTextFile.read(from: url))
    }
}
