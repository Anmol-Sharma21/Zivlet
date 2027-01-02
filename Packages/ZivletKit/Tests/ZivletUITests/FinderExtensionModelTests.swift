import Testing

@testable import ZivletUI

@Suite struct FinderExtensionModelTests {
    private final class FakeService: FinderExtensionService {
        var isEnabled = false
        var opened = 0
        func openSystemSettings() { opened += 1 }
    }

    @Test func theStatusFollowsSystemSettingsWhenAsked() {
        let service = FakeService()
        let model = FinderExtensionModel(service: service)
        #expect(!model.isEnabled)
        service.isEnabled = true
        #expect(!model.isEnabled)
        model.refresh()
        #expect(model.isEnabled)
    }

    @Test func theButtonOpensSystemSettings() {
        let service = FakeService()
        FinderExtensionModel(service: service).openSystemSettings()
        #expect(service.opened == 1)
    }

    @Test func theStatusLineSaysWhetherTheMenuIsOn() {
        let service = FakeService()
        let model = FinderExtensionModel(service: service)
        #expect(model.statusText == "Off. Turn on Zivlet in System Settings to use it.")
        service.isEnabled = true
        model.refresh()
        #expect(model.statusText == "On")
    }
}
