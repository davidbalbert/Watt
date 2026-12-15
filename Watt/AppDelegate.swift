//
//  AppDelegate.swift
//  Watt
//
//  Created by David Albert on 4/29/23.
//

import Cocoa

@main
class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            UserDefaults.Keys.textInsertionPointBlinkPeriodOn: 500,
            UserDefaults.Keys.textInsertionPointBlinkPeriodOff: 500,
            UserDefaults.Keys.workspaceBrowserAnimationsEnabled: false,
            UserDefaults.Keys.showHiddenFiles: false,
        ])

        NSWindow.allowsAutomaticWindowTabbing = false
        let documentController = DocumentController()
        NotificationCenter.default.addObserver(documentController, selector: #selector(DocumentController.finishRestoringWindows(_:)),
                                               name: NSApplication.didFinishRestoringWindowsNotification, object: NSApp)
    }

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        let newTab = NSMenuItem(title: String(localized: "New Tab"), action: #selector(EditorWindowController.newTab(_:)), keyEquivalent: "t")
        NSApp.mainMenu?.items.first(where: { $0.submenu?.items.contains(where: { $0.action == #selector(NSDocumentController.newDocument(_:)) }) == true })?.submenu?.insertItem(newTab, at: 1)

        if let menu = NSApp.windowsMenu {
            let items: [(String, Selector, String)] = [
                (String(localized: "Show Previous Tab"), #selector(EditorWindowController.selectPreviousTab(_:)), "{"),
                (String(localized: "Show Next Tab"), #selector(EditorWindowController.selectNextTab(_:)), "}"),
                (String(localized: "Duplicate Tab"), #selector(EditorWindowController.duplicateTab(_:)), "")
            ]
            for (index, entry) in items.enumerated() {
                menu.insertItem(withTitle: entry.0, action: entry.1, keyEquivalent: entry.2, at: index)
            }
            let numbers = NSMenu(title: String(localized: "Select Tab"))
            for number in 1...9 {
                let item = numbers.addItem(withTitle: String(localized: "Tab \(number)"), action: #selector(EditorWindowController.selectTabByNumber(_:)), keyEquivalent: String(number))
                item.tag = number
            }
            let numbersItem = NSMenuItem(title: numbers.title, action: nil, keyEquivalent: "")
            numbersItem.submenu = numbers
            menu.insertItem(numbersItem, at: items.count)
            menu.insertItem(.separator(), at: items.count + 1)
        }
    }

    func applicationWillTerminate(_ aNotification: Notification) {
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        true
    }
}
