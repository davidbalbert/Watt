//
//  UserDefaults+Keys.swift
//  Watt
//
//  Created by David Albert on 1/15/24.
//

import Cocoa

extension UserDefaults {
    enum AutosaveMode: String {
        case manual
        case recovery
        case inPlace
    }

    enum InsertionPointStyle: String {
        case system
        case watt
    }

    enum AppearanceMode: String, CaseIterable {
        case system
        case light
        case dark

        var displayName: String {
            switch self {
            case .system: String(localized: "System")
            case .light: String(localized: "Light")
            case .dark: String(localized: "Dark")
            }
        }

        var appearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    enum Keys {
        static let textInsertionPointBlinkPeriodOn = "NSTextInsertionPointBlinkPeriodOn"
        static let textInsertionPointBlinkPeriodOff = "NSTextInsertionPointBlinkPeriodOff"
        static let workspaceBrowserAnimationsEnabled = "workspaceBrowserAnimationsEnabled"
        static let showHiddenFiles = "showHiddenFiles"
        static let autosaveMode = "autosaveMode"
        static let savesRecoveryCopies = "savesRecoveryCopies"
        static let editorFontFamily = "editorFontFamily"
        static let editorFontSize = "editorFontSize"
        static let appearanceMode = "appearanceMode"
        static let editorTheme = "editorTheme"
        static let insertionPointStyle = "insertionPointStyle"
    }

    var insertionPointStyle: InsertionPointStyle {
        get { string(forKey: Keys.insertionPointStyle).flatMap(InsertionPointStyle.init(rawValue:)) ?? .system }
        set { set(newValue.rawValue, forKey: Keys.insertionPointStyle) }
    }

    var autosaveMode: AutosaveMode {
        get {
            string(forKey: Keys.autosaveMode).flatMap(AutosaveMode.init(rawValue:)) ?? .inPlace
        }
        set {
            set(newValue.rawValue, forKey: Keys.autosaveMode)
        }
    }

    var savesRecoveryCopies: Bool {
        get {
            switch autosaveMode {
            case .manual: false
            case .recovery: true
            case .inPlace: object(forKey: Keys.savesRecoveryCopies) as? Bool ?? true
            }
        }
        set { set(newValue, forKey: Keys.savesRecoveryCopies) }
    }

    var editorFontFamily: String {
        get { string(forKey: Keys.editorFontFamily) ?? "" }
        set { set(newValue, forKey: Keys.editorFontFamily) }
    }

    var editorFontSize: Double {
        get {
            let size = double(forKey: Keys.editorFontSize)
            return (6...72).contains(size) ? size : 12
        }
        set { set(newValue, forKey: Keys.editorFontSize) }
    }

    var editorFont: NSFont {
        NSFontManager.shared.font(withFamily: editorFontFamily, traits: [], weight: 5, size: editorFontSize)
            ?? .monospacedSystemFont(ofSize: editorFontSize, weight: .regular)
    }

    var appearanceMode: AppearanceMode {
        get { string(forKey: Keys.appearanceMode).flatMap(AppearanceMode.init(rawValue:)) ?? .system }
        set { set(newValue.rawValue, forKey: Keys.appearanceMode) }
    }

    var editorTheme: Theme.Name {
        get { string(forKey: Keys.editorTheme).flatMap(Theme.Name.init(rawValue:)) ?? .default }
        set { set(newValue.rawValue, forKey: Keys.editorTheme) }
    }

    @objc var textInsertionPointBlinkPeriodOn: TimeInterval {
        get {
            double(forKey: Keys.textInsertionPointBlinkPeriodOn)
        }
        set {
            set(newValue, forKey: Keys.textInsertionPointBlinkPeriodOn)
        }
    }

    @objc var textInsertionPointBlinkPeriodOff: TimeInterval {
        get {
            double(forKey: Keys.textInsertionPointBlinkPeriodOff)
        }
        set {
            set(newValue, forKey: Keys.textInsertionPointBlinkPeriodOff)
        }
    }

    @objc var workspaceBrowserAnimationsEnabled: Bool {
        get {
            bool(forKey: Keys.workspaceBrowserAnimationsEnabled)
        }
        set {
            set(newValue, forKey: Keys.workspaceBrowserAnimationsEnabled)
        }
    }

    @objc var showHiddenFiles: Bool {
        get {
            bool(forKey: Keys.showHiddenFiles)
        }
        set {
            set(newValue, forKey: Keys.showHiddenFiles)
        }
    }
}
