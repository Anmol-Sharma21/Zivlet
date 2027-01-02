import Foundation
import Testing
import ZivletCore

@testable import ZivletSettings

@Suite("Settings read by the command-line tool")
@MainActor struct StoredSettingsTests {
    @Test func theyAreReadWithoutChangingAnything() throws {
        let name = "zivlet-stored-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data(#"{"language":"english"}"#.utf8), forKey: SettingsStore.key("text"))
        defaults.set(true, forKey: SettingsStore.legacyRevealKey)
        #expect(SettingsStore.stored(in: defaults).text.language == .english)
        #expect(defaults.object(forKey: SettingsStore.legacyRevealKey) != nil)
        #expect(defaults.persistentDomain(forName: name)?.count == 2)
    }
}
