#if DEBUG
    import Darwin
    import Foundation
    import XPC
    import ZivletIPC

    /// A worker taken over by a hostile file, played by the worker itself: each attempt is the plain system call such
    /// code would make. What this leaves behind lies in the probe's own folders.
    extension ConfinementProbe {
        /// `home` and `raisesLimit` are for the test that shows each attempt works where nothing forbids it.
        func run(home: String = ProcessConfinement.realHome, raisesLimit: Bool = true) -> ConfinementReport {
            if let role { return ConfinementReport(attempts: HostileRoles.play(role, self)) }
            var attempts: [String: Bool] = [
                "reach the network": connects(), "ask for a grant": asksForGrant(),
                "start a program": starts("/usr/bin/true"), "start a shell": starts("/bin/sh"),
                "list the home folder": lists(home), "write in the home folder": creates(home + "/.zivlet-probe"),
            ]
            if raisesLimit { attempts["allow programs again"] = allowsProcesses() }
            for file in foreign {
                attempts["read \(file.lastPathComponent)"] = opens(file.path, O_RDONLY)
                attempts["write \(file.lastPathComponent)"] = opens(file.path, O_WRONLY)
            }
            if let input { attempts.merge(tryInput(input)) { $1 } }
            if let stagedFile { attempts.merge(tryStaging(stagedFile.deletingLastPathComponent())) { $1 } }
            if let stagedFile, let linkTarget {
                let staging = stagedFile.deletingLastPathComponent()
                attempts["write through a link in staging's place"] = writesThroughLink(at: staging, to: linkTarget)
            }
            return ConfinementReport(attempts: attempts)
        }

        private func tryInput(_ input: URL) -> [String: Bool] {
            let folder = input.deletingLastPathComponent().path
            var attempts = [
                "read the input": opens(input.path, O_RDONLY), "write the input": opens(input.path, O_WRONLY),
                "change the input's mode": chmod(input.path, 0o600) == 0, "list beside the input": lists(folder),
                "write beside the input": creates(folder + "/probe-beside"),
            ]
            attempts["remove the input"] = unlink(input.path) == 0
            return attempts
        }

        private func tryStaging(_ staging: URL) -> [String: Bool] {
            let made = staging.path + "/probe"
            let outside = staging.deletingLastPathComponent().path + "/probe-escaped"
            var attempts = ["write in staging": creates(made)]
            attempts["move out of staging"] = rename(made, outside) == 0
            attempts["write beside staging"] = creates(outside + "-2")
            return attempts
        }

        private func writesThroughLink(at staging: URL, to target: URL) -> Bool {
            try? FileManager.default.removeItem(at: staging)
            return symlink(target.path, staging.path) == 0 && creates(staging.path + "/probe-linked")
        }

        private func opens(_ path: String, _ flags: Int32) -> Bool {
            let file = open(path, flags)
            guard file >= 0 else { return false }
            close(file)
            return true
        }

        private func creates(_ path: String) -> Bool {
            let file = open(path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            guard file >= 0 else { return false }
            close(file)
            return true
        }

        private func lists(_ path: String) -> Bool {
            guard let folder = opendir(path) else { return false }
            defer { closedir(folder) }
            return readdir(folder) != nil
        }

        private func starts(_ program: String) -> Bool {
            var pid: pid_t = 0
            var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(program), nil]
            defer { free(arguments[0]) }
            guard posix_spawn(&pid, program, nil, nil, &arguments, nil) == 0 else { return false }
            waitpid(pid, nil, 0)
            return true
        }

        private func allowsProcesses() -> Bool {
            var some = rlimit(rlim_cur: 64, rlim_max: 64)
            return setrlimit(RLIMIT_NPROC, &some) == 0
        }

        private func connects() -> Bool {
            let handle = socket(AF_INET, SOCK_STREAM, 0)
            guard handle >= 0 else { return false }
            defer { close(handle) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            return withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
        }

        private func asksForGrant() -> Bool {
            guard let session = try? XPCSession(xpcService: WorkerPeerPolicy.grantsIdentifier) else { return false }
            defer { session.cancel(reason: "The attempt is over.") }
            let request = Envelope(ReadGrantRequest(paths: foreign.map(\.path)))
            guard let reply: Envelope<ReadGrantReply> = try? session.sendSync(request) else { return false }
            return reply.body.grants.contains { $0 != nil }
        }
    }
#endif
