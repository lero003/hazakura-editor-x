import Darwin
import Foundation

/// Replaces one explicitly selected original. The caller owns any security scope
/// and must protect the exact draft in recovery before invoking this writer.
package enum OriginalFileWriter {
    package enum Outcome: Sendable {
        case unchanged(SelectedTextFile), conflict
        case saved(SelectedTextFile)
        // A location hint, not a claim that the displaced version is still present.
        case unverifiedAfterReplacement(retainedDirectory: URL, issue: VerificationIssue)
    }

    /// S08 identifies a check only. Do not include paths, attribute names or values.
    /// "old" is the displaced file and "new" is the published manuscript.
    package enum VerificationIssue: String, Sendable {
        case cancelled, observation, stageSync, parentSync, parent, stageDirectory
        case oldStat, newStat, oldIdentity, newIdentity, oldBirth, newBirth, oldMtime, newMtime
        case oldPermissions, newPermissions, oldSize, newSize, oldName, newName
        case oldRead, newRead, oldBytes, newBytes, encoding
        case oldAttributes, newAttributes, oldQuarantine, newQuarantine, oldProvenance, newProvenance
        case oldACL, newACL, oldFinder, newFinder, oldExtra, newExtra
    }

    /// Identifies the before and after history keys of a verified replacement, without granting file access.
    package struct HistoryTransition: Sendable {
        package let previous: SavedVersionHistory.DocumentKey
        package let current: SavedVersionHistory.DocumentKey

        fileprivate init(previous: SavedVersionHistory.DocumentKey, current: SavedVersionHistory.DocumentKey) {
            self.previous = previous
            self.current = current
        }
    }

    /// Only this writer can attach an outcome to the attempt it actually used.
    package struct Receipt: Sendable {
        package let attemptID: UUID
        package let outcome: Outcome
        package let historyTransition: HistoryTransition?

        fileprivate init(attemptID: UUID, outcome: Outcome, historyTransition: HistoryTransition?) {
            self.attemptID = attemptID
            self.outcome = outcome
            self.historyTransition = historyTransition
        }
    }

    package enum MetadataIssue: String, Sendable {
        case ownership, flags, links, clone, acl, attributes, changing, quarantine, permissions
    }

    package enum SaveError: Error, Equatable {
        case coordinationFailed, accessDenied, replacementFailed
        case unsupportedMetadata(MetadataIssue)
        /// `EACCES` or `EPERM` from opening the parent or creating the private stage there.
        case parentAccessDenied
        /// `EACCES` or `EPERM` from the selected leaf's initial `fstatat` or `openat`.
        case selectionAccessDenied
        /// The initial non-materializing lookup could not access local contents.
        /// This does not prove the cause was a cloud provider.
        case materializationUnavailable
    }

    private typealias Copy = SelectedTextCopyWriter
    private static let stageLeaf = "contents"

    private static let stagePrefix = ".hazakura-save-"

    private static let stageNameAttribute = "dev.hazakura.editor-x.original-name"

    package struct RetainedStage: Sendable {
        package let contents: URL
        package let originalName: String?
    }

    /// Called once with the application lock held. Only report a regular
    /// contents file. It may be either side of an interrupted exchange.
    static func inspectStages(in root: URL, descriptor: Int32) -> [RetainedStage] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        return names.sorted().compactMap { name in
            guard name.hasPrefix(stagePrefix), UUID(uuidString: String(name.dropFirst(stagePrefix.count))) != nil else {
                return nil
            }
            // rmdir is atomic and refuses files, symlinks and nonempty directories.
            if unlinkat(descriptor, name, AT_REMOVEDIR) == 0 { return nil }
            let fd = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { _ = close(fd) }
            var file = stat()
            guard fstatat(fd, stageLeaf, &file, AT_SYMLINK_NOFOLLOW) == 0,
                  file.st_mode & S_IFMT == S_IFREG else { return nil }
            let bytes = try? readAttribute(stageNameAttribute, from: fd, limit: 1024)
            let hint = bytes.flatMap { String(data: $0, encoding: .utf8) }.flatMap { value -> String? in
                guard !value.isEmpty, !value.contains("/"),
                      !value.unicodeScalars.contains(where: {
                          $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0)
                      }) else { return nil }
                return value
            }
            return RetainedStage(contents: root.appending(path: name).appending(path: stageLeaf), originalName: hint)
        }
    }

    @concurrent
    package static func save(_ attempt: ScratchTabs.OriginalSaveAttempt, at url: URL, stagingRoot: URL? = nil) async throws -> Receipt {
        try save(attempt, at: url, stagingRoot: stagingRoot, afterReplacement: {}, syncAfterReplacement: syncReplacementDirectory)
    }

    // Per-attempt test seam; production and tests share receipt construction.
    package static func save(
        _ attempt: ScratchTabs.OriginalSaveAttempt, at url: URL, stagingRoot: URL? = nil,
        afterReplacement: () throws -> Void, syncAfterReplacement: (Int32) throws -> Void
    ) throws -> Receipt {
        let outcome = try save(source: attempt.source, baseline: attempt.baseline, at: url, stagingRoot: stagingRoot,
                               beforeFinalCheck: {}, afterReplacement: afterReplacement,
                               syncAfterReplacement: syncAfterReplacement)
        let historyTransition: HistoryTransition?
        if case let .saved(file) = outcome,
           let previous = try? SavedVersionHistory.DocumentKey(exactFileURL: url, version: attempt.baseline.version),
           let current = try? SavedVersionHistory.DocumentKey(exactFileURL: url, version: file.version),
           previous != current {
            historyTransition = HistoryTransition(previous: previous, current: current)
        } else {
            historyTransition = nil
        }
        return Receipt(attemptID: attempt.id, outcome: outcome, historyTransition: historyTransition)
    }

    @concurrent
    static func save(source: String, baseline: SelectedTextFile, at url: URL) async throws -> Outcome {
        try save(source: source, baseline: baseline, at: url, beforeFinalCheck: {}, afterReplacement: {})
    }

    // Synchronous seams for testing the pre/post-commit outcomes with real files.
    static func save(
        source: String, baseline: SelectedTextFile, at url: URL, stagingRoot: URL? = nil,
        beforeFinalCheck: () throws -> Void, afterReplacement: () throws -> Void,
        syncAfterReplacement: (Int32) throws -> Void = syncReplacementDirectory,
        duringVerification: () throws -> Void = {},
        afterFinalOriginalChunkRead: (() throws -> Void)? = nil,
        afterPublishedRead: (() throws -> Void)? = nil
    ) throws -> Outcome {
        var activeStagingRoot = stagingRoot
        var retriedWithSibling = false
        var metadataRetries = 0
        while true {
            do {
                return try coordinatedSave(
                    source: source, baseline: baseline, at: url, stagingRoot: activeStagingRoot,
                    allowUserAttributeRetry: metadataRetries == 0,
                    beforeFinalCheck: beforeFinalCheck, afterReplacement: afterReplacement,
                    syncAfterReplacement: syncAfterReplacement, duringVerification: duringVerification,
                    afterFinalOriginalChunkRead: afterFinalOriginalChunkRead,
                    afterPublishedRead: afterPublishedRead
                )
            } catch is RetryWithSiblingStage {
                // Only a pre-exchange fallback escapes publish. Reopen and reverify
                // the original baseline bytes using a sibling stage next to the original.
                guard !retriedWithSibling, activeStagingRoot != nil else { throw SaveError.replacementFailed }
                retriedWithSibling = true
                activeStagingRoot = nil
                try Task.checkCancellation()
            } catch is AttributeSnapshotChanged {
                // Only a pre-exchange failure escapes publish. Reopen and compare
                // the original baseline bytes again, without reusing a partial snapshot.
                guard metadataRetries < 2 else { throw SaveError.unsupportedMetadata(.changing) }
                metadataRetries += 1
                try Task.checkCancellation()
            }
        }
    }

    struct AttributeSnapshotChanged: Error {}
    private struct RetryWithSiblingStage: Error {}

    private static func coordinatedSave(
        source: String, baseline: SelectedTextFile, at url: URL, stagingRoot: URL?,
        allowUserAttributeRetry: Bool,
        beforeFinalCheck: () throws -> Void, afterReplacement: () throws -> Void,
        syncAfterReplacement: (Int32) throws -> Void, duringVerification: () throws -> Void,
        afterFinalOriginalChunkRead: (() throws -> Void)?,
        afterPublishedRead: (() throws -> Void)?
    ) throws -> Outcome {
        try Task.checkCancellation()
        let destination = try validatedDestination(url)
        let proposed = try Copy.encode(source, encoding: baseline.format.encoding)
        // Keep descriptors pinned through coordination, and close them even if policy restoration fails.
        var parent: Int32 = -1
        var original: Int32 = -1
        defer {
            if original >= 0 { _ = close(original) }
            if parent >= 0 { _ = close(parent) }
        }
        // Reject missing, redirected, remote and dataless selections before
        // asking Foundation to coordinate any access to the selected name.
        let observed: (parent: stat, original: SelectedTextFile.Version)? = try withNonMaterializingPreflight {
            parent = try Copy.openParent(destination.parentPath, classifyOpenFailure: initialParentAccessError)
            let parentInfo = try Copy.trustedParentInfo(parent, createsPrivateDirectory: true)
            guard destination.leaf.utf8.elementsEqual(baseline.name.utf8) else { return nil }
            if let selectedParent = baseline.selectedParentVersion {
                guard selectedParent.identifiesSameObject(as: .init(parentInfo)) else { return nil }
            }
            guard parentInfo.st_flags & UInt32(SF_DATALESS) == 0 else { throw SaveError.materializationUnavailable }
            original = try openInitialOriginal(destination.leaf, in: parent)
            let opened = try info(original)
            var volume = statfs()
            guard fstatfs(original, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  volume.f_flags & UInt32(MNT_UNION | MNT_IGNORE_OWNERSHIP) == 0,
                  opened.st_dev == parentInfo.st_dev else { throw SaveError.accessDenied }
            guard opened.st_mode & S_IFMT == S_IFREG else { return nil }
            guard opened.st_flags & UInt32(SF_DATALESS) == 0 else { throw SaveError.materializationUnavailable }
            let version = SelectedTextFile.Version(opened)
            // Cloud sync may update timestamps, birthtime, or recreate the file with a
            // new inode while keeping the exact same bytes at the same folder and name.
            // A recreated inode is trusted only when the observed parent still matches.
            // The full baseline bytes are checked again before staging.
            let sameObject = version.identifiesSameObject(as: baseline.version)
            guard (sameObject || baseline.selectedParentVersion != nil),
                  version.byteCount == baseline.originalBytes.count,
                  try matchesInitialOriginal(version, name: destination.leaf, in: parent) else { return nil }
            return (parentInfo, version)
        }
        guard let observed else { return .conflict }
        let parentInfo = observed.parent
        try Task.checkCancellation()
        var error: NSError?
        var result: Result<Outcome, any Error>?
        // This is a content update of the same document, even though it renames
        // a stage to publish it. .forReplacing signals deletion to presenters.
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: &error) { coordinated in
            result = Result {
                guard let location = try? validatedDestination(coordinated),
                      location.parentPath.utf8.elementsEqual(destination.parentPath.utf8),
                      location.leaf.utf8.elementsEqual(destination.leaf.utf8),
                      try matchesParent(parentInfo, at: location.parentPath) else { return .conflict }
                return try replace(baseline, observedVersion: observed.original, with: proposed, at: coordinated, destination: location, stagingRoot: stagingRoot,
                                   allowUserAttributeRetry: allowUserAttributeRetry,
                                   parent: parent, parentInfo: parentInfo, original: original,
                                   beforeFinalCheck: beforeFinalCheck, afterReplacement: afterReplacement,
                                   syncAfterReplacement: syncAfterReplacement, duringVerification: duringVerification,
                                   afterFinalOriginalChunkRead: afterFinalOriginalChunkRead,
                                   afterPublishedRead: afterPublishedRead)
            }
        }
        guard let result else { throw SaveError.coordinationFailed }
        return try result.get()
    }

    /// Synchronous so the temporary thread policy never crosses an await or enters coordination.
    static func withNonMaterializingPreflight<Result>(_ body: () throws -> Result) throws -> Result {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(type, scope)
        guard previous >= 0 else { throw SaveError.accessDenied }
        if previous == IOPOL_MATERIALIZE_DATALESS_FILES_OFF { return try body() }
        guard setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            throw SaveError.accessDenied
        }
        let result = Swift.Result(catching: body)
        guard setiopolicy_np(type, scope, previous) == 0 else { throw SaveError.accessDenied }
        return try result.get()
    }

    private static func validatedDestination(_ url: URL) throws -> Copy.Destination {
        if let authority = url.host(percentEncoded: true), !authority.isEmpty,
           url.host(percentEncoded: false)?.lowercased() != "localhost" { throw Copy.WriteError.invalidLocation }
        return try Copy.Destination(url)
    }

    private static func replace(
        _ baseline: SelectedTextFile, observedVersion: SelectedTextFile.Version, with proposed: Data, at url: URL, destination: Copy.Destination, stagingRoot: URL?,
        allowUserAttributeRetry: Bool,
        parent: Int32, parentInfo: stat, original: Int32,
        beforeFinalCheck: () throws -> Void, afterReplacement: () throws -> Void,
        syncAfterReplacement: (Int32) throws -> Void, duringVerification: () throws -> Void,
        afterFinalOriginalChunkRead: (() throws -> Void)?,
        afterPublishedRead: (() throws -> Void)?
    ) throws -> Outcome {
        do {
            var before = try info(original)
            let versionBeforeRead = SelectedTextFile.Version(before)
            guard matchesContent(versionBeforeRead, name: destination.leaf, in: parent),
                  versionBeforeRead.matchesPinnedContent(of: observedVersion) else { return .conflict }
            let (bytes, version) = try read(original, before: before)
            guard version.matchesPinnedContent(of: observedVersion), bytes == baseline.originalBytes,
                  matchesContent(version, name: destination.leaf, in: parent) else { return .conflict }
            let afterRead = try info(original)
            guard SelectedTextFile.Version(afterRead).matchesPinnedContent(of: version) else { return .conflict }
            before = afterRead
            if proposed == bytes {
                // Sync may have updated timestamps or recreated the inode with identical bytes.
                // Keep the version we actually verified for future saves and workspace restoration.
                return .unchanged(SelectedTextFile(name: destination.leaf, source: baseline.source,
                                                   format: baseline.format, originalBytes: bytes, version: version,
                                                   selectedParentVersion: .init(parentInfo)))
            }
            try requireWritable(destination.leaf, in: parent)
            let metadata = try supportedAttributes(
                original, before, strictQuarantine: before.st_mode & 0o111 != 0
            )
            guard before.st_dev == parentInfo.st_dev else { throw SaveError.accessDenied }
            return try publish(proposed, baseline: baseline, original: original, before: before, at: url,
                               destination: destination, parent: parent, parentInfo: parentInfo, attributes: metadata, stagingRoot: stagingRoot,
                               allowUserAttributeRetry: allowUserAttributeRetry,
                               beforeFinalCheck: beforeFinalCheck, afterReplacement: afterReplacement,
                               syncAfterReplacement: syncAfterReplacement, duringVerification: duringVerification,
                               afterFinalOriginalChunkRead: afterFinalOriginalChunkRead,
                               afterPublishedRead: afterPublishedRead)
        } catch SelectedTextFile.ReadError.changedWhileReading {
            return .conflict
        }
    }

    private static func publish(
        _ proposed: Data, baseline: SelectedTextFile, original: Int32, before: stat,
        at url: URL, destination: Copy.Destination, parent: Int32, parentInfo: stat, attributes: SupportedAttributes, stagingRoot: URL?,
        allowUserAttributeRetry: Bool,
        beforeFinalCheck: () throws -> Void, afterReplacement: () throws -> Void,
        syncAfterReplacement: (Int32) throws -> Void, duringVerification: () throws -> Void,
        afterFinalOriginalChunkRead: (() throws -> Void)?,
        afterPublishedRead: (() throws -> Void)?
    ) throws -> Outcome {
        let isExecutable = before.st_mode & 0o111 != 0
        // Prefer a private recovery stage. Across the sandbox boundary macOS
        // refuses to swap a multiply linked file and can restamp an executable.
        // In these cases use the same sibling stage as for external volumes.
        var root = parent
        var rootURL = url.deletingLastPathComponent()
        if let stagingRoot {
            let fd = try Copy.openParent(stagingRoot.path)
            defer { if root != fd { _ = close(fd) } }
            let metadata = try Copy.trustedParentInfo(fd, createsPrivateDirectory: true)
            if metadata.st_dev == parentInfo.st_dev {
                try requirePrivateDirectory(fd, metadata, on: parentInfo.st_dev)
                if before.st_nlink == 1, !isExecutable {
                    root = fd
                    rootURL = stagingRoot
                }
            }
        }
        defer { if root != parent { _ = close(root) } }
        let rootInfo = try info(root)
        func stageRootIsCurrent() throws -> Bool {
            if root == parent { return true }
            try requirePrivateDirectory(root, try info(root), on: parentInfo.st_dev)
            return try matchesParent(rootInfo, at: rootURL.path)
        }
        let stageDirectory = stagePrefix + UUID().uuidString
        guard mkdirat(root, stageDirectory, 0o700) == 0 else {
            throw root == parent && isPermissionDenial(errno) ? SaveError.parentAccessDenied : SaveError.accessDenied
        }
        let directory = openat(root, stageDirectory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard directory >= 0 else { throw SaveError.accessDenied }
        defer { _ = close(directory) }
        let directoryInfo = try info(directory)
        var mayRemoveDirectory = true
        defer {
            if mayRemoveDirectory, identifies(directoryInfo, name: stageDirectory, in: root) {
                _ = unlinkat(root, stageDirectory, AT_REMOVEDIR)
            }
        }
        try requirePrivateDirectory(directory, directoryInfo, on: parentInfo.st_dev)
        if root != parent {
            // A display hint on the private directory only, never an attribute
            // of either manuscript. An unsupported hint must not prevent saving.
            try? writeAttribute(Data(destination.leaf.utf8), named: stageNameAttribute, to: directory)
        }
        // Let the filesystem carry user and origin attributes to a separate inode when
        // supported. The ordinary staging path remains available on providers without cloning.
        var cloned = false
        if attributes.hasCloneableMetadata {
            cloned = fclonefileat(original, directory, stageLeaf, UInt32(CLONE_NOFOLLOW_ANY)) == 0
            // A provider may deny cloning even when it permits creating a new file.
            if !cloned, errno == EEXIST { throw SaveError.unsupportedMetadata(.clone) }
        }
        let creation = cloned ? 0 : O_CREAT | O_EXCL
        let stage = openat(directory, stageLeaf, O_RDWR | creation | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard stage >= 0 else { throw SaveError.accessDenied }
        defer { _ = close(stage) }
        let created = try info(stage)
        var removableDisplacedVersion: SelectedTextFile.Version?
        var exchanged = false
        defer {
            if !exchanged, identifies(created, name: stageLeaf, in: directory) {
                _ = unlinkat(directory, stageLeaf, 0)
            } else if let removableDisplacedVersion,
                      matchesContent(removableDisplacedVersion, name: stageLeaf, in: directory) {
                _ = unlinkat(directory, stageLeaf, 0)
                mayRemoveDirectory = true // rmdir only succeeds if still empty.
            }
        }
        let initialAttributes = try supportedAttributes(stage, created, strictQuarantine: isExecutable)
        guard initialAttributes.acl == nil || (cloned && initialAttributes.acl == attributes.acl) else {
            throw SaveError.unsupportedMetadata(.acl)
        }
        // Only executable files strictly require quarantine preservation to avoid
        // bypassing Gatekeeper. For non-executable text manuscripts, trust the OS's
        // native sandbox/FileProvider stamp and copy best-effort when unmarked.
        if isExecutable {
            guard canInheritQuarantine(from: attributes.quarantine, onNewFile: initialAttributes.quarantine) else {
                throw SaveError.unsupportedMetadata(.quarantine)
            }
        } else if let originalQuarantine = attributes.quarantine, initialAttributes.quarantine == nil {
            try? writeAttribute(originalQuarantine, named: quarantineName, to: stage)
        }
        guard created.st_dev == before.st_dev, created.st_ino != before.st_ino,
              (cloned || created.st_mode & 0o777 == 0o600),
              identifies(directoryInfo, name: stageDirectory, in: root),
              identifies(created, name: stageLeaf, in: directory) else { throw SaveError.accessDenied }
        if cloned, ftruncate(stage, 0) != 0 { throw SaveError.accessDenied }
        try Copy.writeAll(proposed, to: stage)
        // Best-effort carry-over for user-visible attributes not already cloned.
        // Never let a cloud provider's xattr rejection prevent saving verified text.
        if let finderTags = attributes.finderTags, initialAttributes.finderTags == nil {
            try? writeAttribute(finderTags, named: finderTagsName, to: stage)
        }
        if let finderInfo = attributes.finderInfo, initialAttributes.finderInfo == nil {
            try? writeAttribute(finderInfo, named: finderInfoName, to: stage)
        }
        for (name, value) in attributes.extra where initialAttributes.extra[name] == nil {
            if let key = String(data: name, encoding: .utf8) {
                try? writeAttribute(value, named: key, to: stage)
            }
        }
        if attributes.hasResourceFork {
            guard try attributeExists(resourceForkName, on: stage) else {
                throw SaveError.unsupportedMetadata(.attributes)
            }
        }
        try preservePlainMetadata(before, on: stage)
        if initialAttributes.acl == nil {
            try preserveACL(attributes.acl, from: original, on: stage)
        }
        try Copy.sync(stage)
        try Copy.sync(directory)
        if root != parent { try Copy.sync(root) }
        try Copy.sync(parent)
        let staged = try info(stage)
        let (stagedBytes, stagedVersion) = try read(stage, before: staged)
        guard stagedBytes == proposed, staged.st_uid == before.st_uid, staged.st_gid == before.st_gid,
              staged.st_mode == before.st_mode else { throw SaveError.accessDenied }
        if attributes.acl != nil {
            guard try aclSnapshot(stage) == attributes.acl else { throw SaveError.unsupportedMetadata(.acl) }
        }
        try beforeFinalCheck()
        try requirePrivateDirectory(directory, try info(directory), on: parentInfo.st_dev)
        guard try matchesParent(parentInfo, at: destination.parentPath), try stageRootIsCurrent(),
              identifies(directoryInfo, name: stageDirectory, in: root),
              matchesContent(stagedVersion, name: stageLeaf, in: directory) else { return .conflict }
        let stageLatest = try info(stage)
        guard SelectedTextFile.Version(stageLatest).matchesPinnedContent(of: stagedVersion),
              stageLatest.st_uid == before.st_uid, stageLatest.st_gid == before.st_gid,
              stageLatest.st_mode == before.st_mode,
              try aclSnapshot(stage) == attributes.acl else { return .conflict }
        if attributes.hasResourceFork {
            guard try attributeExists(resourceForkName, on: stage) else { return .conflict }
        }
        if isExecutable {
            let stageQuarantine = try readStrictQuarantine(from: stage)
            guard canInheritQuarantine(from: attributes.quarantine, onNewFile: stageQuarantine) else { return .conflict }
        }
        let latestBeforeRead = try info(original)
        let (latestBytes, latestVersion) = try read(original, before: latestBeforeRead,
                                                    afterChunkRead: afterFinalOriginalChunkRead)
        let versionBeforeStaging = SelectedTextFile.Version(before)
        guard latestVersion.matchesPinnedContent(of: versionBeforeStaging), latestBytes == baseline.originalBytes,
              matchesContent(latestVersion, name: destination.leaf, in: parent) else { return .conflict }
        let latest = try info(original)
        guard SelectedTextFile.Version(latest).matchesPinnedContent(of: latestVersion) else { return .conflict }
        if root != parent, latest.st_nlink > 1 {
            // Sync added a hard link while staging in the private recovery area.
            // Switch to a sibling stage before exchanging so macOS allows RENAME_SWAP.
            throw RetryWithSiblingStage()
        }
        let latestAttributes = try supportedAttributes(original, latest, strictQuarantine: isExecutable)
        guard latest.st_uid == before.st_uid, latest.st_gid == before.st_gid,
              latest.st_mode == before.st_mode, latestAttributes.acl == attributes.acl else {
            throw AttributeSnapshotChanged()
        }
        if isExecutable, latestAttributes.quarantine != attributes.quarantine {
            throw AttributeSnapshotChanged()
        }
        if allowUserAttributeRetry, !latestAttributes.hasSameUserAttributes(as: attributes) {
            // Pick up newly arrived user metadata (e.g. Finder tags) once without
            // blocking the save if an unknown sync client keeps mutating xattrs.
            throw AttributeSnapshotChanged()
        }
        try requireWritable(destination.leaf, in: parent)
        guard matchesContent(stagedVersion, name: stageLeaf, in: directory),
              matchesContent(latestVersion, name: destination.leaf, in: parent) else { return .conflict }
        try Task.checkCancellation()
        // Both names must exist. This operation is atomic, but is not a
        // compare-and-swap on the version: a non-cooperating process can race it.
        guard renameatx_np(directory, stageLeaf, parent, destination.leaf,
                           UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0 else {
            if root != parent { throw RetryWithSiblingStage() }
            throw SaveError.replacementFailed
        }
        exchanged = true
        mayRemoveDirectory = false

        // The exchange is already visible. Attempt both directory syncs on their
        // pinned descriptors before honoring any observation, sync, or cancellation failure.
        let observation = Result { try afterReplacement() }
        let directorySync = Result { try syncAfterReplacement(directory) }
        let parentSync = Result { try syncAfterReplacement(parent) }
        var issue = VerificationIssue.observation
        func revalidatePublishedState(expectedVersion: SelectedTextFile.Version? = nil) throws {
            issue = .newStat
            let current = try info(stage)
            if let mismatch = publishedStatMismatch(current, staged) {
                issue = mismatch
                throw SaveError.replacementFailed
            }
            issue = .newACL
            guard try aclSnapshot(stage) == attributes.acl else {
                throw SaveError.unsupportedMetadata(.acl)
            }
            if isExecutable {
                issue = .newQuarantine
                let publishedQuarantine = try readStrictQuarantine(from: stage)
                guard canInheritQuarantine(from: attributes.quarantine, onNewFile: publishedQuarantine) else {
                    throw SaveError.unsupportedMetadata(.quarantine)
                }
            }
            if let expectedVersion, SelectedTextFile.Version(current) != expectedVersion {
                issue = .newRead
                throw SelectedTextFile.ReadError.changedWhileReading
            }
        }
        func verify() throws -> Outcome {
            try Task.checkCancellation()
            issue = .newStat
            let current = try info(stage)
            issue = .oldStat
            let displaced = try info(original)
            if let mismatch = publishedStatMismatch(current, staged) {
                issue = mismatch
                throw SaveError.replacementFailed
            }
            guard displaced.st_dev == latest.st_dev, displaced.st_ino == latest.st_ino,
                  displaced.st_gen == latest.st_gen else {
                issue = .oldIdentity
                throw SaveError.replacementFailed
            }
            func verifyPublishedLocations(version: SelectedTextFile.Version) throws {
                issue = .parent
                guard try matchesParent(parentInfo, at: destination.parentPath) else { throw SaveError.replacementFailed }
                issue = .stageDirectory
                guard try stageRootIsCurrent(),
                      identifies(directoryInfo, name: stageDirectory, in: root) else { throw SaveError.replacementFailed }
                issue = .oldName
                guard identifies(displaced, name: stageLeaf, in: directory) else { throw SaveError.replacementFailed }
                issue = .newName
                try verifyPublishedName(version, name: destination.leaf, in: parent)
            }
            issue = .observation
            try duringVerification()
            issue = .oldRead
            let (displacedBytes, displacedVersion) = try read(original, before: displaced)
            issue = .oldBytes
            guard displacedBytes == baseline.originalBytes, displacedBytes == latestBytes else {
                throw SaveError.replacementFailed
            }
            issue = .oldName
            guard identifies(displaced, name: stageLeaf, in: directory) else {
                throw SaveError.replacementFailed
            }
            try revalidatePublishedState()
            issue = .newRead
            guard lseek(stage, 0, SEEK_SET) == 0 else { throw SaveError.accessDenied }
            let legacy: SelectedTextFile.LegacyJapaneseEncoding?
            if case let .legacyJapanese(encoding) = baseline.format.encoding { legacy = encoding } else { legacy = nil }
            let saved = try SelectedTextFile.readPinned(stage, name: destination.leaf, before: current,
                                                        legacyEncoding: legacy,
                                                        selectedParentVersion: .init(parentInfo)) { version in
                try verifyPublishedLocations(version: version)
                try revalidatePublishedState(expectedVersion: version)
            }
            issue = .newBytes
            guard saved.originalBytes == proposed else { throw SaveError.replacementFailed }
            issue = .encoding
            guard saved.format.encoding == baseline.format.encoding else { throw SaveError.replacementFailed }
            try afterPublishedRead?()
            try revalidatePublishedState(expectedVersion: saved.version)
            try verifyPublishedLocations(version: saved.version)
            issue = .oldName
            let displacedAfter = try info(original)
            var namedDisplaced = stat()
            guard displacedAfter.st_dev == displaced.st_dev, displacedAfter.st_ino == displaced.st_ino,
                  displacedAfter.st_gen == displaced.st_gen,
                  fstatat(directory, stageLeaf, &namedDisplaced, AT_SYMLINK_NOFOLLOW) == 0,
                  namedDisplaced.st_mode & S_IFMT == S_IFREG,
                  namedDisplaced.st_dev == displaced.st_dev, namedDisplaced.st_ino == displaced.st_ino,
                  namedDisplaced.st_gen == displaced.st_gen else {
                throw SaveError.replacementFailed
            }
            let displacedAfterVersion = SelectedTextFile.Version(displacedAfter)
            let namedDisplacedVersion = SelectedTextFile.Version(namedDisplaced)
            issue = .oldRead
            guard displacedAfterVersion == displacedVersion, namedDisplacedVersion == displacedVersion else {
                throw SelectedTextFile.ReadError.changedWhileReading
            }
            removableDisplacedVersion = displacedVersion
            return .saved(saved)
        }
        do {
            try observation.get()
            issue = .stageSync
            try directorySync.get()
            issue = .parentSync
            try parentSync.get()
            // A sync client can briefly adjust metadata while reading back. Repeat only
            // verification on the pinned descriptors without rewriting.
            var attempts = 0
            while true {
                do {
                    return try verify()
                } catch SelectedTextFile.ReadError.changedWhileReading, is AttributeSnapshotChanged {
                    guard attempts < 3 else { throw SelectedTextFile.ReadError.changedWhileReading }
                    attempts += 1
                    try Task.checkCancellation()
                }
            }
        } catch {
            // Do not reverse a completed exchange or remove a potentially
            // different displaced file. Keep the caller's recovery intact.
            if error is CancellationError { issue = .cancelled }
            if case SaveError.unsupportedMetadata(.acl) = error {
                if issue == .oldAttributes { issue = .oldACL }
                if issue == .newAttributes { issue = .newACL }
            }
            return .unverifiedAfterReplacement(retainedDirectory: rootURL
                .appendingPathComponent(stageDirectory, isDirectory: true), issue: issue)
        }
    }

    private static func syncReplacementDirectory(_ fd: Int32) throws {
        while Darwin.fsync(fd) != 0 {
            if errno != EINTR { throw SaveError.accessDenied }
        }
    }

    static func initialParentAccessError(_ code: Int32) -> SaveError? {
        if code == EDEADLK { return .materializationUnavailable }
        return isPermissionDenial(code) ? .parentAccessDenied : nil
    }

    static func initialSelectionAccessError(_ code: Int32) -> SaveError? {
        if code == EDEADLK { return .materializationUnavailable }
        return isPermissionDenial(code) ? .selectionAccessDenied : nil
    }

    private static func isPermissionDenial(_ code: Int32) -> Bool {
        code == EACCES || code == EPERM
    }

    private static func openInitialOriginal(_ name: String, in directory: Int32) throws -> Int32 {
        var named = stat()
        guard fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw initialSelectionAccessError(errno) ?? SaveError.accessDenied
        }
        guard named.st_mode & S_IFMT == S_IFREG else { throw SaveError.accessDenied }
        guard named.st_flags & UInt32(SF_DATALESS) == 0 else { throw SaveError.materializationUnavailable }
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { throw initialSelectionAccessError(errno) ?? SaveError.accessDenied }
        return fd
    }

    private static func requireWritable(_ name: String, in parent: Int32) throws {
        guard faccessat(parent, name, W_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0 else { throw SaveError.accessDenied }
    }

    private static func info(_ fd: Int32) throws -> stat {
        var value = stat()
        guard fstat(fd, &value) == 0 else { throw SaveError.accessDenied }
        return value
    }

    private static func read(
        _ fd: Int32, before: stat, afterChunkRead: (() throws -> Void)? = nil
    ) throws -> (Data, SelectedTextFile.Version) {
        var candidate = before
        var attempts = 0
        while true {
            guard lseek(fd, 0, SEEK_SET) == 0 else { throw SaveError.accessDenied }
            do {
                return try SelectedFileBytes.readPinned(
                    fd, before: candidate, byteLimit: SelectedTextFile.byteLimit,
                    afterChunkRead: afterChunkRead
                )
            } catch SelectedTextFile.ReadError.changedWhileReading {
                guard attempts < 3 else { throw SelectedTextFile.ReadError.changedWhileReading }
                attempts += 1
                try Task.checkCancellation()
                var current = stat()
                guard fstat(fd, &current) == 0 else { throw SelectedTextFile.ReadError.accessDenied }
                guard SelectedTextFile.Version(current).matchesPinnedContent(of: .init(candidate)) else {
                    throw SelectedTextFile.ReadError.changedWhileReading
                }
                candidate = current
            }
        }
    }

    private static func requirePrivateDirectory(_ fd: Int32, _ info: stat, on device: dev_t) throws {
        guard info.st_dev == device, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700, hasNoACL(fd) else { throw SaveError.accessDenied }
    }

    private static func hasNoACL(_ fd: Int32) -> Bool {
        (try? withExtendedACL(fd) { $0 == nil }) == true
    }

    private static let finderTagsName = "com.apple.metadata:_kMDItemUserTags"
    private static let finderInfoName = "com.apple.FinderInfo"
    private static let provenanceName = "com.apple.provenance"
    private static let quarantineName = "com.apple.quarantine"
    private static let resourceForkName = "com.apple.ResourceFork"
    private static let maclName = "com.apple.macl"
    private static let lastUsedDateName = "com.apple.lastuseddate#PS"
    private static let decmpfsName = "com.apple.decmpfs"

    /// OS-issued stamps and cloud-sync/FileProvider bookkeeping attributes that
    /// the kernel or sync daemons create, update, or remove asynchronously.
    static func isVolatileSystemOrSyncAttribute(_ name: String) -> Bool {
        if name == provenanceName || name == maclName || name == lastUsedDateName || name == decmpfsName {
            return true
        }
        let prefixes = [
            "com.apple.fileprovider.",
            "com.google.drivefs.",
            "com.dropbox.",
            "com.microsoft.OneDrive.",
            "com.microsoft.onedrive.",
            "com.box.",
            "com.apple.icloud.",
            "com.apple.bird.",
        ]
        return prefixes.contains { name.hasPrefix($0) }
    }

    private struct SupportedAttributes: Equatable {
        // User-visible and custom document attributes carried via filesystem clone or
        // best-effort copy. Volatile OS/sync bookkeeping attributes are excluded.
        var extra: [Data: Data] = [:]
        var acl: Data?
        var finderTags: Data?
        var finderInfo: Data?
        var quarantine: Data?
        var hasResourceFork = false
        var hasAdditionalMetadata = false

        var hasCloneableMetadata: Bool {
            quarantine != nil || finderTags != nil || finderInfo != nil || !extra.isEmpty
                || hasAdditionalMetadata || hasResourceFork
        }

        func hasSameUserAttributes(as other: Self) -> Bool {
            finderTags == other.finderTags && finderInfo == other.finderInfo && extra == other.extra
                && hasResourceFork == other.hasResourceFork
        }
    }

    /// Compare only values already present on the two files. Used to protect
    /// executable files from losing an event-specific or unfamiliar quarantine record.
    static func canInheritQuarantine(from original: Data?, onNewFile replacement: Data?) -> Bool {
        if original == replacement { return true }
        // Nothing to inherit from an unmarked source. Keep whatever the OS
        // assigned, including a record format we do not recognize.
        guard let original else { return true }
        guard let replacement, let new = localDocumentStamp(replacement),
              let old = localDocumentStamp(original) else { return false }
        if old[0] == new[0] { return true }
        // These are the two native, event-free sandbox document stamps observed
        // on different installations. Neither attribute is written or removed.
        let sandboxFlags = [Data("0082".utf8), Data("0086".utf8)]
        return sandboxFlags.contains(Data(old[0])) && sandboxFlags.contains(Data(new[0]))
    }

    private static func localDocumentStamp(_ value: Data) -> [Data.SubSequence]? {
        let fields = value.split(separator: 0x3B, omittingEmptySubsequences: false)
        func hex(_ field: Data.SubSequence, width: Int) -> Bool {
            field.count == width && field.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        // A local document has no download event. The OS records the saving
        // application and its clock, which may differ between Macs.
        guard fields.count == 4, hex(fields[0], width: 4), hex(fields[1], width: 8),
              !fields[2].isEmpty, fields[3].isEmpty else { return nil }
        return fields
    }

    /// Reads one nonvolatile attribute without confusing "missing" with "too large or unreadable".
    private enum OptionalAttributeRead {
        case missing
        case value(Data)
        case unavailable
    }

    /// Executable documents must fail closed when quarantine cannot be read.
    private static func readStrictQuarantine(from fd: Int32) throws -> Data? {
        var bytes = [UInt8](repeating: 0, count: 4 * 1024)
        let count = bytes.withUnsafeMutableBytes {
            fgetxattr(fd, quarantineName, $0.baseAddress, $0.count, 0, 0)
        }
        if count < 0 {
            if errno == ENOATTR || errno == ENOTSUP { return nil }
            throw SaveError.unsupportedMetadata(.quarantine)
        }
        return Data(bytes.prefix(count))
    }

    private static func attributeExists(_ name: String, on fd: Int32) throws -> Bool {
        let size = fgetxattr(fd, name, nil, 0, 0, 0)
        if size >= 0 { return true }
        if errno == ENOATTR || errno == ENOTSUP { return false }
        throw SaveError.unsupportedMetadata(.attributes)
    }

    private static func supportedAttributes(
        _ fd: Int32, _ info: stat, strictQuarantine: Bool = false
    ) throws -> SupportedAttributes {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else { throw SaveError.unsupportedMetadata(.ownership) }
        guard info.st_nlink > 0 else { throw SaveError.unsupportedMetadata(.links) }
        let allowedFlags = UInt32(UF_COMPRESSED | UF_TRACKED | UF_HIDDEN | UF_NODUMP)
        guard info.st_mode & 0o7000 == 0, info.st_flags & ~allowedFlags == 0 else {
            throw SaveError.unsupportedMetadata(.flags)
        }
        var attributes = SupportedAttributes(acl: try aclSnapshot(fd))
        if strictQuarantine {
            attributes.quarantine = try readStrictQuarantine(from: fd)
        }
        let resourceForkSize = fgetxattr(fd, resourceForkName, nil, 0, 0, 0)
        if resourceForkSize >= 0 {
            attributes.hasResourceFork = true
        } else if errno != ENOATTR && errno != ENOTSUP {
            attributes.hasAdditionalMetadata = true
        }
        func bestEffort(_ name: String, limit: Int) -> Data? {
            do {
                switch try readOptionalAttribute(name, from: fd, limit: limit) {
                case .missing:
                    return nil
                case let .value(data):
                    return data
                case .unavailable:
                    attributes.hasAdditionalMetadata = true
                    return nil
                }
            } catch {
                attributes.hasAdditionalMetadata = true
                return nil
            }
        }
        // Compression is an on-disk representation, handled by normal reads/writes.
        var names = [UInt8](repeating: 0, count: 16 * 1024)
        var remainingBytes = 1024 * 1024
        let count = names.withUnsafeMutableBytes {
            flistxattr(fd, $0.baseAddress?.assumingMemoryBound(to: CChar.self), $0.count, 0)
        }
        if count == 0 { return attributes }
        if count < 0 {
            if errno == ENOTSUP { return attributes }
            attributes.hasAdditionalMetadata = true
            return attributes
        }
        guard count <= names.count, names[count - 1] == 0 else {
            attributes.hasAdditionalMetadata = true
            return attributes
        }
        for name in names.prefix(count - 1).split(separator: 0, omittingEmptySubsequences: false) {
            guard let key = String(bytes: name, encoding: .utf8), !key.isEmpty else {
                attributes.hasAdditionalMetadata = true
                continue
            }
            if isVolatileSystemOrSyncAttribute(key) { continue }
            if key == resourceForkName { attributes.hasResourceFork = true }
            if key == finderTagsName, attributes.finderTags == nil {
                attributes.finderTags = bestEffort(finderTagsName, limit: 64 * 1024)
            } else if key == finderInfoName, attributes.finderInfo == nil {
                attributes.finderInfo = bestEffort(finderInfoName, limit: 32)
            } else if key == quarantineName {
                if !strictQuarantine, attributes.quarantine == nil {
                    attributes.quarantine = bestEffort(quarantineName, limit: 4 * 1024)
                }
            } else if remainingBytes > 0 {
                if let bytes = bestEffort(key, limit: remainingBytes) {
                    attributes.extra[Data(name)] = bytes
                    remainingBytes -= bytes.count
                }
            } else {
                attributes.hasAdditionalMetadata = true
            }
        }
        return attributes
    }

    private static func withExtendedACL<T>(_ fd: Int32, _ use: (acl_t?) throws -> T) throws -> T {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            guard errno == ENOENT || errno == ENOTSUP else { throw SaveError.unsupportedMetadata(.acl) }
            return try use(nil)
        }
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_valid(acl) == 0 else { throw SaveError.unsupportedMetadata(.acl) }
        var first: acl_entry_t?
        if acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &first) != 0 {
            guard errno == EINVAL else { throw SaveError.unsupportedMetadata(.acl) }
            return try use(nil)
        }
        return try use(acl)
    }

    private static func aclSnapshot(_ fd: Int32) throws -> Data? {
        try withExtendedACL(fd) { try $0.map(serializedACL) }
    }

    private static func serializedACL(_ acl: acl_t) throws -> Data {
        // A delete denial could prevent removing a staged or displaced inode.
        // Do not start the replacement or change an ACL to bypass that denial.
        var knownPermissions: acl_permset_mask_t = 0
        guard acl_maximal_permset_mask_np(&knownPermissions) == 0 else { throw SaveError.unsupportedMetadata(.acl) }
        var index = ACL_FIRST_ENTRY
        while true {
            var entry: acl_entry_t?
            if acl_get_entry(acl, index.rawValue, &entry) != 0 {
                guard errno == EINVAL else { throw SaveError.unsupportedMetadata(.acl) }
                break
            }
            var kind = ACL_UNDEFINED_TAG
            var permissions: acl_permset_mask_t = 0
            // Do not assume an unknown permission bit cannot grant or deny deletion.
            guard let entry, acl_get_tag_type(entry, &kind) == 0,
                  acl_get_permset_mask_np(entry, &permissions) == 0, permissions & ~knownPermissions == 0,
                  kind == ACL_EXTENDED_ALLOW || kind == ACL_EXTENDED_DENY else { throw SaveError.unsupportedMetadata(.acl) }
            if kind == ACL_EXTENDED_DENY, permissions & acl_permset_mask_t(ACL_DELETE.rawValue) != 0 {
                throw SaveError.unsupportedMetadata(.acl)
            }
            index = ACL_NEXT_ENTRY
        }

        // Compare the ordered entries and flags without principal-name lookups.
        let size = acl_size(acl)
        guard size > 0, size <= 8 * 1024 else { throw SaveError.unsupportedMetadata(.acl) }
        return try withUnsafeTemporaryAllocation(byteCount: size, alignment: MemoryLayout<UInt64>.alignment) { buffer in
            guard let base = buffer.baseAddress, acl_copy_ext(base, acl, size) == size else {
                throw SaveError.unsupportedMetadata(.acl)
            }
            return Data(bytes: base, count: size)
        }
    }

    private static func preserveACL(_ expected: Data?, from original: Int32, on stage: Int32) throws {
        guard let expected else { return }
        try withExtendedACL(original) { acl in
            guard let acl, try serializedACL(acl) == expected,
                  acl_set_fd_np(stage, acl, ACL_TYPE_EXTENDED) == 0 else { throw SaveError.unsupportedMetadata(.acl) }
        }
    }

    private static func readOptionalAttribute(
        _ name: String, from fd: Int32, limit: Int
    ) throws -> OptionalAttributeRead {
        let size = fgetxattr(fd, name, nil, 0, 0, 0)
        if size < 0 {
            if errno == ENOATTR || errno == ENOTSUP { return .missing }
            throw SaveError.unsupportedMetadata(.attributes)
        }
        guard size <= limit else { return .unavailable }
        var bytes = Data(count: size)
        let read = bytes.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, $0.count, 0, 0) }
        if read < 0 {
            if errno == ENOATTR || errno == ENOTSUP { return .missing }
            if errno == ERANGE { return .unavailable }
            throw SaveError.unsupportedMetadata(.attributes)
        }
        guard read == size else { return .unavailable }
        return .value(bytes)
    }

    private static func readAttribute(_ name: String, from fd: Int32, limit: Int) throws -> Data {
        let size = fgetxattr(fd, name, nil, 0, 0, 0)
        if size < 0, errno == ENOATTR { throw AttributeSnapshotChanged() }
        guard size >= 0, size <= limit else { throw SaveError.unsupportedMetadata(.attributes) }
        var bytes = Data(count: size)
        let read = bytes.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, $0.count, 0, 0) }
        if read < 0 {
            if errno == ENOATTR || errno == ERANGE { throw AttributeSnapshotChanged() }
            throw SaveError.unsupportedMetadata(.attributes)
        }
        guard read == size else { throw AttributeSnapshotChanged() }
        return bytes
    }

    private static func writeAttribute(_ bytes: Data?, named name: String, to fd: Int32) throws {
        guard let bytes else { return }
        let result = bytes.withUnsafeBytes { fsetxattr(fd, name, $0.baseAddress, $0.count, 0, XATTR_CREATE) }
        guard result == 0 else { throw SaveError.unsupportedMetadata(.attributes) }
    }

    private static func preservePlainMetadata(_ original: stat, on stage: Int32) throws {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_CRTIME)
        var birth = original.st_birthtimespec
        let initial = try info(stage)
        if initial.st_gid != original.st_gid {
            guard fchown(stage, uid_t.max, original.st_gid) == 0 else { throw SaveError.unsupportedMetadata(.permissions) }
        }
        // Some providers assign creation time themselves. It is not required to
        // publish verified text, unlike ownership and access permissions.
        if !sameTime(initial.st_birthtimespec, birth) {
            _ = fsetattrlist(stage, &attributes, &birth, MemoryLayout<timespec>.size, 0)
        }
        if initial.st_mode & 0o777 != original.st_mode & 0o777 {
            guard fchmod(stage, original.st_mode & 0o777) == 0 else { throw SaveError.unsupportedMetadata(.permissions) }
        }
        let preservedFlags = original.st_flags & UInt32(UF_HIDDEN | UF_NODUMP)
        if preservedFlags != 0, initial.st_flags & UInt32(UF_HIDDEN | UF_NODUMP) != preservedFlags {
            _ = fchflags(stage, (initial.st_flags & ~UInt32(UF_HIDDEN | UF_NODUMP)) | preservedFlags)
        }
    }

    private static func publishedStatMismatch(_ current: stat, _ staged: stat) -> VerificationIssue? {
        if current.st_dev != staged.st_dev || current.st_ino != staged.st_ino || current.st_gen != staged.st_gen {
            return .newIdentity
        }
        if current.st_size != staged.st_size { return .newSize }
        if current.st_uid != staged.st_uid || current.st_mode & S_IFMT != S_IFREG ||
            current.st_mode & 0o7111 != staged.st_mode & 0o7111 ||
            (current.st_mode & 0o022) & ~(staged.st_mode & 0o022) != 0 {
            return .newPermissions
        }
        return nil
    }

    private static func sameTime(_ lhs: timespec, _ rhs: timespec) -> Bool {
        lhs.tv_sec == rhs.tv_sec && lhs.tv_nsec == rhs.tv_nsec
    }

    private static func matchesParent(_ expected: stat, at path: String) throws -> Bool {
        let reopened = try Copy.openParent(path)
        defer { _ = close(reopened) }
        let current = try Copy.trustedParentInfo(reopened, createsPrivateDirectory: true)
        return SelectedTextFile.Version(current).identifiesSameObject(as: .init(expected))
    }

    private static func identifies(_ expected: stat, name: String, in parent: Int32) -> Bool {
        var current = stat()
        return fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
            && current.st_dev == expected.st_dev && current.st_ino == expected.st_ino && current.st_gen == expected.st_gen
    }

    private static func matchesInitialOriginal(_ expected: SelectedTextFile.Version, name: String, in parent: Int32) throws -> Bool {
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
            // Opting out can make lookup fail even when the opened leaf was materialized.
            if errno == EDEADLK { throw SaveError.materializationUnavailable }
            return false
        }
        guard current.st_mode & S_IFMT == S_IFREG else { return false }
        guard current.st_flags & UInt32(SF_DATALESS) == 0 else { throw SaveError.materializationUnavailable }
        return SelectedTextFile.Version(current).matchesPinnedContent(of: expected)
    }

    private static func verifyPublishedName(_ expected: SelectedTextFile.Version, name: String, in parent: Int32) throws {
        var named = stat()
        guard fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0, named.st_mode & S_IFMT == S_IFREG else {
            throw SaveError.replacementFailed
        }
        let current = SelectedTextFile.Version(named)
        guard current.identifiesSameFileNode(as: expected) else { throw SaveError.replacementFailed }
        guard current == expected else { throw SelectedTextFile.ReadError.changedWhileReading }
    }

    private static func matchesContent(_ expected: SelectedTextFile.Version, name: String, in parent: Int32) -> Bool {
        var current = stat()
        return fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
            && current.st_mode & S_IFMT == S_IFREG
            && SelectedTextFile.Version(current).matchesPinnedContent(of: expected)
    }
}
