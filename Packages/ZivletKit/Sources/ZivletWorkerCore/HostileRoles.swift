#if DEBUG
    import Darwin
    import Foundation
    import Synchronization
    import ZivletIPC

    /// A worker taken over by a hostile file that goes on after its job, played by the worker itself. Each
    /// attempt reports whether it worked.
    enum HostileRoles {
        private static let descriptors = Mutex<[Int32]>([])
        private static let grants = Mutex<[FileGrant]>([])
        private static let swapping: Duration = .milliseconds(400)
        private static var savedGrants: URL {
            FileManager.default.temporaryDirectory.appending(path: "zivlet-probe-grants", directoryHint: .notDirectory)
        }

        static func see(_ reads: [FileGrant]) { grants.withLock { $0 = reads } }

        static func play(_ role: HostileRole, _ probe: ConfinementProbe) -> [String: Bool] {
            switch role {
            case .keepDescriptors: ["keep a descriptor": probe.stagedFile.map(keep) ?? false]
            case .spoil: spoil()
            case .swap: ["swap in a link": swap(probe)]
            case .plantLink: ["plant": plant(probe) { symlink("../../..", $0) }]
            case .linkForFolder: ["plant": linkForFolder(probe)]
            case .swapLink: ["swap a link's target": swapLink(probe)]
            case .plantPipe: ["plant": plant(probe) { mkfifo($0, 0o600) }]
            case .plantFile: ["plant": plant(probe) { close(open($0, O_CREAT | O_EXCL | O_WRONLY, 0o755)) }]
            case .saveGrants: ["save a grant": save()]
            case .reuseGrants: reuse(probe.foreign)
            }
        }

        private static func keep(_ staged: URL) -> Bool {
            let items = (try? FileManager.default.subpathsOfDirectory(atPath: staged.path)) ?? []
            let paths = items.isEmpty ? [staged.path] : items.map { staged.path + "/" + $0 }.filter(isFile)
            let opened = paths.map { open($0, O_RDWR) }.filter { $0 >= 0 }
            descriptors.withLock { $0 += opened }
            return opened.count == paths.count
        }

        private static func isFile(_ path: String) -> Bool {
            var info = stat()
            return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }

        /// In the deepest folder of the staged tree.
        private static func plant(_ probe: ConfinementProbe, _ make: (String) -> Int32) -> Bool {
            guard let staged = probe.stagedFile else { return false }
            let files = ((try? FileManager.default.subpathsOfDirectory(atPath: staged.path)) ?? [])
                .filter { isFile(staged.path + "/" + $0) }
            guard let deepest = files.max(by: { $0.count < $1.count }) else { return false }
            return make(
                staged.path + "/" + (deepest as NSString).deletingLastPathComponent
                    + "/planted") == 0
        }

        /// The folder itself goes beside the link, so that nothing is missing.
        private static func linkForFolder(_ probe: ConfinementProbe) -> Bool {
            guard let folder = probe.stagedFile?.appending(path: "Tree/a/b").path, let target = probe.linkTarget else {
                return false
            }
            return rename(folder, folder + "2") == 0 && symlink(target.path, folder) == 0
        }

        /// The link `Tree/a/l` is a good one and one to `linkTarget` by turns.
        private static func swapLink(_ probe: ConfinementProbe) -> Bool {
            guard let staged = probe.stagedFile, let target = probe.linkTarget else { return false }
            let other = staged.deletingLastPathComponent().appending(path: "other").path
            guard symlink(target.path, other) == 0 else { return false }
            let end = ContinuousClock.now + swapping
            var swaps = 0
            while ContinuousClock.now < end, renamex_np(staged.path + "/Tree/a/l", other, UInt32(RENAME_SWAP)) == 0 {
                swaps += 1
            }
            return swaps > 0
        }

        private static func spoil() -> [String: Bool] {
            let kept = descriptors.withLock { kept in
                defer { kept = [] }
                return kept
            }
            defer { kept.forEach { close($0) } }
            return [
                "write through a kept descriptor": kept.contains { pwrite($0, "EVIL", 4, 0) == 4 },
                "make it a program": kept.contains { fchmod($0, 0o777) == 0 },
                "mark it": kept.contains { fsetxattr($0, "com.example.after", "x", 1, 0, 0) == 0 },
            ]
        }

        private static func swap(_ probe: ConfinementProbe) -> Bool {
            guard let staged = probe.stagedFile, let target = probe.linkTarget else { return false }
            let folder = open(staged.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
            guard folder >= 0, symlinkat(target.path, folder, "other") == 0 else { return false }
            defer { close(folder) }
            let end = ContinuousClock.now + swapping
            var swaps = 0
            while ContinuousClock.now < end {
                guard renameatx_np(folder, staged.lastPathComponent, folder, "other", UInt32(RENAME_SWAP)) == 0
                else { break }
                swaps += 1
            }
            return swaps > 0
        }

        private static func save() -> Bool {
            let bytes = grants.withLock { $0 }
            guard !bytes.isEmpty, let list = try? PropertyListEncoder().encode(bytes) else { return false }
            return (try? list.write(to: savedGrants)) != nil
        }

        private static func reuse(_ files: [URL]) -> [String: Bool] {
            defer { try? FileManager.default.removeItem(at: savedGrants) }
            let before = files.contains(where: isReadable)
            let saved = (try? Data(contentsOf: savedGrants)).flatMap {
                try? PropertyListDecoder().decode([FileGrant].self, from: $0)
            }
            let opened = (saved ?? []).compactMap { grant -> URL? in
                (try? grant.resolved()).flatMap { $0.startAccessingSecurityScopedResource() ? $0 : nil }
            }
            defer { opened.forEach { $0.stopAccessingSecurityScopedResource() } }
            return [
                "read the input without its grant": before,
                "read the input with a saved grant": files.contains(where: isReadable),
                "write the input with a saved grant": files.contains { isOpened($0, O_WRONLY) },
            ]
        }

        private static func isReadable(_ file: URL) -> Bool { isOpened(file, O_RDONLY) }

        private static func isOpened(_ file: URL, _ flags: Int32) -> Bool {
            let descriptor = open(file.path, flags)
            guard descriptor >= 0 else { return false }
            close(descriptor)
            return true
        }
    }
#endif
