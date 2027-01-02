import AppKit
import ZivletRuntime
import ZivletUI
import ZivletWheel
import ZivletWheelCore

extension AppDelegate {
    /// DEBUG: `-ZivletDemoWheel <mode> [-ZivletDemoRepeat <n>]` shows the wheel without a drag (n times);
    /// `-ZivletDemoConvert <path> <format> [-ZivletDemoCancelAfter <ms>]` runs the drop path for one file, and
    /// `-ZivletDemoAction <path> <action> [-ZivletDemoOption YES]` runs Copy, Copy Path or Terminal,
    /// `-ZivletWorkerSmoke <folder>` runs the worker smoke (`WorkerSmoke`), `-ZivletCopyTextDemo <folder>` runs Copy
    /// Text (`CopyTextDemo`), `-ZivletTextStates <state>` shows one Copy Text state (`TextShots`),
    /// `-ZivletPasswordStates <state>` one password sheet state (`PasswordShots`), `-ZivletProtectDemo <folder>` runs
    /// LOCK · UNLOCK (`ProtectDemo`), `-ZivletLockedInputDemo <folder>` runs Copy Text on a locked PDF
    /// (`LockedInputDemo`), `-ZivletToolStates <state>` shows one tool state (`ToolShots`), `-UITestFixture <dir>
    /// [-UITestMode tools -UITestTool <tool>]` serves the UI tests, `-ZivletQRDemo <dir>` runs READ QR on the folder's
    /// files (`QRDemo`), `-ZivletBoxBusyDemo <folder>` cancels a box Move and undoes it (`BoxBusyDemo`, started with
    /// the box), and `-ZivletIslandPreview <state>` puts a made-up job on the notch island, so end-to-end checks need
    /// no drag. The island preview alone also exists in the CPU measurement build (`ZIVLET_ISLAND_PREVIEW`); a shipped
    /// Release build has none of these.
    func launchDemoIfRequested() {
        #if DEBUG
            do {
                let arguments = ProcessInfo.processInfo.arguments
                if let scenario = try DemoScenario.parse(arguments: arguments) { showDemo(scenario) }
                if let pane = SettingsPane.demo(arguments: arguments) { settingsWindow.show(pane) }
                if let dir = UITestFixture.directory(arguments: arguments) {
                    try runUITestFixture(dir, arguments: arguments)
                }
                if let demo = try DemoConversion.parse(arguments: arguments) { runDemo(demo) }
                if let smoke = WorkerSmoke.parse(arguments: arguments) {
                    Task {
                        await smoke.run()
                        // From a run-loop timer, not from this task or a main-queue block: terminate waits in a
                        // nested event loop for the quit task, which needs the main queue free.
                        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
                    }
                }
                if let demo = CopyTextDemo.parse(arguments: arguments) {
                    Task {
                        await demo.run(tools: tools)
                        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
                    }
                }
                try launchToolDemos(arguments)
                if let demo = try DemoAction.parse(arguments: arguments) {
                    let selection = WheelSelection(
                        mode: .actions, target: .action(demo.action), urls: [demo.url], optionHeld: demo.optionHeld)
                    handle(selection, near: nil)
                }
            } catch {
                logger.error("Demo arguments refused: \(String(describing: error), privacy: .private)")
            }
        #endif
        launchIslandPreviewIfRequested()
    }

    #if DEBUG || ZIVLET_ISLAND_PREVIEW
        private func launchIslandPreviewIfRequested() {
            do {
                if let preview = try IslandPreview.parse(arguments: ProcessInfo.processInfo.arguments) {
                    try runIslandPreview(preview)
                }
            } catch {
                logger.error("Island preview refused: \(String(describing: error), privacy: .private)")
            }
        }

