import Darwin
import Foundation

/// Creates a new copy at an explicitly selected destination, never at a default location.
public enum SelectedTextCopyWriter {
    public enum WriteError: Error, Equatable {
        case invalidLocation, invalidText, unsupportedFileFormat, ambiguousLeadingBOM, invalidPDF, invalidEPUB
        case tooLarge, alreadyExists, accessDenied
    }

    /// Evidence for one first-save attempt and its explicitly selected destination.
    /// An unverified receipt means publication occurred; it is not a saved baseline.
    package struct FirstSaveReceipt: Sendable {
        package enum Outcome: Sendable {
            case saved(SelectedTextFile)
            case unverifiedAfterPublication
        }

        package let attemptID: UUID
        package let destination: URL
        package let outcome: Outcome

        fileprivate init(attemptID: UUID, destination: URL, outcome: Outcome) {
            self.attemptID = attemptID
            self.destination = destination
            self.outcome = outcome
        }
    }

    package static let pdfByteLimit = 64 * 1024 * 1024

    /// The caller holds the selection's access and protects the draft in recovery.
    /// Like a copy, first save can only publish to a new name.
    @concurrent
    package static func writeFirstSave(_ attempt: ScratchTabs.FirstSaveAttempt, to url: URL) async throws -> FirstSaveReceipt {
        try writeFirstSave(attempt, to: url, afterPublication: {})
    }

    // Per-write test seam to exercise synchronization and verification after the exclusive rename.
    package static func writeFirstSave(
        _ attempt: ScratchTabs.FirstSaveAttempt, to url: URL, afterPublication: () throws -> Void,
        syncPublishedParent: (Int32) throws -> Void = { fd in
            while Darwin.fsync(fd) != 0 {
                if errno != EINTR { throw WriteError.accessDenied }
            }
        }, duringVerification: () throws -> Void = {},
        afterReadback: () throws -> Void = {}
    ) throws -> FirstSaveReceipt {
        try Task.checkCancellation()
        let destination = try Destination(url)
        let bytes = try encode(attempt.source, encoding: attempt.encoding)
        let outcome: FirstSaveReceipt.Outcome = try publishNewFile(bytes, to: destination, stageAccess: O_RDWR) { publication in
            // Publication is already visible. Attempt the directory sync even if the
            // observation hook fails or cancellation has been requested.
            let observation = Result { try afterPublication() }
            do {
                try syncPublishedParent(publication.parent)
                try observation.get()
                func verify() throws -> SelectedTextFile {
                    try verifiedFirstSave(publication, at: destination, bytes: bytes, encoding: attempt.encoding,
                                          duringVerification: duringVerification, afterReadback: afterReadback)
                }
                // Repeat a racing read up to twice. The exclusive rename and sync are already complete.
                let saved: SelectedTextFile
                var attempts = 0
                while true {
                    do {
                        saved = try verify()
                        break
                    } catch SelectedTextFile.ReadError.changedWhileReading {
                        guard attempts < 3 else { throw SelectedTextFile.ReadError.changedWhileReading }
                        attempts += 1
                        try Task.checkCancellation()
                    }
                }
                try Task.checkCancellation()
                return .saved(saved)
            } catch {
                // A failed check (including cancellation) cannot undo a visible rename.
                return .unverifiedAfterPublication
            }
        }
        return FirstSaveReceipt(attemptID: attempt.id, destination: url, outcome: outcome)
    }

    /// Pass the URL from an explicit save-picker action and keep its existing access alive
    /// through this call. If it does not permit sibling staging, fail without a direct-write fallback.
    @concurrent
    public static func write(source: String, encoding: SelectedTextFile.Encoding, to url: URL) async throws {
        try Task.checkCancellation()
        let destination = try Destination(url)
        let bytes = try encode(source, encoding: encoding)
        try writeNewFile(bytes, to: destination)
    }

    package enum CopyPublication: Equatable, Sendable {
        case verified(bytes: Int)
        case unverifiedAfterPublication
    }

    /// A live draft can be larger than a file we will open. Allow even a full
    /// recovery snapshot encoded as UTF-16 plus BOM, only for a new copy.
    package static let copyByteLimit = 2 * RecoveryDraft.sourceByteLimit + 2

