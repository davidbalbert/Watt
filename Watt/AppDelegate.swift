//
//  AppDelegate.swift
//  Watt
//
//  Created by David Albert on 4/29/23.
//

import Cocoa

@main
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var previouslyDiscardedDrafts: Set<String> = []
    @MainActor private lazy var settingsWindowController = SettingsWindowController()

    @MainActor @IBAction func showSettings(_ sender: Any?) {
        settingsWindowController.showWindow(sender)
        settingsWindowController.window?.makeKeyAndOrderFront(sender)
    }

    @IBAction func toggleHiddenFiles(_ sender: Any?) {
        UserDefaults.standard.showHiddenFiles.toggle()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleHiddenFiles(_:)) {
            menuItem.title = UserDefaults.standard.showHiddenFiles
                ? String(localized: "Hide Hidden Files") : String(localized: "Show Hidden Files")
        }
        return true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        previouslyDiscardedDrafts = Document.discardedEditorRestorationIDs
        UserDefaults.standard.register(defaults: [
            UserDefaults.Keys.textInsertionPointBlinkPeriodOn: 500,
            UserDefaults.Keys.textInsertionPointBlinkPeriodOff: 500,
            UserDefaults.Keys.workspaceBrowserAnimationsEnabled: false,
            UserDefaults.Keys.showHiddenFiles: false,
            UserDefaults.Keys.autosaveMode: UserDefaults.AutosaveMode.inPlace.rawValue,
        ])

        NSApp.appearance = UserDefaults.standard.appearanceMode.appearance
        NSWindow.allowsAutomaticWindowTabbing = false
        let documentController = DocumentController()
        NotificationCenter.default.addObserver(documentController, selector: #selector(DocumentController.finishRestoringWindows(_:)),
                                               name: NSApplication.didFinishRestoringWindowsNotification, object: NSApp)
        documentController.autosavingDelay = UserDefaults.standard.autosaveMode == .manual ? 0 : 5
    }

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        let newTab = NSMenuItem(title: String(localized: "New Tab"), action: #selector(EditorWindowController.newTab(_:)), keyEquivalent: "t")
        NSApp.mainMenu?.items.first(where: { $0.submenu?.items.contains(where: { $0.action == #selector(NSDocumentController.newDocument(_:)) }) == true })?.submenu?.insertItem(newTab, at: 1)

        if let menu = NSApp.windowsMenu {
            let items: [(String, Selector, String)] = [
                (String(localized: "Show Previous Tab"), #selector(EditorWindowController.selectPreviousTab(_:)), "{"),
                (String(localized: "Show Next Tab"), #selector(EditorWindowController.selectNextTab(_:)), "}"),
                (String(localized: "Duplicate Tab"), #selector(EditorWindowController.duplicateTab(_:)), ""),
                (String(localized: "Split Right"), #selector(EditorWindowController.splitRight(_:)), ""),
                (String(localized: "Split Down"), #selector(EditorWindowController.splitDown(_:)), ""),
                (String(localized: "Close Split"), #selector(EditorWindowController.closeSplit(_:)), "")
            ]
            for (index, entry) in items.enumerated() {
                menu.insertItem(withTitle: entry.0, action: entry.1, keyEquivalent: entry.2, at: index)
            }
            let focus = NSMenu(title: String(localized: "Move Focus"))
            for (direction, title) in [String(localized: "Left"), String(localized: "Right"), String(localized: "Up"), String(localized: "Down")].enumerated() {
                let item = focus.addItem(withTitle: title, action: #selector(EditorWindowController.focusSplit(_:)), keyEquivalent: "")
                item.tag = direction
            }
            let focusItem = NSMenuItem(title: focus.title, action: nil, keyEquivalent: "")
            focusItem.submenu = focus
            menu.insertItem(focusItem, at: items.count)
            let numbers = NSMenu(title: String(localized: "Select Tab"))
            for number in 1...9 {
                let item = numbers.addItem(withTitle: String(localized: "Tab \(number)"), action: #selector(EditorWindowController.selectTabByNumber(_:)), keyEquivalent: String(number))
                item.tag = number
            }
            let numbersItem = NSMenuItem(title: numbers.title, action: nil, keyEquivalent: "")
            numbersItem.submenu = numbers
            menu.insertItem(numbersItem, at: items.count + 1)
            menu.insertItem(.separator(), at: items.count + 2)
        }
    }

    func applicationWillTerminate(_ aNotification: Notification) {
        // A crash can replay the previous launch's snapshots. Retire their
        // discard records only after a clean quit has replaced that state.
        Document.discardedEditorRestorationIDs.subtract(previouslyDiscardedDrafts)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        true
    }
}