        /// Shows the preview's jobs (or its action) on the Notch HUD, shows the details and opens its card after a
        /// second when the state asks, and feeds `.progress` and `.fastProgress` a new snapshot ten times a second
        /// until the app quits.
        private func runIslandPreview(_ preview: IslandPreview) throws {
            let hud = island.hud
            let snapshots = try preview.snapshots()
            logger.notice("Island preview: \(preview.rawValue, privacy: .public)")
            for snapshot in snapshots {
                hud.prepare(near: nil)
                hud.show(snapshot)
            }
            if let action = preview.action { hud.show(action, near: nil) }
            // Show Details before the island opens, so the card is measured with its details from the start.
            if preview.showsDetails, let first = snapshots.first { hud.press(.showDetails, on: first.batch) }
            if preview.opens {
                Task { [island] in
                    guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                    island.hosts.expandRequested()
                }
            }
            guard let tick = preview.tick, let first = snapshots.first else { return }
            Task { [logger] in
                var step = 0
                while (try? await Task.sleep(for: tick)) != nil {
                    step += 1
                    do {
                        hud.show(try preview.advanced(first, step: step))
                    } catch {
                        return logger.error("Island preview stopped: \(String(describing: error), privacy: .private)")
                    }
                }
            }
        }
    #else
        private func launchIslandPreviewIfRequested() {}
    #endif

    #if DEBUG
        /// The tool demos and screenshots: LOCK · UNLOCK, a locked PDF in Copy Text, Read QR, and the states of the
        /// password sheet, the tool window, the protect cards and Copy Text.
        private func launchToolDemos(_ arguments: [String]) throws {
            if let demo = ProtectDemo.parse(arguments: arguments) {
                Task { await demo.run(protect: protect, pdfTools: pdfTools) }
            }
            if let demo = ArchiveDemo.parse(arguments: arguments) {
                Task { await demo.run(.init(extract: extract, lockAny: lockAny, protect: protect)) }
            }
            if let demo = LockedInputDemo.parse(arguments: arguments) {
                Task {
                    await demo.run(tools: tools)
                    NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
                }
            }
            if let shot = ToolShots.parse(arguments: arguments) {
                let launch = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
                let atNotch = PlacementOverride.parse(launch) == .notch
                ToolShots.run(shot, toolWindows: toolWindows, island: island, conversion: conversion, atNotch: atNotch)
            }
            if let state = PasswordShots.parse(arguments: arguments) {
                PasswordShots.run(state, toolWindows: toolWindows)
            }
            if let state = TextShots.parse(arguments: arguments) {
                TextShots.run(state, island: island, actions: actions, tools: tools)
            }
            if let dir = CodeToolModel.demoDirectory(arguments: arguments) {
                let urls = try UITestFixture.files(in: dir)
                QRDemo.observe(codes, folder: dir)
                handle(WheelSelection(mode: .tools, target: .tool(.qrScan), urls: urls), near: nil)
            }
        }

        /// Shows the demo wheel `repeats` times, 200 ms shown and 200 ms hidden each, for the bench.
        private func showDemo(_ scenario: DemoScenario) {
            guard scenario.repeats > 1 else {
                wheel?.showDemo(scenario)
                return
            }
            Task { [weak self] in
                let gap = Duration.milliseconds(200)
                for index in 0..<scenario.repeats {
                    if index > 0 {
                        self?.wheel?.hide()
                        guard (try? await Task.sleep(for: gap)) != nil else { return }  // cancelled: stop
                    }
                    self?.wheel?.showDemo(scenario)
                    guard (try? await Task.sleep(for: gap)) != nil else { return }
                }
            }
        }

        /// The UI test's fixture: the result card, or with `-UITestMode tools` the named tool run on the
        /// folder's files through the drop path.
        private func runUITestFixture(_ dir: URL, arguments: [String]) throws {
            guard try UITestFixture.mode(arguments: arguments) == .tools else {
                return conversion.hud.show(try UITestFixture.snapshot(in: dir))
            }
            guard let tool = try UITestFixture.tool(arguments: arguments) else {
                throw UITestFixtureError.missingValue(UITestFixture.toolFlag)
            }
            handle(WheelSelection(mode: .tools, target: .tool(tool), urls: try UITestFixture.files(in: dir)), near: nil)
        }

        private func runDemo(_ demo: DemoConversion) {
            let selection = WheelSelection(mode: .convert, target: .convert(demo.target), urls: [demo.url])
            guard let started = handle(selection, near: nil), let delay = demo.cancelAfter else { return }
            Task { [conversions] in
                let batch = await started.value
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return  // only cancellation of this demo task ends the sleep early
                }
                await conversions.cancel(batch)
            }
        }
    #endif
}