    @concurrent
    package static func writeVerifiedCopy(
        source: String, encoding: SelectedTextFile.Encoding, to url: URL,
        afterPublication: @Sendable () throws -> Void = {},
        duringVerification: @Sendable () throws -> Void = {}
    ) async throws -> CopyPublication {
        try Task.checkCancellation()
        let destination = try Destination(url)
        let bytes = try encode(source, encoding: encoding, byteLimit: copyByteLimit)
        return try publishNewFile(bytes, to: destination, stageAccess: O_RDWR) { publication in
            do {
                try sync(publication.parent)
                try afterPublication()
                func verify() throws -> CopyPublication {
                    let current = try prepareReadback(publication, byteCount: bytes.count)
                    let (published, version) = try SelectedFileBytes.readPinned(
                        publication.stage, before: current, byteLimit: bytes.count
                    )
                    guard published == bytes else { return .unverifiedAfterPublication }
                    try validatePublishedName(publication, at: destination, version: version)
                    try duringVerification()
                    let finalStat = try validatePublishedStage(publication, byteCount: bytes.count)
                    guard SelectedTextFile.Version(finalStat) == version else {
                        throw SelectedTextFile.ReadError.changedWhileReading
                    }
                    try validatePublishedName(publication, at: destination, version: version)
                    return .verified(bytes: bytes.count)
                }
                var attempts = 0
                while true {
                    do {
                        return try verify()
                    } catch SelectedTextFile.ReadError.changedWhileReading {
                        guard attempts < 3 else { return .unverifiedAfterPublication }
                        attempts += 1
                        try Task.checkCancellation()
                    }
                }
            } catch {
                // The exclusive rename already succeeded. Do not suggest retrying the same name.
                return .unverifiedAfterPublication
            }
        }
    }

    /// Rescue only: preserve a stored draft's bytes, even when it cannot re-enter the editor.
    /// The caller has matched the snapshot against the recovery store and holds the save selection.
    @concurrent
    package static func writeRecoveryCopy(_ draft: RecoveryDraft, to url: URL) async throws {
        try Task.checkCancellation()
        let destination = try Destination(url)
        try destination.requireExtension("txt")
        guard draft.source.utf8.count <= RecoveryDraft.sourceByteLimit else { throw WriteError.tooLarge }
        try writeNewFile(Data(draft.source.utf8), to: destination)
    }

    /// Generated HTML declares UTF-8 regardless of the encoding of its source document.
    @concurrent
    package static func writeHTML(_ html: String, to url: URL) async throws {
        try Task.checkCancellation()
        let destination = try Destination(url)
        try destination.requireExtension("html")
        try writeNewFile(encode(html, encoding: .utf8, byteLimit: MarkdownHTMLExport.outputByteLimit), to: destination)
    }

    /// Writes renderer-validated PDF bytes to an explicitly selected new file.
    @concurrent
    package static func writePDF(data: Data, to url: URL) async throws {
        try Task.checkCancellation()
        let destination = try Destination(url)
        try destination.requireExtension("pdf")
        guard data.count <= pdfByteLimit else { throw WriteError.tooLarge }
        guard data.starts(with: "%PDF-".utf8) else { throw WriteError.invalidPDF }
        try writeNewFile(data, to: destination)
    }

    /// Pass renderer-produced EPUB bytes and the explicitly selected new file.
    /// This boundary checks the OCF envelope, not the whole publication.
    @concurrent
    package static func writeEPUB(data: Data, to url: URL) async throws {
        try Task.checkCancellation()
        let destination = try Destination(url)
        try destination.requireExtension("epub")
        guard data.count <= EPUBStoredArchive.byteLimit else { throw WriteError.tooLarge }
        guard EPUBStoredArchive.hasMimetypePrefix(data) else { throw WriteError.invalidEPUB }
        try writeNewFile(data, to: destination)
    }

    private static func writeNewFile(_ bytes: Data, to destination: Destination) throws {
        try publishNewFile(bytes, to: destination, stageAccess: O_WRONLY) { _ in }
    }

    private struct Publication {
        // Both descriptors are valid only while the publication callback runs.
        let stage: Int32
        let parent: Int32
        let stagedInfo: stat
        let parentInfo: stat
    }

