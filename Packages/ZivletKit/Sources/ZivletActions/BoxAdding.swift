import Foundation

/// The Drop Box as the BOX slice sees it: add the dropped files to the current box, or to a
/// new one when ⌥ is held, and say what happened. The box module implements it; the actions never import it.
public protocol BoxAdding {
    func add(_ urls: [URL], newBox: Bool) async -> ActionResult
}
