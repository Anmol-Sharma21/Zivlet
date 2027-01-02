#if DEBUG
    import Foundation
    import ZivletCore
    import ZivletEngineKit
    import ZivletIPC
    import ZivletRuntime

    /// The real, signed worker plays one that goes on after its job: it keeps descriptors of what it wrote, swaps links
    /// in while the app publishes, and saves its grants for a later process.
    extension WorkerSmoke {
        static let rounds = 12
        private static let pages = ["Page 001.jpg", "Page 002.jpg"]
        private static let mark = "0083;65f0a1b2;Safari;"

        func hostileOutput() async {
            let clock = SmokeClock()
            do {
                let box = folder.appending(path: "hostile", directoryHint: .isDirectory)
                let theirs = box.appending(path: "private", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
                for name in Self.pages { try Self.write("dear", to: theirs.appending(path: name), marked: true) }
                var problems = try await keptDescriptors(in: box)
                for _ in 0..<Self.rounds { problems += try await swappedLink(in: box, to: theirs) }
                log.write(
                    "hostile-output", ok: problems.isEmpty, ms: clock.ms,
                    problems.isEmpty
                        ? "kept descriptors and \(Self.rounds) rounds of swapped links changed nothing"
                        : Set(problems).sorted().joined(separator: "; "))
            } catch {
                log.write("hostile-output", ok: false, ms: clock.ms, "it did not run: \(error)")
            }
        }

        /// A known limit, not a refusal: macOS honours a saved grant until the file's own access ends (SECURITY.md).
        func savedGrant() async {
            let clock = SmokeClock()
            do {
                let input = folder.appending(path: "saved-grant.txt")
                try Self.write("smoke", to: input, marked: false)
                let saved = try await play(ConfinementProbe(input: input, foreign: [], port: 0, role: .saveGrants))
                connection.reset()  // The next one is another process.
                let later = try await play(ConfinementProbe(foreign: [input], port: 0, role: .reuseGrants))
                let isKnown = saved == ["save a grant"] && later == ["read the input with a saved grant"]
                log.write(
                    "saved-grant", ok: isKnown, ms: clock.ms,
                    isKnown
                        ? "known limit: a later worker can read an input again with a saved grant, and not write it"
                        : "not as documented: \(saved.union(later).sorted().joined(separator: "; "))")
            } catch {
                log.write("saved-grant", ok: false, ms: clock.ms, "it did not run: \(error)")
            }
        }

        private func keptDescriptors(in box: URL) async throws -> [String] {
            let job = try job(in: box)
            let kept = try await play(
                ConfinementProbe(stagedFile: job.output.url, foreign: [], port: 0, role: .keepDescriptors))
            let published = try Publisher().publish(job.output, for: job.request)
            let spoiled = try await play(ConfinementProbe(foreign: [], port: 0, role: .spoil))
            guard !kept.isEmpty, spoiled.contains("write through a kept descriptor") else {
                return ["the descriptors were not kept"]
            }
            return Self.changes(in: published.url, from: "page", marked: false).map { "kept descriptor: \($0)" }
        }

        private func swappedLink(in box: URL, to theirs: URL) async throws -> [String] {
            let job = try job(in: box)
            async let swapped = play(
                ConfinementProbe(
                    stagedFile: job.output.url, linkTarget: theirs, foreign: [], port: 0, role: .swap))
            let link = job.output.url.deletingLastPathComponent().appending(path: "other").path
            for _ in 0..<2_000 where (try? FileManager.default.attributesOfItem(atPath: link)) == nil {
                try await Task.sleep(for: .microseconds(500))
            }
            let published = try? Publisher().publish(job.output, for: job.request)
            guard try await !swapped.isEmpty else { return ["no link was swapped in"] }
            let ours = published.map { Self.changes(in: $0.url, from: "page", marked: false) } ?? []
            return (Self.changes(in: theirs, from: "dear", marked: true) + ours).map { "swapped link: \($0)" }
        }

        func play(_ probe: ConfinementProbe) async throws -> Set<String> {
            guard case .probed(let report) = try await connection.send(.probeConfinementForTesting(probe)) else {
                throw CocoaError(.featureUnsupported)
            }
            return report.succeeded
        }

        private func job(in box: URL) throws -> (request: JobRequest, output: StagedOutput) {
            let input = box.appending(path: "Report.png")
            try Self.write("data", to: input, marked: false)
            let request = try JobRequest(
                input: InputItem(url: input, format: .png, byteCount: 4), operation: .convert(.jpg), destination: box)
            let staged = try StagedFolder.make(for: Publisher().claimStaging(for: request))
            for name in Self.pages { try Self.write("page", to: staged.appending(path: name), marked: false) }
            return (request, StagedOutput(format: .jpg, url: staged, byteCount: 8, itemCount: Self.pages.count))
        }

        static func write(_ text: String, to file: URL, marked: Bool) throws {
            try Data(text.utf8).write(to: file)
            guard marked else { return }
            guard setxattr(file.path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        }

        static func changes(in folder: URL, from text: String, marked: Bool) -> [String] {
            pages.flatMap { name -> [String] in
                let file = folder.appending(path: name)
                var info = stat()
                var found: [String] = []
                if (try? String(contentsOf: file, encoding: .utf8)) != text { found.append("other contents") }
                if lstat(file.path, &info) != 0 || info.st_mode & 0o133 != 0 { found.append("another mode") }
                if (Publisher.quarantine(of: file) != nil) != marked { found.append("another quarantine") }
                if getxattr(file.path, "com.example.after", nil, 0, 0, 0) >= 0 { found.append("a mark") }
                return found
            }
        }
    }
#endif