    private static func publishNewFile<Output>(
        _ bytes: Data, to destination: Destination, stageAccess: Int32, inspect: (Publication) -> Output
    ) throws -> Output {
        try Task.checkCancellation()

        let parent = try openParent(destination.parentPath)
        defer { _ = Darwin.close(parent) }
        let parentInfo = try trustedParentInfo(parent)
        try requireNewLeaf(destination.leaf, in: parent)
        try Task.checkCancellation()

        // Choose a different ASCII prefix even if the leaf is named like a stage on a
        // case-insensitive volume. O_EXCL also protects unrelated entries at the stage name.
        let prefix = destination.leaf.lowercased().hasPrefix(".hazakura-copy-a-")
            ? ".hazakura-copy-b-" : ".hazakura-copy-a-"
        let stageName = prefix + UUID().uuidString
        let stage = openat(parent, stageName, stageAccess | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard stage >= 0 else { throw WriteError.accessDenied }
        var committed = false
        defer {
            if !committed {
                var current = stat()
                if fstat(stage, &current) == 0, stageMatchesName(current, name: stageName, in: parent) {
                    _ = unlinkat(parent, stageName, 0)
                }
            }
            _ = Darwin.close(stage)
        }

        var stageInfo = stat()
        guard fstat(stage, &stageInfo) == 0, isPrivateStage(stageInfo) else { throw WriteError.accessDenied }
        // A parent ACL can grant extra access despite 0600. Do not put bytes in a stage
        // with an inherited ACL, or change the inherited permissions to make it writable.
        try requireNoACL(stage)
        try writeAll(bytes, to: stage)
        try sync(stage)

        // Reopen without following links. Pinning the directory fd prevents redirection
        // to a replacement directory. This cannot lock the pathname or protect against
        // a privileged or same-user process making further namespace changes.
        let currentParent = try openParent(destination.parentPath)
        defer { _ = Darwin.close(currentParent) }
        let currentParentInfo = try trustedParentInfo(currentParent)
        guard sameIdentity(parentInfo, currentParentInfo) else { throw WriteError.invalidLocation }
        guard fstat(stage, &stageInfo) == 0, isPrivateStage(stageInfo), stageInfo.st_size == bytes.count,
              stageMatchesName(stageInfo, name: stageName, in: parent) else { throw WriteError.accessDenied }
        try requireNoACL(stage)
        try Task.checkCancellation()

        // The exclusive rename, not the earlier existence check, guards the selected leaf.
        // No fallback may replace an existing entry if the filesystem rejects these flags.
        guard renameatx_np(parent, stageName, parent, destination.leaf,
                           UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
            if errno == EEXIST { throw WriteError.alreadyExists }
            throw WriteError.accessDenied
        }
        committed = true
        // Inspect while both descriptors are still pinned. Copy/export does not
        // report cancellation or close errors after the new copy is visible.
        return inspect(Publication(stage: stage, parent: parent, stagedInfo: stageInfo, parentInfo: parentInfo))
    }

    private static func prepareReadback(_ publication: Publication, byteCount: Int) throws -> stat {
        try Task.checkCancellation()
        let current = try validatePublishedStage(publication, byteCount: byteCount)
        let stage = publication.stage
        guard lseek(stage, 0, SEEK_SET) == 0 else { throw WriteError.accessDenied }
        return current
    }

    private static func validatePublishedStage(_ publication: Publication, byteCount: Int) throws -> stat {
        let stage = publication.stage
        let staged = publication.stagedInfo
        var current = stat()
        // Once published a sync service can add a hard link or normalize permissions
        // to 0o644. It must remain non-executable, non-group/world-writable and ACL-free.
        guard fstat(stage, &current) == 0, isPublishedFile(current), current.st_size == byteCount,
              current.st_dev == staged.st_dev, current.st_ino == staged.st_ino, current.st_gen == staged.st_gen else {
            throw WriteError.accessDenied
        }
        try requireNoACL(stage)
        return current
    }

    private static func validatePublishedName(_ publication: Publication, at destination: Destination,
                                              version: SelectedTextFile.Version) throws {
        let parent = try openParent(destination.parentPath)
        defer { _ = Darwin.close(parent) }
        let parentInfo = try trustedParentInfo(parent)
        var named = stat()
        guard SelectedTextFile.Version(parentInfo).identifiesSameObject(as: .init(publication.parentInfo)),
              fstatat(parent, destination.leaf, &named, AT_SYMLINK_NOFOLLOW) == 0,
              isPublishedFile(named) else {
            throw WriteError.invalidLocation
        }
        let observed = SelectedTextFile.Version(named)
        guard observed.identifiesSameFileNode(as: version) else {
            throw WriteError.invalidLocation
        }
        guard observed == version else {
            throw SelectedTextFile.ReadError.changedWhileReading
        }
    }

    private static func verifiedFirstSave(
        _ publication: Publication, at destination: Destination, bytes: Data, encoding: SelectedTextFile.Encoding,
        duringVerification: () throws -> Void, afterReadback: () throws -> Void
    ) throws -> SelectedTextFile {
        let current = try prepareReadback(publication, byteCount: bytes.count)
        try duringVerification()

        let legacy: SelectedTextFile.LegacyJapaneseEncoding?
        if case let .legacyJapanese(codec) = encoding { legacy = codec } else { legacy = nil }
        let selectedParentVersion = SelectedTextFile.Version(publication.parentInfo)
        let saved = try SelectedTextFile.readPinned(publication.stage, name: destination.leaf, before: current, legacyEncoding: legacy,
                                                   selectedParentVersion: selectedParentVersion) { version in
            try validatePublishedName(publication, at: destination, version: version)
        }
        guard saved.originalBytes == bytes, saved.format.encoding == encoding else { throw WriteError.accessDenied }
        try afterReadback()
        let finalStat = try validatePublishedStage(publication, byteCount: bytes.count)
        guard SelectedTextFile.Version(finalStat) == saved.version else {
            throw SelectedTextFile.ReadError.changedWhileReading
        }
        try validatePublishedName(publication, at: destination, version: saved.version)
        return saved
    }

    /// Checks URL shape only. The writer still validates and opens the selected destination itself.
    package static func isValidDestinationURL(_ url: URL) -> Bool {
        (try? Destination(url)) != nil
    }

    /// A save panel can grant just the new leaf. The atomic writer also needs the parent
    /// for its temporary file. Ask only after a real OS denial on that exact directory.
    @concurrent
    package static func firstSaveParentNeedingAccess(for url: URL) async -> URL? {
        guard let destination = try? Destination(url) else { return nil }
        let fd = Darwin.open(destination.parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        if fd >= 0 {
            _ = close(fd)
            return nil
        }
        guard errno == EPERM || errno == EACCES else { return nil }
        return URL(filePath: destination.parentPath, directoryHint: .isDirectory)
    }

    package static func matchesSaveParent(_ folder: URL, of file: URL) -> Bool {
        // The two system panels can spell the same folder differently (notably /tmp
        // and /private/tmp). Only identify the explicitly picked directory through
        // its alias. All writes still use the link-free parent from the save panel.
        guard let pathURL = (folder as NSURL).filePathURL, SelectedFileURL.isLocalAbsolute(pathURL),
              let destination = try? Destination(file),
              let selected = try? Destination(pathURL.appending(component: destination.leaf)),
              let wanted = try? openParent(destination.parentPath) else { return false }
        defer { _ = close(wanted) }
        let actual = Darwin.open(selected.parentPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard actual >= 0 else { return false }
        defer { _ = close(actual) }
        var left = stat(), right = stat()
        return fstat(wanted, &left) == 0 && fstat(actual, &right) == 0 &&
            left.st_dev == right.st_dev && left.st_ino == right.st_ino && left.st_gen == right.st_gen
    }

    struct Destination {
        let parentPath: String
        let leaf: String

        init(_ url: URL) throws {
            let host = url.host(percentEncoded: false) ?? ""
            let path = url.path(percentEncoded: true)
            guard SelectedFileURL.hasNoExtraComponents(url), host.isEmpty || host.lowercased() == "localhost",
                  path.hasPrefix("/") else { throw WriteError.invalidLocation }
            // Decode per component so an encoded separator cannot change the chosen path.
            let components = try path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map { name in
                guard let decoded = String(name).removingPercentEncoding, !decoded.isEmpty,
                      decoded != ".", decoded != "..", !decoded.utf8.contains(0), !decoded.utf8.contains(47) else {
                    throw WriteError.invalidLocation
                }
                return decoded
            }
            guard let leaf = components.last else { throw WriteError.invalidLocation }
            self.leaf = leaf
            parentPath = "/" + components.dropLast().joined(separator: "/")
        }

        func requireExtension(_ expected: String) throws {
            guard (leaf as NSString).pathExtension.lowercased() == expected else { throw WriteError.invalidLocation }
        }
    }

    // Shared by copy publication and original-file byte checks.
    static func encode(_ source: String, encoding: SelectedTextFile.Encoding) throws -> Data {
        try encode(source, encoding: encoding, byteLimit: SelectedTextFile.byteLimit)
    }

    private static func encode(_ source: String, encoding: SelectedTextFile.Encoding, byteLimit: Int) throws -> Data {
        let mark = encoding.byteOrderMark
        let limit = byteLimit - mark.count
        let bodyEncoding: String.Encoding
        switch encoding {
        case .utf8, .utf8BOM:
            guard source.utf8.prefix(limit + 1).count <= limit else { throw WriteError.tooLarge }
            bodyEncoding = .utf8
        case .utf16LE, .utf16BE:
            let unitLimit = limit / 2
            guard source.utf16.prefix(unitLimit + 1).count <= unitLimit else { throw WriteError.tooLarge }
            bodyEncoding = encoding == .utf16LE ? .utf16LittleEndian : .utf16BigEndian
        case let .legacyJapanese(legacy):
            // Each code unit of text that round-trips in these codecs needs at least one byte.
            guard source.utf16.prefix(limit + 1).count <= limit else { throw WriteError.tooLarge }
            bodyEncoding = legacy.foundationEncoding
        }
        // Without a separate BOM, reopening would consume this body scalar as the format marker.
        if encoding == .utf8, source.unicodeScalars.first?.value == 0xFEFF {
            throw WriteError.ambiguousLeadingBOM
        }
        // Test the text, not the serialized bytes (NUL bytes are common in UTF-16).
        guard SelectedTextFile.firstUnsupportedControl(in: source) == nil,
              let body = source.data(using: bodyEncoding, allowLossyConversion: false) else {
            throw WriteError.invalidText
        }
        guard body.count <= limit else { throw WriteError.tooLarge }
        if case let .legacyJapanese(legacy) = encoding {
            guard let decoded = legacy.decode(body), decoded.utf8.elementsEqual(source.utf8) else {
                throw WriteError.invalidText
            }
        }
        let bytes = mark.isEmpty ? body : Data(mark) + body
        // Reject the same raw format signature as the reader before any file is published.
        guard !SelectedTextFile.hasPDFHeader(bytes) else { throw WriteError.unsupportedFileFormat }
        return bytes
    }

    static func openParent(
        _ path: String, classifyOpenFailure: (Int32) -> (any Error)? = { _ in nil }
    ) throws -> Int32 {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            if let failure = classifyOpenFailure(code) { throw failure }
            switch code {
            case ELOOP, ENOENT, ENOTDIR, ENAMETOOLONG: throw WriteError.invalidLocation
            default: throw WriteError.accessDenied
            }
        }
        return fd
    }

    // Workspace creation also uses this policy before introducing a new file into a folder.
    static func trustedParentInfo(_ fd: Int32, createsPrivateDirectory: Bool = false) throws -> stat {
        var info = stat()
        var volume = statfs()
        guard fstat(fd, &info) == 0, fstatfs(fd, &volume) == 0 else { throw WriteError.accessDenied }
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw WriteError.invalidLocation }
        // The name-to-inode checks and subsequent rename/unlink are separate syscalls.
        // Exclude directories where another user could exchange the staging entry.
        guard volume.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0,
              info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { throw WriteError.accessDenied }
        try validateParentACL(fd, createsPrivateDirectory: createsPrivateDirectory)
        return info
    }

    private static func validateParentACL(_ fd: Int32, createsPrivateDirectory: Bool) throws {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            guard errno == ENOENT || errno == ENOTSUP else { throw WriteError.accessDenied }
            return
        }
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_valid(acl) == 0 else { throw WriteError.accessDenied }
        var knownPermissions: acl_permset_mask_t = 0
        if createsPrivateDirectory, acl_maximal_permset_mask_np(&knownPermissions) != 0 {
            throw WriteError.accessDenied
        }
        var index = ACL_FIRST_ENTRY
        while true {
            var entry: acl_entry_t?
            if acl_get_entry(acl, index.rawValue, &entry) != 0 {
                guard errno == EINVAL else { throw WriteError.accessDenied }
                return
            }
            var kind = ACL_UNDEFINED_TAG
            var flags: acl_flagset_t?
            var mask: acl_permset_mask_t = 0
            guard let entry, acl_get_tag_type(entry, &kind) == 0,
                  acl_get_flagset_np(UnsafeMutableRawPointer(entry), &flags) == 0, let flags,
                  acl_get_flag_np(flags, ACL_ENTRY_FILE_INHERIT) == 0,
                  !createsPrivateDirectory || acl_get_flag_np(flags, ACL_ENTRY_DIRECTORY_INHERIT) == 0,
                  acl_get_permset_mask_np(entry, &mask) == 0 else { throw WriteError.accessDenied }
            switch kind {
            case ACL_EXTENDED_DENY:
                // A deny-delete on the folder itself is common. Cleanup needs delete-child.
                guard mask & acl_permset_mask_t(ACL_DELETE_CHILD.rawValue) == 0,
                      !createsPrivateDirectory || mask & ~knownPermissions == 0 else { throw WriteError.accessDenied }
            case ACL_EXTENDED_ALLOW:
                // Folder-only listing, traversal and inspection cannot change a
                // staging entry or grant access to the unpublished contents.
                let readOnly = acl_permset_mask_t(ACL_LIST_DIRECTORY.rawValue | ACL_SEARCH.rawValue |
                    ACL_READ_ATTRIBUTES.rawValue | ACL_READ_EXTATTRIBUTES.rawValue | ACL_READ_SECURITY.rawValue)
                guard acl_get_flag_np(flags, ACL_ENTRY_DIRECTORY_INHERIT) == 0, mask & ~readOnly == 0 else {
                    throw WriteError.accessDenied
                }
            default: throw WriteError.accessDenied
            }
            index = ACL_NEXT_ENTRY
        }
    }

