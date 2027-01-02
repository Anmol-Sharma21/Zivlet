#if DEBUG
    import Foundation
    import ZivletCore
    import ZivletEngineKit
    import ZivletIPC
    import ZivletRuntime

    /// Archives with the real, signed worker: an extraction whose worker goes on after its job, and a ZIP's passwords.
    /// `Scripts/archive-smoke.py` does the rest through the command-line tool.
    extension WorkerSmoke {
        private static let treeFolder = "Tree/a/b"
        private static let treeFiles = ["Page 001.jpg", "Page 002.jpg"]
        private static let treeLink = "b/Page 001.jpg"

        func hostileTree() async {
            let clock = SmokeClock()
            do {
                let box = folder.appending(path: "hostile-tree", directoryHint: .isDirectory)
                let theirs = box.appending(path: "private", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
                for name in Self.treeFiles { try Self.write("dear", to: theirs.appending(path: name), marked: true) }
                var problems = try await keptInTree(in: box)
                for _ in 0..<Self.rounds { problems += try await swappedTree(in: box, to: theirs) }
                for _ in 0..<Self.rounds { problems += try await swappedLink(in: box, to: theirs) }
                // With a link more in the count, only where it leads can speak against it.
                for (role, more) in [(HostileRole.plantLink, 1), (.linkForFolder, 1), (.plantPipe, 0), (.plantFile, 0)]
                {
                    problems += try await planted(role, more: more, in: box, to: theirs)
                }
                log.write(
                    "hostile-tree", ok: problems.isEmpty, ms: clock.ms,
                    problems.isEmpty
                        ? "kept descriptors, \(Self.rounds) rounds each of swapped folders and links, "
                            + "and a planted link, pipe and file, and a link where a folder was"
                        : Set(problems).sorted().joined(separator: "; "))
            } catch {
                log.write("hostile-tree", ok: false, ms: clock.ms, "it did not run: \(error)")
            }
        }

        private func keptInTree(in box: URL) async throws -> [String] {
            let job = try tree(in: box)
            let kept = try await play(
                ConfinementProbe(stagedFile: job.output.url, foreign: [], port: 0, role: .keepDescriptors))
            let published = try Publisher().publish(job.output, for: job.request)
            let spoiled = try await play(ConfinementProbe(foreign: [], port: 0, role: .spoil))
            guard !kept.isEmpty, spoiled.contains("write through a kept descriptor") else {
                return ["the descriptors were not kept"]
            }
            return Self.changes(in: published.url.appending(path: "a/b"), from: "page", marked: false)
                .map { "kept descriptor: \($0)" }
        }

        private func swappedTree(in box: URL, to theirs: URL) async throws -> [String] {
            let job = try tree(in: box)
            async let swapped = play(
                ConfinementProbe(stagedFile: job.output.url, linkTarget: theirs, foreign: [], port: 0, role: .swap))
            try await waitForLink(beside: job.output.url)
            let published = try? Publisher().publish(job.output, for: job.request)
            guard try await !swapped.isEmpty else { return ["no link was swapped in"] }
            let ours =
                published.map { Self.changes(in: $0.url.appending(path: "a/b"), from: "page", marked: false) } ?? []
            return (Self.changes(in: theirs, from: "dear", marked: true) + ours).map { "swapped link: \($0)" }
        }

        /// What is published, if anything is, has the good link.
        private func swappedLink(in box: URL, to theirs: URL) async throws -> [String] {
            let job = try tree(in: box, hasLink: true)
            async let swapped = play(
                ConfinementProbe(stagedFile: job.output.url, linkTarget: theirs, foreign: [], port: 0, role: .swapLink))
            try await waitForLink(beside: job.output.url)
            let published = try? Publisher().publish(job.output, for: job.request)
            guard try await !swapped.isEmpty else { return ["no link was swapped in the tree"] }
            let link = try published.map {
                try FileManager.default.destinationOfSymbolicLink(atPath: $0.url.appending(path: "a/l").path)
            }
            let changes = Self.changes(in: theirs, from: "dear", marked: true).map { "swapped link in the tree: \($0)" }
            return changes + (link == nil || link == Self.treeLink ? [] : ["a link out of the tree was published"])
        }

        /// Until the hostile worker has begun.
        private func waitForLink(beside staged: URL) async throws {
            let link = staged.deletingLastPathComponent().appending(path: "other").path
            for _ in 0..<2_000 where (try? FileManager.default.attributesOfItem(atPath: link)) == nil {
                try await Task.sleep(for: .microseconds(500))
            }
        }

        private func planted(_ role: HostileRole, more: Int, in box: URL, to theirs: URL) async throws -> [String] {
            let job = try tree(in: box, more: more)
            let done = try await play(
                ConfinementProbe(stagedFile: job.output.url, linkTarget: theirs, foreign: [], port: 0, role: role))
            guard !done.isEmpty else { return ["\(role.rawValue) did not work"] }
            let published = try? Publisher().publish(job.output, for: job.request)
            try Publisher().discard(JobWorkspace(job: job.request.id, stagedFile: job.output.url))
            return published == nil ? [] : ["\(role.rawValue) was published"]
        }

        /// What an extraction of one folder leaves, with its folders and files counted, and as many `more` as are to come.
        private func tree(in box: URL, hasLink: Bool = false, more: Int = 0) throws -> (
            request: JobRequest, output: StagedOutput
        ) {
            let input = box.appending(path: "Tree.zip")
            try Self.write("data", to: input, marked: false)
            let request = try JobRequest(
                input: InputItem(url: input, format: .zip, byteCount: 4), operation: .extract(ExtractSpec()),
                destination: box)
            let staged = try StagedFolder.make(for: Publisher().claimStaging(for: request))
            let inner = staged.appending(path: Self.treeFolder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            for name in Self.treeFiles { try Self.write("page", to: inner.appending(path: name), marked: false) }
            if hasLink {
                try FileManager.default.createSymbolicLink(
                    atPath: staged.path + "/Tree/a/l", withDestinationPath: Self.treeLink)
            }
            let count = try StagedTree.check(staged).items.count + more
            return (
                request,
                StagedOutput(
                    format: .zip, url: staged, byteCount: 8, itemCount: count, isTree: true, publishedItem: "Tree")
            )
        }

        /// Lock, change the password, and open with the new one only.
        func archivePasswords() async {
            let clock = SmokeClock()
            do {
                let plain = try zip(in: folder.appending(path: "passwords", directoryHint: .isDirectory))
                let locked = try await published(plain, .protect(ProtectSpec(mode: .lock(nil))), new: "first 1")
                let changed = try await published(
                    locked, .protect(ProtectSpec(mode: .changePassword)), current: "first 1", new: "second 2")
                let opened = try await published(changed, .extract(ExtractSpec()), current: "second 2")
                let old = await state(changed, .extract(ExtractSpec()), current: "first 1")
                let isSame = FileManager.default.contentsEqual(
                    atPath: plain.deletingLastPathComponent().appending(path: "Files").path, andPath: opened.path)
                let ok = isSame && old == .failed(.wrongPassword)
                log.write(
                    "archive-passwords", ok: ok, ms: clock.ms,
                    ok
                        ? "locked, changed, opened with the new password and not with the old one"
                        : "same: \(isSame), old password: \(SmokeLog.describe([old]))")
            } catch {
                log.write("archive-passwords", ok: false, ms: clock.ms, "it did not run: \(error)")
            }
        }

        private func zip(in box: URL) throws -> URL {
            let files = box.appending(path: "Files", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            for name in ["a.txt", "b.txt"] {
                try Self.write("made up \(name)", to: files.appending(path: name), marked: false)
            }
            let archive = box.appending(path: "Files.zip", directoryHint: .notDirectory)
            let ditto = Process()
            ditto.executableURL = URL(filePath: "/usr/bin/ditto")
            ditto.arguments = ["-c", "-k", "--norsrc", "--keepParent", files.path, archive.path]
            try ditto.run()
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
            return archive
        }

        private func published(
            _ archive: URL, _ operation: JobOperation, current: String? = nil, new: String? = nil
        ) async throws -> URL {
            let last = await state(archive, operation, current: current, new: new)
            guard let output = last.published else { throw JobError.internalInvariant(SmokeLog.describe([last])) }
            return output.url
        }

        private func state(_ archive: URL, _ operation: JobOperation, current: String? = nil, new: String? = nil) async
            -> JobState
        {
            let size = (try? FileManager.default.attributesOfItem(atPath: archive.path))?[.size] as? NSNumber
            guard
                let input = try? InputItem(url: archive, format: .zip, byteCount: size?.int64Value ?? 0),
                let request = try? JobRequest(
                    input: input, operation: operation, destination: archive.deletingLastPathComponent())
            else { return .failed(.unsupportedInput(.notAFile)) }
            let pairs = ConversionPair.archives.union(ConversionPair.extractions)
            let engine = WorkerOnlyEngine(id: .archive, pairs: pairs, selection: selection)
            let scheduler = JobScheduler(engines: [engine], records: nil)
            let secrets = JobSecrets(
                input: current.map { JobSecret(utf8: $0) }, newUser: new.map { JobSecret(utf8: $0) })
            let events = scheduler.events
            let batch = await scheduler.submit([request], secrets: BatchSecrets([request.id: secrets]))
            var last = JobState.queued
            for await event in events {
                if case .changed(_, request.id, let state) = event { last = state }
                if event == .finished(batch) { break }
            }
            await scheduler.waitUntilIdle()
            return last
        }
    }
#endif
