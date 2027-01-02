import AppKit
import FinderSync

/// The extension's principal class. `FIFinderSync` belongs to no actor, so this only carries Finder's calls to the
/// main actor, where `FinderMenuController` does the work. Finder sends a clicked item's action here by name.
@objc(FinderMenu)
nonisolated final class FinderMenu: FIFinderSync {
    private let controller: FinderMenuController

    override init() {
        controller = Self.onMain { FinderMenuController() }
        super.init()
    }

    override var toolbarItemName: String { "Zivlet" }
    override var toolbarItemToolTip: String { "New files and folders, and Zivlet's tools" }
    override var toolbarItemImage: NSImage {
        NSImage(systemSymbolName: "plus", accessibilityDescription: "Zivlet") ?? NSImage()
    }

    override func menu(for kind: FIMenuKind) -> NSMenu? {
        nonisolated(unsafe) var menu: NSMenu?  // made on the main actor, then only handed to Finder
        Self.onMain { [controller] in menu = controller.menu(for: kind) }
        return menu
    }

    @objc func choose(_ sender: NSMenuItem) {
        let tag = Self.onMain { [sender = UncheckedItem(item: sender)] in sender.item.tag }
        // Not a main-actor task: a dialog open inside one would hold the main queue, and with it Finder's next menu.
        RunLoop.main.perform { [controller] in MainActor.assumeIsolated { controller.run(tag: tag) } }
    }

    private struct UncheckedItem: @unchecked Sendable { let item: NSMenuItem }

    private static func onMain<Value: Sendable>(_ work: @MainActor () -> Value) -> Value {
        guard !Thread.isMainThread else { return MainActor.assumeIsolated(work) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
    }
}
