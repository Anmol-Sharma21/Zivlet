/// The commands behind the menu items. Finder hands back only a clicked item's tag, and may ask for another menu
/// before the click arrives, so a tag is never reused and the last few menus stay known.
public struct FinderCommandTable: Sendable {
    public static let keptMenus = 4

    private var menus: [[Int: FinderCommand]] = []
    private var nextTag = 1

    public init() {}

    public mutating func beginMenu() { menus = menus.suffix(Self.keptMenus - 1) + [[:]] }

    /// The tag for the item that runs `command`.
    public mutating func add(_ command: FinderCommand) -> Int {
        if menus.isEmpty { beginMenu() }
        defer { nextTag += 1 }
        menus[menus.count - 1][nextTag] = command
        return nextTag
    }

    public subscript(tag: Int) -> FinderCommand? { menus.lazy.compactMap { $0[tag] }.first }
}
