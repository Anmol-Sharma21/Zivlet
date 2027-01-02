import Foundation
import Testing

@testable import ZivletSettings

/// Betas only ever reach a person who asked for them: whatever is stored, or is not, means stable unless
/// it says beta.
@Suite("Update channel")
@MainActor
struct UpdateChannelTests {
    private static let key = "settings.updates.v1"

    private func stored(_ json: String) throws -> Settings {
        let defaults = try freshDefaults()
        defaults.set(Data(json.utf8), forKey: Self.key)
        return SettingsStore(defaults: defaults).current
    }

    @Test func aFreshStoreIsOnTheStableChannelWhichAsksForNoOther() throws {
        let updates = SettingsStore(defaults: try freshDefaults()).current.updates
        #expect(updates.channel == .stable && updates.channel.sparkleChannels.isEmpty)
        #expect(updates.automaticChecks && !updates.automaticDownloads)
        #expect(UpdateChannel.beta.sparkleChannels == ["beta"])
    }

    /// Settings saved before there was a channel: the switches are away from their defaults, so a group that could
    /// not be read would show.
    @Test func anOlderGroupKeepsItsSwitchesAndIsStable() throws {
        let updates = try stored(#"{"automaticChecks":false,"automaticDownloads":true}"#).updates
        #expect(!updates.automaticChecks && updates.automaticDownloads && updates.channel == .stable)
    }

    @Test(arguments: [#""nightly""#, #""Beta""#, #""""#, "7", "null", "true", #"["beta"]"#])
    func anythingButBetaIsStable(_ channel: String) throws {
        let updates = try stored(
            #"{"automaticChecks":false,"automaticDownloads":true,"channel":\#(channel)}"#
        ).updates
        #expect(updates.channel == .stable && updates.channel.sparkleChannels.isEmpty)
        #expect(!updates.automaticChecks && updates.automaticDownloads, "the switches are kept")
    }

    @Test func betaIsKeptAcrossStoresAndCanBeLeft() throws {
        let defaults = try freshDefaults()
        SettingsStore(defaults: defaults).update { $0.with(\.updates.channel, .beta) }
        #expect(SettingsStore(defaults: defaults).current.updates.channel == .beta)
        SettingsStore(defaults: defaults).update { $0.with(\.updates.channel, .stable) }
        #expect(SettingsStore(defaults: defaults).current.updates.channel == .stable)
    }
}
