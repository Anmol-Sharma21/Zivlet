import SwiftUI
import ZivletEngineKit
import ZivletSettings

/// Updates: Sparkle's two switches, Check Now and the opt-in to betas. Until the feed and key exist the updater does
/// not run and the switches would do nothing, so the pane points to the releases page.
struct UpdatesPane: View {
    let model: SettingsModel

    static let betaLabel = "Get beta updates"
    static let betaCaption = """
        Beta versions come first and may have rough edges. Turning this off keeps the beta you have until a newer stable \
        version.
        """
    static let manualNote = "Zivlet doesn't update itself yet. New versions appear on its GitHub releases page."
    static let releasesLabel = "Open Releases Page"
    static let releasesPage = URL(string: "https://github.com/Anmol-Sharma21/Zivlet/releases")

    /// On is the beta channel, off the stable one.
    var wantsBetas: Binding<Bool> {
        let channel = model.binding(\.updates.channel)
        return Binding(get: { channel.wrappedValue == .beta }, set: { channel.wrappedValue = $0 ? .beta : .stable })
    }

    var body: some View {
        Form {
            if let check = model.commands.checkForUpdates {
                switches
                Section { Button("Check Now", action: check) }
            } else {
                Section {
                    Text(Self.manualNote)
                    if let page = Self.releasesPage { Link(Self.releasesLabel, destination: page) }
                }
            }
        }
    }

    private var switches: some View {
        Section {
            Toggle("Check for updates automatically", isOn: model.binding(\.updates.automaticChecks))
            Toggle("Download and install updates automatically", isOn: model.binding(\.updates.automaticDownloads))
                .disabled(!model.settings.updates.automaticChecks)
            VStack(alignment: .leading, spacing: 4) {
                Toggle(Self.betaLabel, isOn: wantsBetas)
                Text(Self.betaCaption).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
