#if DEBUG
    import AppKit
    import ZivletCore
    import ZivletUI
    import os

    /// DEBUG `-ZivletArchiveDemo <folder>`: EXTRACT, LOCK on any files and UNLOCK through the app's own
    /// flows on files the script made in `<folder>`, with a scripted prompter answering for the sheet.
    /// `<folder>/steps.json` lists the steps (`ArchiveDemoStep`); the passwords are the lines of `<folder>/secret`, a 0600
    /// file deleted once read (`DemoSecrets`), so none is ever in argv or the environment. Each step writes `<step>.json`
    /// (the sheets asked for and the new items in the folder, by name) and logs the near-drop card's window; `done`
    /// marks the end.
    struct ArchiveDemo {
        static let flag = "-ZivletArchiveDemo"
        private static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "app")
        private static let poll = Duration.milliseconds(100)
        /// 30 s for a step's outputs.
        private static let maxPolls = 300
        private static let cardDelay = Duration.milliseconds(600)
        private static let reports: Set<String> = ["json", "log", "png"]

        /// The app's three ways in.
        struct Wirings {
            let extract: ExtractWiring
            let lockAny: LockAnyWiring
            let protect: ProtectWiring
        }

        let folder: URL

        static func parse(arguments: [String]) -> ArchiveDemo? {
            DemoFolder.parse(flag, arguments: arguments).map(ArchiveDemo.init(folder:))
        }

        @MainActor func run(_ wirings: Wirings) async {
            defer { DemoFolder.finish(folder) }
            guard let passwords = DemoSecrets.read(in: folder) else {
                return Self.logger.error("Archive demo: no secret file")
            }
            guard let steps = ArchiveDemoStep.load(from: folder, passwords: passwords.count) else {
                return Self.logger.error("Archive demo: steps refused")
            }
            for step in steps { await run(step, passwords: passwords, wirings) }
        }

        @MainActor private func run(_ step: ArchiveDemoStep, passwords: [String], _ wirings: Wirings) async {
            let before = names()
            let prompter = ScriptedPrompter(step.answers.map { $0.answer(passwords) })
            let files = step.files.map { folder.appending(path: $0) }
            let nowhere = BatchOrigin(point: nil)
            switch step.action {
            case .extract: _ = await wirings.extract.flow(from: nowhere, prompter: prompter).run(files, near: nil)
            case .lock: _ = await wirings.lockAny.flow(from: nowhere, prompter: prompter).run(files, near: nil)
            case .unlock: _ = await wirings.protect.flow(from: nowhere, prompter: prompter).run(files, near: nil)
            }
            // A batch without a password is only started, not awaited.
            for _ in 0..<Self.maxPolls where names().subtracting(before).count < step.outputs {
                try? await Task.sleep(for: Self.poll)
            }
            try? await Task.sleep(for: Self.cardDelay)
            let report: [String: Any] = [
                "asked": prompter.modes, "outputs": names().subtracting(before).sorted(),
            ]
            DemoFolder.write(report, named: step.name, in: folder, logger: Self.logger)
            if let card = ShotFrame.visible(HUDWindow.self) { ShotFrame.log("Archive demo", card, logger: Self.logger) }
        }

        /// What the folder holds, without hidden items and the demo's own reports.
        private func names() -> Set<String> {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return Set(
                names.filter { !$0.hasPrefix(".") && !Self.reports.contains(($0 as NSString).pathExtension) })
        }
    }

    /// One step of `steps.json`: a name (lower-case letters, digits and dashes), what is done, the folder's items to drop
    /// by name, the answers the sheets get in order (as in `ProtectDemoStep`) and how many new items to wait for.
    struct ArchiveDemoStep: Decodable {
        enum Action: String, Decodable { case extract, lock, unlock }

        static let maxSteps = 12
        static let maxFiles = 20
        static let maxAnswers = 6

        let name: String
        let action: Action
        let files: [String]
        let answers: [ProtectDemoStep.Answer]
        let outputs: Int

        static func load(from folder: URL, passwords: Int) -> [ArchiveDemoStep]? {
            guard let data = try? Data(contentsOf: folder.appending(path: "steps.json")),
                let steps = try? JSONDecoder().decode([ArchiveDemoStep].self, from: data),
                (1...maxSteps).contains(steps.count)
            else { return nil }
            return steps.allSatisfy { $0.isValid(passwords: passwords) } ? steps : nil
        }

        private func isValid(passwords: Int) -> Bool {
            name.range(of: "^[a-z0-9-]{1,32}$", options: .regularExpression) != nil
                && (1...Self.maxFiles).contains(files.count)
                && files.allSatisfy { !$0.isEmpty && !$0.contains("/") && !$0.hasPrefix(".") }
                && answers.count <= Self.maxAnswers && (0...Self.maxFiles).contains(outputs)
                && answers.allSatisfy { $0.indices.allSatisfy { (0...passwords).contains($0) } }
        }
    }
#endif
