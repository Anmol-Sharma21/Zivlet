import Foundation
import Testing
import ZivletFinderMenu

@Suite struct FinderCommandTableTests {
    private func folder(_ name: String) -> FinderCommand { .newFolder(URL(filePath: "/tmp/\(name)")) }

    @Test func aClickInAnEarlierMenuStillRunsItsOwnCommand() {
        var table = FinderCommandTable()
        table.beginMenu()
        let first = table.add(folder("a"))
        table.beginMenu()
        let second = table.add(folder("b"))
        #expect(first != second)
        #expect(table[first] == folder("a"))
        #expect(table[second] == folder("b"))
    }

    @Test func onlyTheNewestMenusAreKept() {
        var table = FinderCommandTable()
        table.beginMenu()
        let old = table.add(folder("old"))
        for _ in 0..<FinderCommandTable.keptMenus { table.beginMenu() }
        #expect(table[old] == nil)
        #expect(table[-1] == nil)
    }
}
