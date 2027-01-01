import Testing
import ZivletCore
import ZivletNotch

@Suite("ZivletNotch module")
@MainActor
struct NotchModuleTests {
    @Test func theShellModuleSeesTheCore() { #expect(Rect2D(x: 1, y: 2, width: 3, height: 4).maxY == 6) }
}
