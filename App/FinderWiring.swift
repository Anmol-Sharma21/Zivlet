import Foundation
import ZivletCore
import ZivletFinderMenu
import ZivletWheelCore
import os

/// The app's side of Finder's right-click menu: publishes what this build can run, then runs each request the
/// extension leaves, as if its slice had been dropped on.
final class FinderWiring {
    /// The tools that run today; the wheel's other slices are not built yet, so Finder's menu leaves them out.
    static let builtTools: Set<ToolID> = [.copyText, .qrScan, .protect, .archiveUnpack]

    private let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "finder")
    private let inbox = FinderInbox.standard()
    private let run: (WheelSelection) -> Void
    private var observer: (any NSObjectProtocol)?

    init(run: @escaping (WheelSelection) -> Void) { self.run = run }

    /// Also takes the request that opened the app.
    func start(capabilities: CapabilitySnapshot) {
        do {
            try inbox.publish(FinderMenuState(capabilities: capabilities, tools: Self.builtTools))
        } catch {
            logger.error("Finder menu state not published: \(String(describing: error), privacy: .private)")
        }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: FinderInbox.notification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.takeRequests() }
        }
        takeRequests()
    }

    private func takeRequests() { inbox.take().filter(Self.isBuilt).forEach(run) }

    private static func isBuilt(_ selection: WheelSelection) -> Bool {
        if case .tool(let tool) = selection.target { builtTools.contains(tool) } else { true }
    }
}
