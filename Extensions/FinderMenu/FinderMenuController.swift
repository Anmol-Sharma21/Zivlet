import AppKit
import FinderSync
import ZivletCore
import ZivletFinderMenu
import ZivletWheelCore
import os

/// Finder's right-click menu and toolbar button. It makes new files and folders itself, so they work while Zivlet is
/// closed; a conversion, tool or action is left in the inbox for the app, which is opened when it is not running.
/// The whole-disk menu, the volume polling and the blank templates follow MacNewFile (GPL-3.0,
/// THIRD_PARTY_NOTICES.md); files are made with Foundation, never through a script.
final class FinderMenuController {
    private static let appID = "app.zivlet.Zivlet"
    /// Zivlet.app/Contents/PlugIns/ZivletFinder.appex
    private static let appURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    /// Finder Sync reports no volume changes to an extension, so the list is read again at this interval.
    private static let volumeInterval: TimeInterval = 3
    private static let iconOpacity = 0.85
    private static let iconSize: CGFloat = 11

    private let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "finder")
    private let inbox = FinderInbox.standard()
    private let maker = NewItemMaker(templates: Bundle.main.resourceURL ?? Bundle.main.bundleURL)
    private var commands = FinderCommandTable()
    private var volumeTimer: Timer?

    init() {
        watchVolumes()
        volumeTimer = Timer.scheduledTimer(withTimeInterval: Self.volumeInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchVolumes() }
        }
    }

    private func watchVolumes() {
        let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil, options: .skipHiddenVolumes)
        let folders = Set([URL(filePath: "/", directoryHint: .isDirectory)] + (mounted ?? []))
        let controller = FIFinderSyncController.default()
        if controller.directoryURLs != folders { controller.directoryURLs = folders }
    }

    // MARK: - Menu

    func menu(for kind: FIMenuKind) -> NSMenu? {
        let state = inbox.state()
        let entries = places(for: kind).flatMap { FinderMenuModel.entries(for: $0, state: state) }
        commands.beginMenu()
        return entries.isEmpty ? nil : makeMenu(entries)
    }

    /// The toolbar button offers both: new items in the window's folder, and Zivlet for what is selected there.
    private func places(for kind: FIMenuKind) -> [FinderMenuPlace] {
        let controller = FIFinderSyncController.default()
        let folder = controller.targetedURL()
        let items = (controller.selectedItemURLs() ?? []).map(Self.item)
        switch kind {
        case .contextualMenuForContainer: return folder.map { [.folder($0)] } ?? []
        case .contextualMenuForItems: return [.items(items)]
        case .toolbarItemMenu:
            return (folder.map { [.toolbar($0)] } ?? []) + [.items(items.filter { $0.item.kind != .folder })]
        default: return []
        }
    }

    private static func item(_ url: URL) -> FinderItem {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .volumeIsLocalKey])
        let kind: SelectionItemKind =
            values?.isDirectory == true ? (values?.isPackage == true ? .package : .folder) : .file
        let format = kind == .folder ? nil : FormatRegistry.standard.formatID(fileName: url.lastPathComponent)
        return FinderItem(url: url, item: SelectionItem(format, kind: kind, isLocal: values?.volumeIsLocal ?? false))
    }

    private func makeMenu(_ entries: [FinderMenuEntry]) -> NSMenu {
        let menu = NSMenu()
        for entry in entries {
            let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            item.image = entry.symbolName.flatMap(Self.icon)
            if let command = entry.command {
                item.action = #selector(FinderMenu.choose(_:))
                item.tag = commands.add(command)
            }
            if !entry.children.isEmpty { item.submenu = makeMenu(entry.children) }
            menu.addItem(item)
        }
        return menu
    }

    /// Finder draws an extension's symbol as plain black instead of tinting it, so the colour, size and weight of
    /// Finder's own menu icons are set here, for the current appearance.
    private static func icon(_ symbolName: String) -> NSImage? {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let colour = (isDark ? NSColor.white : .black).withAlphaComponent(iconOpacity)
        return NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [colour])))
    }

    // MARK: - Commands

    func run(tag: Int) {
        guard let command = commands[tag] else { return }
        switch command {
        case .newFolder(let folder): make { maker throws(NewItemError) in try maker.makeFolder(in: folder) }
        case .newFile(let kind, let folder): make { maker throws(NewItemError) in try maker.makeFile(kind, in: folder) }
        case .newNamedFile(let folder): askForName(in: folder)
        case .zivlet(let selection): send(selection)
        }
    }

    private func make(_ create: (NewItemMaker) throws(NewItemError) -> URL) {
        do {
            select(try create(maker))
        } catch {
            logger.error("New item not made: \(error.rawValue, privacy: .public)")
            show(NewItemCopy.message(error))
        }
    }

    /// Selects the new item so Return renames it. Not on the Desktop, where Finder would open a window for it.
    private func select(_ url: URL) {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        guard !parent.hasSuffix("/Desktop") else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func askForName(in folder: URL) {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "notes.json"
        field.setAccessibilityLabel("File name")
        let alert = NSAlert()
        alert.messageText = "New File"
        alert.informativeText = "Type a name with any extension."
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard present(alert) == .alertFirstButtonReturn else { return }
        let name = field.stringValue
        make { maker throws(NewItemError) in try maker.makeFile(named: name, in: folder) }
    }

    private func send(_ selection: WheelSelection) {
        do {
            try inbox.send(selection)
        } catch FinderInboxError.tooManyItems {
            return show("Too many items at once. Select fewer and try again.")
        } catch {
            logger.error("Request not written: \(String(describing: error), privacy: .private)")
            return show("Zivlet couldn't be reached. Open Zivlet and try again.")
        }
        DistributedNotificationCenter.default().postNotificationName(
            FinderInbox.notification, object: nil, userInfo: nil, deliverImmediately: true)
        guard NSRunningApplication.runningApplications(withBundleIdentifier: Self.appID).isEmpty else { return }
        Task {
            do {
                _ = try await NSWorkspace.shared.openApplication(
                    at: Self.appURL, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                logger.error("Zivlet not opened: \(String(describing: error), privacy: .private)")
                show("Zivlet couldn't be opened.")
            }
        }
    }

    private func show(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        present(alert)
    }

    /// Finder stays the active app, as an extension cannot take its place; a non-activating panel gets the keyboard
    /// all the same, so a name can be typed at once.
    @discardableResult private func present(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.icon = NSWorkspace.shared.icon(forFile: Self.appURL.path)
        alert.window.styleMask.insert(.nonactivatingPanel)
        alert.window.level = .modalPanel
        return alert.runModal()
    }
}
