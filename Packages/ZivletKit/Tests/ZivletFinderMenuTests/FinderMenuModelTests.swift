import Foundation
import Testing
import ZivletCore
import ZivletFinderMenu
import ZivletWheelCore

@Suite struct FinderMenuModelTests {
    private let here = URL(filePath: "/tmp/here", directoryHint: .isDirectory)
    private let ready = FinderMenuState(capabilities: .full, tools: [.copyText, .qrScan, .protect])

    private func file(_ name: String, _ format: FormatID?) -> FinderItem {
        FinderItem(url: here.appending(path: name), item: SelectionItem(format))
    }
    private func child(_ title: String, of entries: [FinderMenuEntry]) -> FinderMenuEntry? {
        entries.first { $0.title == title }
    }

    @Test func emptySpaceOffersOnlyNewFileAsFinderHasItsOwnNewFolder() throws {
        let menu = FinderMenuModel.entries(for: .folder(here), state: ready)
        #expect(menu.map(\.title) == ["New File"])
        #expect(menu[0].children.count == NewFileKind.allCases.count + 1)
        #expect(menu[0].children.first?.command == .newFile(.text, here))
        #expect(menu[0].children.last?.title == "Other…")
        #expect(menu[0].children.last?.command == .newNamedFile(here))
    }

    @Test func theToolbarButtonAlsoOffersNewFolder() {
        let menu = FinderMenuModel.entries(for: .toolbar(here), state: ready)
        #expect(menu.map(\.title) == ["New Folder", "New File"])
        #expect(menu[0].command == .newFolder(here))
    }

    @Test func anImageOffersConversionsToolsAndActions() throws {
        let photo = file("a.png", .png)
        let menu = FinderMenuModel.entries(for: .items([photo]), state: ready)
        #expect(menu.map(\.title) == ["Zivlet"])
        let convert = try #require(child("Convert to", of: menu[0].children))
        #expect(
            convert.children.contains {
                $0.title == "JPG"
                    && $0.command == .zivlet(WheelSelection(mode: .convert, target: .convert(.jpg), urls: [photo.url]))
            })
        #expect(child("Copy Text", of: menu[0].children) != nil)
        #expect(child("Add to Drop Box", of: menu[0].children) != nil)
    }

    @Test func toolsTheAppCannotRunAreLeftOut() {
        let state = FinderMenuState(capabilities: .full, tools: [])
        let menu = FinderMenuModel.entries(for: .items([file("a.png", .png)]), state: state)
        #expect(child("Copy Text", of: menu[0].children) == nil)
    }

    /// LOCK · UNLOCK works on PDFs and ZIPs; the Actions' LOCK wraps anything in a ZIP.
    @Test func lockingIsOfferedWhereItWorks() {
        let menu = FinderMenuModel.entries(for: .items([file("a.zip", .zip)]), state: ready)
        #expect(child("Lock or Unlock…", of: menu[0].children) != nil)
        let text = FinderMenuModel.entries(for: .items([file("a.txt", .txt)]), state: ready)
        #expect(child("Lock or Unlock…", of: text[0].children) == nil)
        #expect(child("Lock in a ZIP…", of: text[0].children) != nil)
        let pdf = FinderMenuModel.entries(for: .items([file("a.pdf", .pdf)]), state: ready)
        #expect(child("Lock or Unlock…", of: pdf[0].children) != nil)
    }

    @Test func conversionsWithoutAnEngineAreLeftOut() {
        let caps = CapabilitySnapshot(unavailableTargets: [], availablePairs: [])
        let menu = FinderMenuModel.entries(
            for: .items([file("a.png", .png)]), state: FinderMenuState(capabilities: caps, tools: []))
        #expect(child("Convert to", of: menu[0].children) == nil)
    }

    @Test func oneFolderAlsoOffersNewItemsInsideIt() {
        let folder = FinderItem(url: here, item: SelectionItem(nil, kind: .folder))
        let menu = FinderMenuModel.entries(for: .items([folder]), state: ready)
        #expect(menu.map(\.title) == ["New Folder Inside", "New File Inside", "Zivlet"])
        #expect(menu[0].command == .newFolder(here))
    }

    @Test func twoFoldersOfferNoNewItems() {
        let folder = FinderItem(url: here, item: SelectionItem(nil, kind: .folder))
        #expect(FinderMenuModel.entries(for: .items([folder, folder]), state: ready).map(\.title) == ["Zivlet"])
    }

    @Test func beforeTheAppHasRunOnlyNewItemsAreOffered() {
        #expect(FinderMenuModel.entries(for: .items([file("a.png", .png)]), state: nil).isEmpty)
        #expect(FinderMenuModel.entries(for: .folder(here), state: nil).map(\.title) == ["New File"])
    }

    @Test func nothingSelectedOffersNothing() {
        #expect(FinderMenuModel.entries(for: .items([]), state: ready).isEmpty)
    }
}