    private static func requireNewLeaf(_ name: String, in parent: Int32) throws {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) != 0 else { throw WriteError.alreadyExists }
        switch errno {
        case ENOENT: break
        case ENAMETOOLONG: throw WriteError.invalidLocation
        default: throw WriteError.accessDenied
        }
    }

    private static func sameIdentity(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
    }

    private static func stageMatchesName(_ info: stat, name: String, in parent: Int32) -> Bool {
        var named = stat()
        return fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0 && sameIdentity(info, named)
    }

    private static func isPrivateStage(_ info: stat) -> Bool {
        isPrivateFile(info) && info.st_nlink == 1
    }

    private static func isPrivateFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid()
            && info.st_mode & 0o777 == 0o600 && info.st_nlink > 0
    }

    private static func isPublishedFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid()
            && info.st_mode & 0o7111 == 0 && info.st_mode & 0o022 == 0 && info.st_nlink > 0
    }

    private static func requireNoACL(_ stage: Int32) throws {
        if let acl = acl_get_fd_np(stage, ACL_TYPE_EXTENDED) {
            _ = acl_free(UnsafeMutableRawPointer(acl))
            throw WriteError.accessDenied
        }
        guard errno == ENOENT else { throw WriteError.accessDenied }
    }

    static func writeAll(_ bytes: Data, to fd: Int32) throws {
        try bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let count = Darwin.write(fd, base.advanced(by: offset), min(buffer.count - offset, 64 * 1024))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw WriteError.accessDenied }
                offset += count
            }
        }
    }

    static func sync(_ fd: Int32) throws {
        while true {
            try Task.checkCancellation()
            if fsync(fd) == 0 { return }
            guard errno == EINTR else { throw WriteError.accessDenied }
        }
    }
}
