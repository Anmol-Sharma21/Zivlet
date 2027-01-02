/// The seven actions in fixed wheel order. Symbol names are Zivlet's own choice. `pinFloating` keeps its
/// raw value (stored in settings and undo files) though its slice is now the Drop Box's BOX.
public enum ActionID: String, CaseIterable, Codable, Sendable {
    case shareAirDrop, pinFloating, copyTo, moveTo, copyFilePath, openInTerminal
    /// Any files and folders into an AES-256 ZIP; the tool LOCK · UNLOCK is `ToolID.protect`.
    case lock = "lockArchive"

    public var wheelLabel: String {
        switch self {
        case .shareAirDrop: "AIRDROP"
        case .pinFloating: "BOX"
        case .copyTo: "COPY"
        case .moveTo: "MOVE"
        case .copyFilePath: "COPY PATH"
        case .openInTerminal: "TERMINAL"
        case .lock: "LOCK"
        }
    }

    public var symbolName: String {
        switch self {
        case .shareAirDrop: "airplayaudio"
        case .pinFloating: "tray.full"
        case .copyTo: "plus.square.on.square"
        case .moveTo: "arrow.right.doc.on.clipboard"
        case .copyFilePath: "link"
        case .openInTerminal: "apple.terminal"
        case .lock: "lock"
        }
    }
}
