import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// Holding an extraction: the staged folder with everything in it, of which one top item may be published
/// alone. Everything that decides is read from the app's own copy.
extension Publisher {
    func holdTree(_ output: StagedOutput, format: FormatID, way: OutputIntake.Way, quarantine: Data?)
        throws(JobError) -> HeldOutput
    {
        guard output.url.lastPathComponent == JobWorkspace.stagedFileStem,
            StagingDirectory.folder(of: output.url) != nil
        else { throw .invalidDestination }
        let held = try hold(output.url, format: format, rules: .tree, way: way, quarantine: quarantine)
        do throws(JobError) {
            return try checked(held, output)
        } catch {
            release(held.url.deletingLastPathComponent())
            throw error
        }
    }

    private func checked(_ held: HeldOutput, _ output: StagedOutput) throws(JobError) -> HeldOutput {
        let contents = try StagedTree.check(held.url, isHeld: true, publishing: output.publishedItem) {
            Task.isCancelled
        }
        guard !contents.items.isEmpty, contents.items.count == output.itemCount else {
            throw .verificationFailed("The output folder does not hold the files it should.")
        }
        guard let item = output.publishedItem else {
            return HeldOutput(url: held.url, format: held.format, contents: .tree(contents))
        }
        return try sole(item, of: contents, in: held)
    }

    /// The item must be the one `ExtractLayout` allows, since publishing it drops whatever is beside it. HFS+, FAT and
    /// exFAT return names decomposed, so the two are compared as text (`String`'s canonical equivalence), and the disk's
    /// own spelling is used from here on: the one the item was given, as its opened file says, where the drive lists
    /// another. FAT and exFAT also store some characters as others, such as U+F022 as ":"; nowhere else are these one name.
    private func sole(_ name: String, of contents: StagedTree.Contents, in held: HeldOutput) throws(JobError)
        -> HeldOutput
    {
        let tops = contents.items.filter { !$0.path.utf8.contains(UInt8(ascii: "/")) }
        guard let sole = ExtractLayout.soleItem(among: tops.map(\.path)),
            let top = tops.first(where: { $0.path == sole }),
            case let given = StoredName.written(held.url.appending(path: sole)).lastPathComponent,
            given == name || Self.isOnFAT(held.url) && given == ArchiveNames.withoutStandIns(name)
        else { throw .verificationFailed("The item to publish is not the only one in the output folder.") }
        let prefix = top.path + "/"
        let inside = contents.items.filter { $0.path.utf8.starts(with: prefix.utf8) }.map {
            StagedTree.Item(path: String(Substring($0.path.utf8.dropFirst(prefix.utf8.count))), isFolder: $0.isFolder)
        }
        return HeldOutput(
            url: held.url.appending(path: top.path, directoryHint: top.isFolder ? .isDirectory : .notDirectory),
            format: held.format,
            contents: top.isFolder ? .tree(StagedTree.Contents(items: inside, byteCount: contents.byteCount)) : .file,
            ownName: try Self.ownName(given, isFolder: top.isFolder))
    }

    private static func isOnFAT(_ folder: URL) -> Bool {
        let opened = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard opened >= 0 else { return false }
        defer { close(opened) }
        return StoredName.decomposes(opened)
    }

    /// The name an item has in the tree, split so that a counter goes before its extension.
    private static func ownName(_ name: String, isFolder: Bool) throws(JobError) -> OutputName {
        guard isFolder else { return OutputName(existingFile: name) }
        do {
            return try OutputName(stem: name, ext: nil)
        } catch { throw .internalInvariant("An extracted item has no usable name.") }
    }
}
