import AppKit
import SwiftUI
import Testing
import ZivletSettings

@testable import ZivletUI

@Suite("Settings › Updates")
@MainActor
struct UpdatesPaneTests {
    /// The settings of a build whose updater runs.
    private func updating() -> SettingsModel {
        SettingsModel(
            settings: .defaults, installedTerminals: [.terminal],
            commands: SettingsCommands(write: { $0(.defaults) }, checkForUpdates: {}))
    }

    private func switches(in host: NSView) -> Int {
        views(NSControl.self, in: host).count { String(describing: type(of: $0)).contains("Switch") }
    }

    /// The pane's words; `dump` escapes an apostrophe.
    private func texts(_ model: SettingsModel) -> String {
        var made = ""
        dump(UpdatesPane(model: model).body, to: &made)
        return made.replacingOccurrences(of: "\\'", with: "'")
    }

    /// The pane in a window of its real size, which is never shown.
    private func window(_ model: SettingsModel) throws -> (window: NSWindow, host: NSView) {
        let host = NSHostingView(rootView: SettingsPane.updates.view(model: model))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: SettingsPane.width, height: SettingsPane.updates.height),
            styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
        view.subviews.flatMap { [$0 as? Kind].compactMap(\.self) + views(kind, in: $0) }
    }

    @Test func theSwitchIsOffUntilItIsTurnedOnAndWritesTheChannel() {
        let model = SettingsModel.preview
        let wantsBetas = UpdatesPane(model: model).wantsBetas
        #expect(!wantsBetas.wrappedValue && model.settings.updates.channel == .stable)
        wantsBetas.wrappedValue = true
        #expect(wantsBetas.wrappedValue && model.settings.updates.channel == .beta)
        wantsBetas.wrappedValue = false
        #expect(!wantsBetas.wrappedValue && model.settings.updates.channel == .stable)
        #expect(model.settings.updates.automaticChecks && !model.settings.updates.automaticDownloads)
    }

    /// SwiftUI builds its accessibility tree only for a running client, so the words are looked for in the view the
    /// pane makes. VoiceOver reads a switch by its text.
    @Test func thePaneHasTheSwitchAndSaysWhatTurningItOffDoes() throws {
        let made = texts(updating())
        #expect(made.contains("Check for updates automatically"), "the pane's texts can be read this way")
        #expect(made.contains("\"Get beta updates\"") && made.contains("Check Now"))
        #expect(
            made.contains(
                "Beta versions come first and may have rough edges. Turning this off keeps the beta you have until a "
                    + "newer stable version."))
        #expect(!made.contains(UpdatesPane.manualNote))
        let (window, host) = try window(updating())
        defer { window.close() }
        #expect(switches(in: host) == 3)
    }

    /// Without an updater the switches would do nothing, so the pane says where new versions are instead.
    @Test func withoutAnUpdaterThePanePointsToTheReleasesPage() throws {
        let made = texts(.preview)
        #expect(made.contains("Zivlet doesn't update itself yet. New versions appear on its GitHub releases page."))
        #expect(made.contains("https://github.com/Anmol-Sharma21/Zivlet/releases"))
        #expect(!made.contains("Check Now") && !made.contains("automatically"))
        let (window, host) = try window(.preview)
        defer { window.close() }
        #expect(switches(in: host) == 0)
    }

    @Test func thePaneShowsAllOfItselfWithoutScrolling() throws {
        for (model, least) in [(updating(), 200.0), (.preview, 50)] {
            let (window, host) = try window(model)
            defer { window.close() }
            let form = try #require(views(NSScrollView.self, in: host).first)
            let content = try #require(form.documentView)
            #expect(content.frame.height > least && content.frame.height <= SettingsPane.updates.height)
        }
    }
}
