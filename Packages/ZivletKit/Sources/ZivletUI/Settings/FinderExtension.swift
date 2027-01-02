import AppKit
import FinderSync
import Observation
import SwiftUI

/// Finder's extension as System Settings sees it, behind a protocol so the row's behaviour is testable.
public protocol FinderExtensionService: AnyObject {
    var isEnabled: Bool { get }
    func openSystemSettings()
}

public final class SystemFinderExtension: FinderExtensionService {
    public init() {}
    public var isEnabled: Bool { FIFinderSyncController.isExtensionEnabled }
    public func openSystemSettings() { FIFinderSyncController.showExtensionManagementInterface() }
}

/// The "Right-click menu in Finder" row. Only the person can turn an extension on, so the row shows the state and
/// opens the place to change it.
@Observable
public final class FinderExtensionModel {
    public private(set) var isEnabled: Bool
    @ObservationIgnored private let service: any FinderExtensionService

    public init(service: any FinderExtensionService = SystemFinderExtension()) {
        self.service = service
        isEnabled = service.isEnabled
    }

    var statusText: String { isEnabled ? "On" : "Off. Turn on Zivlet in System Settings to use it." }

    public func refresh() { isEnabled = service.isEnabled }

    public func openSystemSettings() { service.openSystemSettings() }
}

struct FinderExtensionSection: View {
    let model: FinderExtensionModel

    var body: some View {
        Section {
            LabeledContent {
                Button("Open System Settings…", action: model.openSystemSettings)
            } label: {
                Text("Right-click menu in Finder")
                Text(model.statusText)
            }
        } footer: {
            Text("New Folder, New File, and Zivlet's conversions and tools for the files you right-click.")
                .foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }
}
