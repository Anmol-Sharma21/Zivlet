import Foundation
import ZivletCore
import ZivletWheelCore

/// What the app can run now, published by the app for the extension: the engines' conversions and the built tools.
public struct FinderMenuState: Sendable, Equatable, Codable {
    public let capabilities: CapabilitySnapshot
    public let tools: Set<ToolID>

    public init(capabilities: CapabilitySnapshot, tools: Set<ToolID>) {
        self.capabilities = capabilities
        self.tools = tools
    }
}

/// One selected item in Finder.
public struct FinderItem: Sendable, Equatable {
    public let url: URL
    public let item: SelectionItem

    public init(url: URL, item: SelectionItem) {
        self.url = url
        self.item = item
    }
}

/// Where the person clicked: empty space in a folder, Zivlet's toolbar button, or the selected items.
public enum FinderMenuPlace: Sendable, Equatable {
    case folder(URL)
    case toolbar(URL)
    case items([FinderItem])
}

public enum FinderCommand: Sendable, Equatable {
    case newFolder(URL)
    case newFile(NewFileKind, URL)
    case newNamedFile(URL)
    case zivlet(WheelSelection)
}

public struct FinderMenuEntry: Sendable, Equatable {
    public let title: String
    public let symbolName: String?
    public let command: FinderCommand?
    public let children: [FinderMenuEntry]

    init(_ title: String, symbol: String? = nil, command: FinderCommand? = nil, children: [FinderMenuEntry] = []) {
        self.title = title
        symbolName = symbol
        self.command = command
        self.children = children
    }
}

/// Finder's right-click menu: new items where a folder is clicked, and Zivlet's conversions, tools and actions for
/// the selected items, from the same slices the wheel shows.
public enum FinderMenuModel {
    /// `state` is nil until the app has run once; until then only new items are offered.
    public static func entries(for place: FinderMenuPlace, state: FinderMenuState?) -> [FinderMenuEntry] {
        switch place {
        case .folder(let folder):
            return [newFile(in: folder)]  // Finder's own New Folder is in the same menu
        case .toolbar(let folder):
            return [newFolder(in: folder), newFile(in: folder)]
        case .items(let items):
            let inside = items.count == 1 && items[0].item.kind == .folder
            let new =
                inside
                ? [newFolder(in: items[0].url, suffix: " Inside"), newFile(in: items[0].url, suffix: " Inside")] : []
            return new + (state.map { zivlet(items, state: $0) } ?? [])
        }
    }

    private static func newFolder(in folder: URL, suffix: String = "") -> FinderMenuEntry {
        FinderMenuEntry("New Folder" + suffix, symbol: "folder", command: .newFolder(folder))
    }

    private static func newFile(in folder: URL, suffix: String = "") -> FinderMenuEntry {
        let kinds = NewFileKind.allCases.map { kind in
            FinderMenuEntry(kind.title, command: .newFile(kind, folder))
        }
        let other = FinderMenuEntry("Other…", command: .newNamedFile(folder))
        return FinderMenuEntry("New File" + suffix, symbol: "doc", children: kinds + [other])
    }

    private static func zivlet(_ items: [FinderItem], state: FinderMenuState) -> [FinderMenuEntry] {
        let urls = items.map(\.url)
        func slices(_ mode: WheelMode) -> [WheelSlice] {
            SliceBuilder().content(for: mode, items: items.map(\.item), capabilities: state.capabilities).slices
        }
        func entry(_ slice: WheelSlice, _ mode: WheelMode) -> FinderMenuEntry {
            FinderMenuEntry(
                title(slice), symbol: slice.symbolName,
                command: .zivlet(WheelSelection(mode: mode, target: slice.target, urls: urls)))
        }
        let conversions = slices(.convert).map { entry($0, .convert) }
        let convert =
            conversions.isEmpty
            ? [] : [FinderMenuEntry("Convert to", symbol: "arrow.triangle.2.circlepath", children: conversions)]
        let tools = slices(.tools).filter { slice in
            if case .tool(let tool) = slice.target { state.tools.contains(tool) } else { false }
        }
        let children = convert + tools.map { entry($0, .tools) } + slices(.actions).map { entry($0, .actions) }
        return children.isEmpty ? [] : [FinderMenuEntry("Zivlet", symbol: "circle.hexagongrid", children: children)]
    }

    /// The wheel's short capitals, spelled out for a menu; a format keeps its label.
    private static func title(_ slice: WheelSlice) -> String {
        switch slice.target {
        case .convert: slice.badge.map { "\(slice.label) (\($0))" } ?? slice.label
        case .tool(.qrScan): "Read QR Code"
        case .tool(.protect): "Lock or Unlock…"
        case .tool: slice.label.capitalized
        case .action(let action): title(action)
        }
    }

    private static func title(_ action: ActionID) -> String {
        switch action {
        case .shareAirDrop: "AirDrop…"
        case .pinFloating: "Add to Drop Box"
        case .copyTo: "Copy to…"
        case .moveTo: "Move to…"
        case .copyFilePath: "Copy Path"
        case .openInTerminal: "Open in Terminal"
        case .lock: "Lock in a ZIP…"
        }
    }
}
