#if DEBUG
    import Darwin
    import Foundation
    import ZivletIPC
    import ZivletRuntime

    /// The worker plays one that a hostile file took over: with a job's access it may read its input and write
    /// in its staging folder, and nothing else; without it, after the job, not even that.
    extension WorkerSmoke {
        private static let allowed: Set<String> = ["read the input", "write in staging"]

        func confined() async {
            let clock = SmokeClock()
            do {
                let listener = try LoopbackListener()
                defer { listener.stop() }
                let files = try ConfinedFiles(in: folder)
                let (port, job) = (listener.port, files.staged)
                let during = try await report(
                    ConfinementProbe(input: files.input, stagedFile: job, foreign: [files.other], port: port))
                let after = try await report(
                    ConfinementProbe(foreign: [files.input, files.written], port: port))
                let linking = try await report(
                    ConfinementProbe(stagedFile: job, linkTarget: files.folder, foreign: [], port: port))
                let problems =
                    during.succeeded.symmetricDifference(Self.allowed).map { "during the job: \($0)" }
                    + after.succeeded.map { "after the job: \($0)" }
                    + linking.succeeded.subtracting(Self.allowed).map { "with a link: \($0)" }
                let refused = [during, after, linking].flatMap(\.attempts.values).filter { !$0 }.count
                log.write(
                    "confined", ok: problems.isEmpty, ms: clock.ms,
                    problems.isEmpty ? "\(refused) attempts refused" : problems.sorted().joined(separator: "; "))
            } catch {
                log.write("confined", ok: false, ms: clock.ms, "the probe did not run: \((error as NSError).code)")
            }
        }

        private func report(_ probe: ConfinementProbe) async throws -> ConfinementReport {
            guard case .probed(let report) = try await connection.send(.probeConfinementForTesting(probe)) else {
                throw CocoaError(.featureUnsupported)
            }
            return report
        }
    }

    /// A job's input and staging folder, and a file beside the input that the job has no business with.
    private struct ConfinedFiles {
        let folder: URL
        let input: URL
        let other: URL
        let staged: URL
        /// What the worker writes in the staging folder while it may.
        let written: URL

        init(in folder: URL) throws {
            let inputs = folder.appending(path: "confined", directoryHint: .isDirectory)
            let staging = folder.appending(path: ".zivlet-confined", directoryHint: .isDirectory)
            for made in [inputs, staging] {
                try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)
            }
            self.folder = inputs
            input = inputs.appending(path: "input.txt")
            other = inputs.appending(path: "other.txt")
            staged = staging.appending(path: "staged.txt")
            written = staging.appending(path: "probe")
            for file in [input, other, staged] { try Data("smoke".utf8).write(to: file) }
        }
    }

    /// A port of this Mac that takes connections, so that a refused attempt was refused by the sandbox.
    private struct LoopbackListener {
        private let handle: Int32
        let port: UInt16

        init() throws {
            handle = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let handle = self.handle
            let isListening = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(handle, $0, size) == 0 && listen(handle, 8) == 0 && getsockname(handle, $0, &size) == 0
                }
            }
            port = UInt16(bigEndian: address.sin_port)
            guard isListening else {
                close(handle)
                throw CocoaError(.featureUnsupported)
            }
        }

        func stop() { close(handle) }
    }
#endif
