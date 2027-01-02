import AppKit
import EngineVision
import ZivletActions
import ZivletBox
import ZivletCore
import ZivletRuntime
import ZivletSettings
import ZivletTrigger
import ZivletTriggerHost
import ZivletUI
import ZivletWheel
import ZivletWheelCore
import os

/// Composition root only: builds the trigger host, the wheel, the conversion service, the result
/// HUD, the notch island (one reader, one set of hosts, one Notch HUD), the actions, the Drop Box and the status menu,
/// and wires them. A drop on a conversion slice starts a batch; a
/// drop on an action petal runs the action.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Debug builds only: `-ZivletFlagsMonitor YES` adds the global `flagsChanged` monitor (off by
    /// default). Its permission behaviour is unknown, so Release never reads the default.
    static let flagsMonitorKey = "ZivletFlagsMonitor"
    static let quitLimit = Duration.seconds(2)
    /// A Move, Copy to… or their Undo stops at once, but a slow drive still has to save and clean up. One that no
    /// longer answers must not keep the Mac from shutting down.
    static let transferQuitLimit = Duration.seconds(60)
    /// At launch the text warm-up waits, so it never competes with starting up.
    static let warmUpDelay = Duration.seconds(20)

    let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "app")
    /// One worker for conversions and Copy Text: one session, one process identity for Vision.
    let worker = WorkerSelection.standard()
    /// Scanned pages of a PDF converted to text are read with Copy Text's languages, and the card says so while Copy
    /// Text's one-time preparation has not run.
    lazy var conversions: ConversionService = .standard(
        worker: worker,
        recognitionLanguages: { [weak self] in await self?.tools.recognitionLanguages() ?? [.english] },
        recognitionIsPrepared: { [weak self] in await self?.tools.recognitionIsPrepared() ?? true })
    private let undoHistory = UndoHistory()
    let island = IslandWiring()
    lazy var conversion = ConversionWiring(
        conversions: conversions, undoHistory: undoHistory, menu: menu, notch: island.hud,
        revealsResults: { [weak self] in self?.settings.revealsResults ?? false },
        defaultRoute: { [weak self] in self?.defaultRoute ?? .nearDrop }
    ) { [weak self] batch in
        await self?.undo(batch) ?? UndoReply(message: "This can no longer be undone.", canRetry: false)
    }
    private lazy var settings = SettingsWiring(conversions: conversions)
    private let updater = UpdaterWiring()
    private lazy var finder = FinderWiring { [weak self] selection in
        self?.handle(selection, near: NSEvent.mouseLocation)
    }
    lazy var settingsWindow = SettingsWindowWiring(
        store: settings.store, conversions: conversions, displays: island.reader,
        checkForUpdates: updater.checkForUpdates, boxStorage: { [weak self] in self?.box.controller.storageBytes ?? 0 },
        emptyBoxStorage: { [weak self] in self?.box.controller.emptyStorage() }
    ) {
        [weak self] in self?.trigger?.trace.lines ?? []
    }
    lazy var box = BoxWiring(
        settings: { [weak self] in self?.settings.settings.box ?? BoxGroup() }, ports: boxPorts,
        actions: BoxActions(service: boxService))
    lazy var actions = ActionWiring(
        undoHistory: undoHistory, notch: island.hud, route: { [weak self] in self?.defaultRoute ?? .nearDrop },
        box: box.adding, terminalID: { [weak self] in self?.settings.terminalID ?? "" }
    ) { [weak self] batch in
        await self?.undo(batch) ?? UndoReply(message: "This can no longer be undone.", canRetry: false)
    }
    lazy var tools = ToolWiring(
        text: TextService(selection: worker), actions: actions, store: settings.store, clipboard: Self.toolClipboard())
    lazy var toolWindows = ToolWindowWiring(actions: actions)
    lazy var passwords = PasswordWiring(toolWindows: toolWindows)
    lazy var protect = ProtectWiring(
        conversions: conversions, prompter: passwords.prompter,
        present: { [weak self] result, point in self?.actions.present(result, near: point) }
    ) { [weak self] origin in
        self?.conversion.expectBatch(from: origin)
    }
    lazy var pdfTools = PDFToolWiring(
        conversions: conversions, prompter: passwords.prompter,
        present: { [weak self] result, point in self?.actions.present(result, near: point) }
    ) { [weak self] origin in
        self?.conversion.expectBatch(from: origin)
    }
    lazy var lockAny = LockAnyWiring(
        conversions: conversions, prompter: passwords.prompter,
        present: { [weak self] result, point in self?.actions.present(result, near: point) }
    ) { [weak self] origin in
        self?.conversion.expectBatch(from: origin)
    }
    lazy var extract = ExtractWiring(
        conversions: conversions, prompter: passwords.prompter,
        present: { [weak self] result, point in self?.actions.present(result, near: point) }
    ) { [weak self] origin in
        self?.conversion.expectBatch(from: origin)
    }
    lazy var codes = CodeWiring(
        codes: CodeService(selection: worker), actions: actions, toolWindows: toolWindows,
        clipboard: Self.codeClipboard())
    private var trigger: TriggerHost?
    var wheel: WheelController?
    private lazy var menu = MenuWiring(settings: settings.store, undoHistory: undoHistory, island: island)
    private lazy var onboarding = OnboardingWiring(store: settings.store)
    private lazy var coach = CoachWiring(store: settings.store)
    #if DEBUG
        private let debugHUD = DebugHUD()
        private let boxFlags = BoxShots.flags()
        private var boxPreview: BoxPreviewPanel?
        private var dragTraces: DragTraceRecorder?
        private let boxBusyDemo = BoxBusyDemo.parse()
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        ResourceLimits.raiseOpenFiles()
        reapOrphans()
        let reader = DragPayloadReader()
        let wheel = WheelController(
            reader: reader, feedback: settings.feedback,
            appearance: { [settings] in WheelAppearance.current(settings: settings.wheelTheme) })
        let config = settings.settings.trigger.config
        let trigger = TriggerHost(
            config: config,
            reader: SystemInputReader(pointerInsideWheel: { [weak wheel] in wheel?.isPointerInside ?? false }),
            scheduler: SystemTriggerScheduler(),
            listensToFlagsChanged: Self.debugFlagsMonitorEnabled(),
            probe: { count in await reader.summary(changeCount: count) })
        trigger.onWheelEffect = { [weak wheel, coach, island, box] effect in
            guard let wheel else { return }
            island.wheel(effect)
            box.wheel(effect)
            wheel.apply(effect)
            coach.observe(effect, wheel: wheel)
        }
        wheel.onDragEnded = { [weak trigger] in trigger?.receive(.dropHandled) }
        wheel.delegate = self
        updater.start(with: settings.settings.updates)
        settings.updater = updater
        wireMenu(wheel)
        self.wheel = wheel
        self.trigger = trigger
        settings.attach(trigger)
        #if DEBUG
            dragTraces = DragTraceRecording.start(trigger: trigger, displays: island.reader)
        #endif
        conversion.start()
        conversion.onRetry = { [weak self] retry, origin in self?.retry(retry, from: origin) }
        toolWindows.pdfContent = { [weak self] tool, urls, point in
            self?.pdfTools.content(for: tool, urls: urls, near: point)
        }
        tools.prompter = passwords.prompter
        codes.prompter = passwords.prompter
        startBox(trigger)
        ProcessInfo.processInfo.disableAutomaticTermination("Watching drag gestures")
        onboarding.onFinished = { [weak self] in self?.tools.startWarmUpIfNeeded() }
        settingsWindow.hindiAvailable = { [weak self] in self?.tools.hindiAvailable }
        Task {
            wheel.capabilities = CapabilitySnapshot(
                unavailableTargets: await conversions.unavailableTargets(),
                unavailableActions: ActionWiring.unavailableActions, availablePairs: await conversions.availablePairs())
            finder.start(capabilities: wheel.capabilities)
            await wheel.prewarm()
            launchDemoIfRequested()
            onboarding.showIfNeeded()
            tools.startWarmUpIfNeeded(after: Self.warmUpDelay)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        trigger?.stop()
        box.quit()
    }

    /// The Drop Box: results go where the placement says; the panel comes back as it was; the notch
    /// tray joins the island and the trigger's live samples.
    private func startBox(_ trigger: TriggerHost) {
        box.present = { [weak self] result, point in
            self?.actions.present(result, near: point)
            self?.menu.refreshRecent()  // a Move or Copy to… from the box adds to Recent Results
        }
        box.start()
        box.startTray(island: island, trigger: trigger)
        #if DEBUG
            boxPreview = BoxShots.run(
                boxFlags, controller: box.controller, finish: BoxFinish.resolve(island.finishSettingsNow))
            if let demo = boxBusyDemo {
                let present = box.present
                box.present = { result, point in
                    present(result, point)
                    demo.received(result)
                }
                Task { [weak self] in
                    guard let self else { return }
                    await demo.run(box: self.box) { [weak self] batch in
                        await self?.undo(batch) ?? UndoReply(message: "This can no longer be undone.", canRetry: false)
                    }
                }
            }
        #endif
    }

    /// The standard stores; Debug demos and previews use their own. Move to Trash from the box is
    /// recorded in the same undo history as every other action.
    private var boxPorts: BoxPorts {
        #if DEBUG
            (boxBusyDemo?.ports() ?? BoxShots.ports(boxFlags)).with(undoHistory: undoHistory)
        #else
            BoxPorts.standard().with(undoHistory: undoHistory)
        #endif
    }

    /// Move to… and Copy to… from the box; the DEBUG busy demo answers the folder question itself and paces the run.
    private var boxService: ActionService {
        #if DEBUG
            if let boxBusyDemo { return boxBusyDemo.service(undoHistory: undoHistory) }
        #endif
        return ActionService(undoHistory: undoHistory)
    }

    /// Opening Zivlet again while it runs (Finder, Spotlight) opens Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    /// Quit: cancel running jobs, wait up to 2 s for their cleanup and until no item is half moved, then let
    /// AppKit terminate.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            async let transfersEnded = TransferGate.shared.close(within: Self.transferQuitLimit)
            let stopped = await conversions.shutdown(within: Self.quitLimit)
            if !stopped { logger.error("Quit: jobs still stopping after 2 s; the orphan reaper cleans up next launch") }
            if await !transfersEnded { logger.error("Quit: a drive doesn't answer; its copy goes next launch") }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// The general pasteboard; the DEBUG Copy Text demo writes to its own, so the person's clipboard is left alone.
    private static func toolClipboard() -> ClipboardAction {
        #if DEBUG
            if CopyTextDemo.isRequested { return ClipboardAction(pasteboard: CopyTextDemo.pasteboard) }
        #endif
        return ClipboardAction()
    }

    /// The general pasteboard; the DEBUG Read QR demo copies to its own, so the person's clipboard is left alone.
    private static func codeClipboard() -> ClipboardAction {
        #if DEBUG
            if CodeToolModel.demoDirectory(arguments: ProcessInfo.processInfo.arguments) != nil {
                return ClipboardAction(pasteboard: NSPasteboard(name: NSPasteboard.Name("app.zivlet.qr-demo")))
            }
        #endif
        return ClipboardAction()
    }

    /// Always false in Release, so no shipped build can install a key-class global monitor (no TCC prompt).
    private static func debugFlagsMonitorEnabled() -> Bool {
        #if DEBUG
            UserDefaults.standard.bool(forKey: flagsMonitorKey)
        #else
            false
        #endif
    }

    /// First at launch, before anything can start a job: the reaper acts only on the records there are now.
    private func reapOrphans() {
        HiddenCopyRecords().removeLeftovers()
        OrphanReaper().reapInBackground { [logger] report in
            guard report.killed + report.removedFiles > 0 else { return }
            logger.notice("Cleaned up after a previous crash: \(report.killed) helpers, \(report.removedFiles) files")
        }
    }

    private func wireMenu(_ wheel: WheelController) {
        menu.handlers = MenuHandlers(
            cancel: { [conversions] batch in Task { await conversions.cancel(batch) } },
            undo: { [weak self] batch in
                Task {
                    guard let self else { return }
                    self.actions.announce(await self.undo(batch).message)
                }
            },
            settings: { [weak self] in self?.settingsWindow.show() },
            practice: { [weak self] in self?.onboarding.show(.practiceConvert) },
            showDropBox: { [weak self] in self?.box.show() },
            checkForUpdates: updater.checkForUpdates)
        menu.install(wheel: wheel)
        actions.onFinished = { [menu] in menu.refreshRecent() }
    }

    /// The presenter a new batch or action goes to: the override or the setting, resolved for this Mac, and
    /// near the drop while the island has no display to draw on.
    private var defaultRoute: HUDRoute {
        settings.defaultRoute(hasBuiltInNotch: island.hasBuiltInNotch).usable(islandHasDisplay: island.canShow)
    }

    /// Undo for conversions, Moves, copies and the Drop Box's Clear and Move to Trash alike (a box trash gets its
    /// items back once the files are back); the reply is the sentence the HUD shows.
    func undo(_ batch: BatchID) async -> UndoReply {
        if box.controller.undoClear(batch) { return UndoReply(message: BoxWiring.restoredMessage, canRetry: false) }
        guard let result = await undoHistory.undo(batch) else {
            return UndoReply(message: "This can no longer be undone.", canRetry: false)
        }
        logger.notice(
            "Undo: \(result.trashed.count) trashed, \(result.restored.count) moved back, \(result.skipped.count) left in place"
        )
        box.controller.trashUndone(batch, restored: result.restored)
        menu.refreshRecent()
        return UndoReply(message: result.message, canRetry: result.canRetry, removed: result.trashed)
    }

    /// The drop path, shared by real drops and the DEBUG demo. The batch is returned only for a conversion that starts
    /// at once; files that may be locked are looked at first and can become several batches.
    @discardableResult
    func handle(_ selection: WheelSelection, near point: CGPoint?) -> Task<BatchID, Never>? {
        logger.notice("Wheel selection: \(selection.summary(), privacy: .public)")
        if onboarding.receive(selection) { return nil }
        if case .action(.lock) = selection.target {
            lockAny.run(selection.urls, from: BatchOrigin(point: point))
            return nil
        }
        if case .action(let action) = selection.target {
            actions.run(action, urls: selection.urls, optionHeld: selection.optionHeld, near: point)
            return nil
        }
        if case .tool(.protect) = selection.target {
            protect.run(selection.urls, near: point)
            return nil
        }
        if case .tool(.archiveUnpack) = selection.target {
            extract.run(selection.urls, from: BatchOrigin(point: point))
            return nil
        }
        if case .tool(let tool) = selection.target {
            if pdfTools.run(tool, urls: selection.urls, optionHeld: selection.optionHeld, near: point) { return nil }
            if tools.run(tool, urls: selection.urls, optionHeld: selection.optionHeld, near: point) != nil {
                return nil
            }
            if codes.run(tool, urls: selection.urls, near: point) != nil { return nil }
            if toolWindows.open(tool, urls: selection.urls, near: point) { return nil }
        }
        guard case .convert(let format) = selection.target else {
            #if DEBUG
                debugHUD.show(selection.summary())
            #endif
            return nil
        }
        if pdfTools.convert(selection.urls, to: format, near: point) { return nil }
        return conversion.convert(selection.urls, to: format, near: point)
    }

    /// A failed card's Retry, each kind through the flow that asks for its passwords again.
    private func retry(_ retry: BatchRetry, from origin: BatchOrigin) {
        switch retry {
        // A failed lock of any files asks again for its archives, not for the files in place.
        case .protect(let retry) where !retry.archives.isEmpty: lockAny.retry(retry, from: origin)
        case .protect(let retry): protect.retry(retry, from: origin)
        case .extract(let archives): extract.run(archives, from: origin)
        case .conversion, .tool: pdfTools.retry(retry, from: origin)
        }
    }
}

extension AppDelegate: WheelControllerDelegate {
    func wheelController(_ controller: WheelController, didSelect selection: WheelSelection) {
        handle(selection, near: NSEvent.mouseLocation)
    }
}
