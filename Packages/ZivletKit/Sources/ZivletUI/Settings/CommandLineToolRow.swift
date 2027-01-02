import AppKit
import Observation
import SwiftUI

/// The "Command-line tool" row: one button that installs the link or takes it away again.
@Observable
public final class CommandLineToolModel {
    private(set) var state: CommandLineLink.State
    private(set) var failure: String?
    /// Terminal may not find the tool yet; shown with the line that changes that.
    private(set) var needsPathHint = false
    @ObservationIgnored private let link: CommandLineLink

    public init(link: CommandLineLink) {
        self.link = link
        state = link.state
        needsPathHint = state == .installed && !link.looksOnPath
    }

    var isInstalled: Bool { state == .installed }
    var canPress: Bool { state != .taken }
    var buttonTitle: String { isInstalled ? "Uninstall" : "Install" }

    var statusText: String {
        switch state {
        case .notInstalled: "Use Zivlet in Terminal. Nothing is installed until you ask."
        case .installed: "Installed. Type zivlet --help in Terminal."
        case .otherCopy: "Installed for another copy of Zivlet. Install it again to use this one."
        case .taken: CommandLineLink.Failure.taken.message
        }
    }

    public func refresh() {
        state = link.state
        needsPathHint = isInstalled && !link.looksOnPath
    }

    func press() {
        do throws(CommandLineLink.Failure) {
            if isInstalled { try link.uninstall() } else { try link.install() }
            failure = nil
        } catch {
            failure = error.message
        }
        refresh()
    }
}

struct CommandLineToolSection: View {
    let model: CommandLineToolModel

    var body: some View {
        Section {
            LabeledContent {
                Button(model.buttonTitle, action: model.press)
                    .disabled(!model.canPress)
                    .accessibilityLabel("\(model.buttonTitle) command-line tool")
            } label: {
                Text("Command-line tool")
                Text(model.statusText)
            }
            if let failure = model.failure { Text(failure).foregroundStyle(.red) }
            if model.needsPathHint {
                LabeledContent {
                    Button("Copy Line", action: copyLine)
                } label: {
                    Text("If Terminal doesn't find zivlet, add this line to the file .zprofile in your home folder:")
                    Text(CommandLineLink.pathLine).font(.callout.monospaced()).textSelection(.enabled)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    private func copyLine() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(CommandLineLink.pathLine, forType: .string)
    }
}
