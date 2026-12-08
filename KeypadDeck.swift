import AppKit
import CoreGraphics
import IOKit.hid
import ServiceManagement
import SwiftUI

struct DeckKey: Identifiable {
    let id: Int
    let label: String
}

let logiLinkRows: [[DeckKey]] = [
    [.init(id: 0x53, label: "Num Lock"), .init(id: 0x54, label: "/"), .init(id: 0x55, label: "*"), .init(id: 0x2a, label: "Backspace")],
    [.init(id: 0x5f, label: "7"), .init(id: 0x60, label: "8"), .init(id: 0x61, label: "9"), .init(id: 0x56, label: "−")],
    [.init(id: 0x5c, label: "4"), .init(id: 0x5d, label: "5"), .init(id: 0x5e, label: "6"), .init(id: 0x57, label: "+")],
    [.init(id: 0x59, label: "1"), .init(id: 0x5a, label: "2"), .init(id: 0x5b, label: "3"), .init(id: 0x58, label: "Enter")],
    [.init(id: 0x62, label: "0"), .init(id: 0x63, label: ".")]
]
let logiLinkKeys = logiLinkRows.flatMap { $0 }
let keyboardUsage = ["PrimaryUsagePage": 1, "PrimaryUsage": 6]

struct USBKeyboard: Equatable, Identifiable {
    static let logiLinkProfile = "logilink-id0120"
    let vendor: Int
    let product: Int
    let port: Int
    let registryID: UInt64
    let name: String
    let serial: String?

    var id: String { "\(vendor):\(product):\(port)" }
    var isLogiLink: Bool { vendor == 0x062a && product == 0x4101 }
    var profileID: String {
        if let serial, !serial.isEmpty, serial != "0" {
            return "\(vendor):\(product):serial:\(serial)"
        }
        return id
    }

    var match: [String: Int] {
        keyboardUsage.merging(["VendorID": vendor, "ProductID": product, "LocationID": port]) { _, new in new }
    }

    init?(device: IOHIDDevice) {
        func property(_ key: String) -> Any? { IOHIDDeviceGetProperty(device, key as CFString) }
        guard property("Transport") as? String == "USB",
              (property("Built-In") as? NSNumber)?.boolValue != true,
              let vendor = (property("VendorID") as? NSNumber)?.intValue,
              let product = (property("ProductID") as? NSNumber)?.intValue,
              let port = (property("LocationID") as? NSNumber)?.intValue, port != 0
        else { return nil }
        var registryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &registryID) == kIOReturnSuccess else { return nil }
        self.vendor = vendor
        self.product = product
        self.port = port
        self.registryID = registryID
        self.name = property("Product") as? String ?? "USB Keyboard"
        self.serial = property("SerialNumber") as? String
    }
}

struct DeviceMapping: Codable, Equatable {
    let match: [String: Int]
    let keys: Set<Int>
}

func labelForUsage(_ usage: Int) -> String {
    if let key = logiLinkKeys.first(where: { $0.id == usage }) { return key.label }
    if (4...29).contains(usage) { return String(UnicodeScalar(usage + 61)!) }
    if (30...39).contains(usage) { return String((usage - 29) % 10) }
    if (58...69).contains(usage) { return "F\(usage - 57)" }
    if (104...115).contains(usage) { return "F\(usage - 91)" }
    let names = [40: "Return", 41: "Escape", 43: "Tab", 44: "Space", 76: "Delete",
                 79: "Right", 80: "Left", 81: "Down", 82: "Up", 103: "Keypad =",
                 224: "Left Ctrl", 225: "Left Shift", 226: "Left Alt", 227: "Left Cmd",
                 228: "Right Ctrl", 229: "Right Shift", 230: "Right Alt", 231: "Right Cmd"]
    return names[usage] ?? String(format: "Key %02X", usage)
}
let hidKeyboardPage = 0x700000000
let backgroundLaunch = CommandLine.arguments.contains("--background")

enum ActionKind: String, Codable, CaseIterable, Identifiable {
    case none = "Unassigned", shortcut = "Shortcut", sequence = "Key sequence", text = "Type text", app = "Open app", script = "Run script", spaceSnap = "SpaceSnap", page = "Layout Page", appSwitcher = "App Switcher"
    var id: String { rawValue }
}

enum PageCommand: String, Codable, CaseIterable, Identifiable {
    case next = "Next Page", previous = "Previous Page", jump = "Go to Page", temporary = "Temporary Page"
    var id: String { rawValue }
    var needsTarget: Bool { self == .jump || self == .temporary }
}

enum TemporaryPageActivation: String, Codable, CaseIterable, Identifiable {
    case tap = "Tap", hold = "While Held", toggle = "Toggle"
    var id: String { rawValue }
}

struct LayoutPage: Codable, Identifiable {
    var id = UUID()
    var name: String
    var assignments: [Int: Assignment] = [:]
}

private struct TemporaryPageVisit {
    let origin: UUID
    let trigger: Int
    let activation: TemporaryPageActivation
    let id = UUID()
    var actionKey: Int?
    var actionFinished = false
}

enum SpaceSnapCommand: String, Codable, CaseIterable, Identifiable {
    case desktop1, desktop2, desktop3, desktop4, desktop5, desktop6, desktop7, desktop8, desktop9, desktop10
    case left, right, previous

    static let bundleID = "dev.mettlive.SpaceSnap"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .left: return "Space to the Left"
        case .right: return "Space to the Right"
        case .previous: return "Previous Space"
        default: return "Desktop \(rawValue.dropFirst("desktop".count))"
        }
    }

    private struct Hotkey: Decodable {
        let keyCode: UInt16
        let modifiers: UInt8
    }

    private struct Hotkeys: Decodable {
        let left: Hotkey?
        let right: Hotkey?
        let previous: Hotkey?
        let desktopModifiers: UInt8?
    }

    private struct Settings: Decodable {
        let hotkeys: Hotkeys?
    }

    func resolveStroke(settingsData: Data?) -> Stroke? {
        let bindings: Hotkeys
        if let settingsData {
            guard let settings = try? JSONDecoder().decode(Settings.self, from: settingsData) else { return nil }
            bindings = settings.hotkeys ?? Self.defaultHotkeys
        } else {
            bindings = Self.defaultHotkeys
        }

        let hotkey: Hotkey?
        switch self {
        case .left: hotkey = bindings.left
        case .right: hotkey = bindings.right
        case .previous: hotkey = bindings.previous
        default:
            let number = Int(rawValue.dropFirst("desktop".count)) ?? 0
            let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
            guard (1...digits.count).contains(number), let modifiers = bindings.desktopModifiers else { return nil }
            let keyCode = digits[number - 1]
            let claimed = [bindings.left, bindings.right, bindings.previous].compactMap { $0 }
                .contains { $0.keyCode == keyCode && $0.modifiers == modifiers }
            guard !claimed else { return nil }
            hotkey = Hotkey(keyCode: keyCode, modifiers: modifiers)
        }

        guard let hotkey, hotkey.modifiers != 0, hotkey.modifiers & 0xF0 == 0 else { return nil }
        var flags: CGEventFlags = []
        if hotkey.modifiers & 1 != 0 { flags.insert(.maskControl) }
        if hotkey.modifiers & 2 != 0 { flags.insert(.maskAlternate) }
        if hotkey.modifiers & 4 != 0 { flags.insert(.maskShift) }
        if hotkey.modifiers & 8 != 0 { flags.insert(.maskCommand) }
        return Stroke(code: hotkey.keyCode, name: title, flags: flags.rawValue)
    }

    private static let defaultHotkeys = Hotkeys(
        left: Hotkey(keyCode: 123, modifiers: 1),
        right: Hotkey(keyCode: 124, modifiers: 1),
        previous: Hotkey(keyCode: 50, modifiers: 1),
        desktopModifiers: 1
    )
}

enum DeckModifier: String, Codable, CaseIterable {
    case fn = "Fn", control = "Control", option = "Option", command = "Command", shift = "Shift"

    var keyCode: CGKeyCode {
        switch self {
        case .fn: return 63
        case .control: return 59
        case .option: return 58
        case .command: return 55
        case .shift: return 56
        }
    }

    var rightKeyCode: CGKeyCode? {
        switch self {
        case .fn: return nil
        case .control: return 62
        case .option: return 61
        case .command: return 54
        case .shift: return 60
        }
    }

    var flag: CGEventFlags {
        switch self {
        case .fn: return .maskSecondaryFn
        case .control: return .maskControl
        case .option: return .maskAlternate
        case .command: return .maskCommand
        case .shift: return .maskShift
        }
    }
}

enum MediaKey: Int, Codable {
    case playPause = 16, next = 17, previous = 18, volumeUp = 0, volumeDown = 1, mute = 7

    func event(down: Bool) -> CGEvent? {
        // AppKit system-defined subtype 8 carries the NX media key and its state.
        let state = down ? 0x0a00 : 0x0b00
        return NSEvent.otherEvent(
            with: .systemDefined, location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state)),
            timestamp: 0, windowNumber: 0, context: nil,
            subtype: 8, data1: (rawValue << 16) | state, data2: -1
        )?.cgEvent
    }
}

struct ShortcutPreset: Identifiable {
    let title: String
    let stroke: Stroke
    var id: String { title }

    init(_ title: String, _ key: String, code: CGKeyCode, shift: Bool = false) {
        self.title = title
        let flags: CGEventFlags = shift ? [.maskCommand, .maskShift] : .maskCommand
        stroke = Stroke(code: code, name: key, flags: flags.rawValue)
    }

    init(_ title: String, media: MediaKey) {
        self.title = title
        stroke = Stroke(code: 0, name: title, flags: 0, media: media)
    }

    static let editing: [Self] = [
        .init("Copy", "C", code: 8), .init("Paste", "V", code: 9),
        .init("Cut", "X", code: 7), .init("Undo", "Z", code: 6),
        .init("Redo", "Z", code: 6, shift: true), .init("Select All", "A", code: 0)
    ]

    static let media: [Self] = [
        .init("Play / Pause", media: .playPause), .init("Previous", media: .previous),
        .init("Next", media: .next), .init("Mute", media: .mute),
        .init("Volume Down", media: .volumeDown), .init("Volume Up", media: .volumeUp)
    ]
}

struct Stroke: Codable, Identifiable {
    var id = UUID()
    var code: UInt16
    var name: String
    var flags: UInt64
    var media: MediaKey?
    static let defaultHold = 10
    static let defaultGap = 10
    var hold = Self.defaultHold
    var gap = Self.defaultGap

    var title: String {
        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(flags))
        return [
            modifiers.contains(.function) ? "Fn " : "",
            modifiers.contains(.control) ? "⌃" : "",
            modifiers.contains(.option) ? "⌥" : "",
            modifiers.contains(.shift) ? "⇧" : "",
            modifiers.contains(.command) ? "⌘" : "",
            name
        ].joined()
    }
}

enum LatchOverrideResult: String, Codable, CaseIterable, Identifiable {
    case runOriginal = "Run Its Usual Action"
    case runAnother = "Run Another Key’s Action"
    case suppress = "Do Nothing"
    var id: String { rawValue }
}

struct LatchOverride: Codable, Equatable, Identifiable {
    var id = UUID()
    var trigger: Int?
    var releaseLatch = true
    var delayMilliseconds = 0
    var result: LatchOverrideResult = .runOriginal
    var replacement: Int?
}

struct Assignment: Codable {
    var kind = ActionKind.none
    var label = ""
    var strokes: [Stroke] = []
    var bookmark: Data?
    var appName = ""
    var script = ""
    // Optional so existing saved assignments still decode.
    var text: String?
    var modifier: DeckModifier?
    var toggleHold: Bool?
    var spaceSnapCommand: SpaceSnapCommand?
    var pageCommand: PageCommand?
    var targetPage: UUID?
    var pageActivation: TemporaryPageActivation?
    var latchOverrides: [LatchOverride]?

    var supportsToggleHold: Bool {
        guard kind == .shortcut else { return false }
        if modifier != nil { return true }
        guard let stroke = strokes.first else { return false }
        return stroke.media == nil && stroke.flags == 0
    }

    var togglesOnPress: Bool { toggleHold == true && supportsToggleHold }

    var subtitle: String {
        if !label.isEmpty { return label }
        switch kind {
        case .shortcut: return modifier.map { "Hold \($0.rawValue)" } ?? strokes.first?.title ?? kind.rawValue
        case .sequence: return "\(strokes.count) keypresses"
        case .text: return String((text ?? "").prefix(22))
        case .app: return appName
        case .spaceSnap: return spaceSnapCommand?.title ?? kind.rawValue
        case .page: return pageCommand?.rawValue ?? kind.rawValue
        default: return kind.rawValue
        }
    }

    var missingInput: String? {
        switch kind {
        case .shortcut:
            if modifier == nil && strokes.isEmpty { return "Pick a preset or record a shortcut before saving." }
            guard togglesOnPress, let rules = latchOverrides else { return nil }
            let triggers = rules.compactMap(\.trigger)
            if triggers.count != rules.count { return "Choose a trigger for each override." }
            if Set(triggers).count != triggers.count { return "Use each trigger once per latch." }
            if rules.contains(where: { $0.delayMilliseconds < 0 }) { return "Enter a delay of zero or more milliseconds." }
            if rules.contains(where: { $0.result == .runAnother && $0.replacement == nil }) {
                return "Choose which key’s action to run."
            }
            return nil
        case .sequence: return strokes.isEmpty ? "Record at least one keypress before saving." : nil
        case .text: return text?.isEmpty == false ? nil : "Enter the text this button should type."
        case .app: return bookmark == nil ? "Choose an application before saving." : nil
        case .script: return script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Enter a shell script before saving." : nil
        case .spaceSnap: return spaceSnapCommand == nil ? "Choose a SpaceSnap command before saving." : nil
        case .page:
            guard let pageCommand else { return "Choose a page command." }
            return pageCommand.needsTarget && targetPage == nil ? "Choose a destination page." : nil
        case .none, .appSwitcher: return nil
        }
    }

    var isValid: Bool { missingInput == nil }
}

func hidutil(_ match: [String: Int], _ arguments: [String]) throws -> String {
    let json = String(decoding: try JSONEncoder().encode(match), as: UTF8.self)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
    process.arguments = ["property", "--matching", json] + arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw DeckError(result.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return result
}

struct DeckError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

func currentMapping(_ mapping: DeviceMapping) throws -> String {
    try hidutil(mapping.match, ["--get", "UserKeyMapping"])
}

func deckOwnsMapping(_ mapping: String, keys: Set<Int>) -> Bool {
    let entries = mapping.components(separatedBy: "HIDKeyboardModifierMappingDst = ").dropFirst()
    guard !keys.isEmpty, entries.count == keys.count else { return false }
    let sources = mapping.components(separatedBy: "HIDKeyboardModifierMappingSrc = ").dropFirst()
    return entries.allSatisfy { $0.hasPrefix("\(hidKeyboardPage);") }
        && Set(sources.compactMap { Int($0.prefix(while: \.isNumber)) }.map { $0 - hidKeyboardPage }) == keys
}

func restoreMapping(_ mapping: DeviceMapping) throws {
    if try deckOwnsMapping(currentMapping(mapping), keys: mapping.keys) {
        _ = try hidutil(mapping.match, ["--set", #"{"UserKeyMapping":[]}"#])
        if try deckOwnsMapping(currentMapping(mapping), keys: mapping.keys) {
            throw DeckError("macOS did not restore the keyboard.")
        }
    }
}

@MainActor
final class Deck: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate {
    @Published private(set) var pages: [LayoutPage]
    @Published private(set) var activePageID: UUID
    @Published private(set) var keyboards: [USBKeyboard] = []
    @Published private(set) var selectedKeyboardID: String?
    @Published private(set) var profileID: String
    @Published private(set) var learnedUsages: [Int]
    @Published private(set) var learning = false
    @Published private(set) var learnedKey: Int?
    @Published private(set) var temporaryPage = false
    @Published var status = "Deck paused"
    @Published var feedback = ""
    @Published var active = false
    @Published var connected = false
    @Published private(set) var hasInputMonitoring = false
    @Published private(set) var hasAccessibility = false
    @Published var lastPressed: Int?
    @Published private(set) var latchedKeys: Set<Int> = []
    @Published private(set) var spaceSnapURL: URL?
    @Published private(set) var spaceSnapRunning = false
    @Published private(set) var loginStatus: SMAppService.Status = .notRegistered
    @Published var releaseCount = 0

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
    private var listening = false
    private var selectedKeyboard: USBKeyboard?
    private var capturedKeyboard: USBKeyboard?
    private var appliedMapping: DeviceMapping?
    private var watchdog: Process?
    private var pressed: Set<Int> = []
    private var heldModifiers: [Int: DeckModifier] = [:]
    private var heldKeyUps: [Int: CGEvent] = [:]
    private var togglePresses: [Int: (started: TimeInterval, wasLatched: Bool)] = [:]
    private let longPressThreshold: TimeInterval = 0.25
    private let loginService = SMAppService.loginItem(identifier: "local.mertyildiz.keypad-deck.login")
    private let modifierSource = CGEventSource(stateID: .combinedSessionState)
    private var timer: Timer?
    private var playback: Task<Void, Never>?
    private var pendingKeyboardActions: [(assignment: Assignment, completion: (() -> Void)?)] = []
    private var temporaryVisit: TemporaryPageVisit?
    private static let switcherModifierOwner = -1
    private var switcherKey: Int?
    private var switcherCompletion: (() -> Void)?
    private var latchRules: [(owner: Int, page: UUID, rules: [LatchOverride])] = []
    private var pendingOverrides: [Int: Task<Void, Never>] = [:]
    private var pendingKeyUp: CGEvent?
    private let preferences = UserDefaults.standard
    private var editorWindow: NSWindow?

    private static func preferenceKey(_ base: String, profile: String) -> String {
        profile == USBKeyboard.logiLinkProfile ? base : "\(base).\(profile)"
    }

    private func preferenceKey(_ base: String) -> String {
        Self.preferenceKey(base, profile: profileID)
    }

    private static func loadPages(_ defaults: UserDefaults, profile: String) -> (pages: [LayoutPage], active: UUID) {
        let pagesKey = preferenceKey("layoutPages", profile: profile)
        let activeKey = preferenceKey("activeLayoutPage", profile: profile)
        let decoder = JSONDecoder()
        let stored = defaults.data(forKey: pagesKey).flatMap { try? decoder.decode([LayoutPage].self, from: $0) }
        let legacy = profile == USBKeyboard.logiLinkProfile
            ? defaults.data(forKey: "assignments").flatMap { try? decoder.decode([Int: Assignment].self, from: $0) }
            : nil
        let loaded = stored.flatMap { $0.isEmpty ? nil : $0 } ?? [LayoutPage(name: "Main", assignments: legacy ?? [:])]
        let active = loaded.first { $0.id.uuidString == defaults.string(forKey: activeKey) }?.id ?? loaded[0].id
        return (loaded, active)
    }

    override init() {
        let defaults = UserDefaults.standard
        selectedKeyboardID = defaults.string(forKey: "selectedUSBKeyboard")
        let initialProfile = defaults.string(forKey: "selectedKeyboardProfile") ?? USBKeyboard.logiLinkProfile
        profileID = initialProfile
        let loaded = Self.loadPages(defaults, profile: initialProfile)
        pages = loaded.pages
        activePageID = loaded.active
        learnedUsages = defaults.array(forKey: Self.preferenceKey("learnedKeys", profile: initialProfile)) as? [Int] ?? []
        super.init()
        persistPages()
        IOHIDManagerSetDeviceMatching(manager, (keyboardUsage as [String: Any]).merging(["Transport": "USB"]) { lhs, _ in lhs } as CFDictionary)
        IOHIDManagerRegisterInputValueCallback(manager, { context, result, _, value in
            guard result == kIOReturnSuccess, let context else { return }
            let element = IOHIDValueGetElement(value)
            let device = IOHIDElementGetDevice(element)
            var registryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &registryID) == kIOReturnSuccess else { return }
            let deck = Unmanaged<Deck>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                guard deck.selectedKeyboard?.registryID == registryID, IOHIDElementGetUsagePage(element) == 7 else { return }
                let usage = Int(IOHIDElementGetUsage(element))
                guard (4...0xe7).contains(usage) else { return }
                deck.receive(usage, down: IOHIDValueGetIntegerValue(value) != 0)
            }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        refreshSpaceSnap()
        refreshLoginStatus()
        refreshPermissions()
        openListener()
        refreshDevice()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPermissions()
                self?.refreshDevice()
                self?.refreshSpaceSnap()
            }
        }
        if backgroundLaunch || preferences.bool(forKey: "runDeck") { start() }
        if !backgroundLaunch { showEditor() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showEditor()
        return false
    }

    private func showEditor() {
        NSApp.setActivationPolicy(.regular)
        let window: NSWindow
        if let editorWindow {
            window = editorWindow
        } else {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.title = "Keypad Deck"
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            let hosting = NSHostingController(rootView: DeckView(deck: self))
            hosting.sizingOptions = []
            window.contentViewController = hosting
            window.contentMinSize = NSSize(width: 840, height: 520)
            window.setContentSize(NSSize(width: 880, height: 560))
            window.delegate = self
            window.center()
            editorWindow = window
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === editorWindow else { return }
        // Keep the editor draft in memory while its window is closed.
        Task { @MainActor in
            if !window.isVisible { NSApp.setActivationPolicy(.accessory) }
        }
    }

    private func installMainMenu() {
        let main = NSMenu()
        let application = NSMenuItem()
        let appMenu = NSMenu(title: "Keypad Deck")
        appMenu.addItem(withTitle: "Quit Keypad Deck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        application.submenu = appMenu
        main.addItem(application)

        let edit = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = editMenu
        main.addItem(edit)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Editor", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshLoginStatus()
    }

    private func refreshLoginStatus() {
        let current = loginService.status
        if loginStatus != current { loginStatus = current }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try loginService.register()
            } else {
                try loginService.unregister()
            }
        } catch {
            refreshLoginStatus()
            if loginStatus != .requiresApproval { feedback = error.localizedDescription }
            return
        }
        refreshLoginStatus()
        feedback = enabled ? "Launch at login enabled" : "Launch at login disabled"
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        releaseDevice()
        IOHIDManagerClose(manager, 0)
    }

    private func openListener() {
        guard !listening, hasInputMonitoring else { return }
        listening = IOHIDManagerOpen(manager, 0) == kIOReturnSuccess
    }

    private func refreshPermissions() {
        let input = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        let accessibility = AXIsProcessTrusted() && CGPreflightPostEventAccess()
        if hasInputMonitoring != input { hasInputMonitoring = input }
        if hasAccessibility != accessibility { hasAccessibility = accessibility }
        if active && !input { pause() }
    }

    func requestInputMonitoring() {
        let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        if !granted {
            _ = CGRequestListenEventAccess()
            // Ask WindowServer to authorize a listen-only tap. It is never
            // scheduled, so this authorization check reads no key events.
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                eventsOfInterest: 1 << CGEventType.keyDown.rawValue,
                callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil
            )
            if let tap { CFMachPortInvalidate(tap) }
        }
        refreshPermissions()
        if !hasInputMonitoring {
            feedback = "Follow the macOS permission prompt, then return to Keypad Deck."
        }
    }

    func openPermissionSettings(inputMonitoring: Bool) {
        let anchor = inputMonitoring ? "Privacy_ListenEvent" : "Privacy_Accessibility"
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        if !NSWorkspace.shared.open(url) {
            feedback = "Open Privacy & Security in System Settings."
        }
    }

    func start() {
        guard !active else { return }
        refreshPermissions()
        guard hasInputMonitoring else { return }
        openListener()
        guard listening else {
            status = "Could not open the keypad listener"
            return
        }
        active = true
        preferences.set(true, forKey: "runDeck")
        refreshDevice()
    }

    func pause() {
        active = false
        preferences.set(false, forKey: "runDeck")
        releaseDevice()
        if capturedKeyboard == nil { status = "Deck paused" }
    }

    private func releaseDevice() {
        returnFromTemporaryPage()
        finishAppSwitcher(cancel: true)
        cancelPendingOverrides()
        pressed.removeAll()
        togglePresses.removeAll()
        stopPlayback()
        for usage in Array(latchedKeys) { releaseLatchedKey(for: usage) }
        for usage in Array(heldModifiers.keys) { releaseModifier(for: usage) }
        do {
            if let appliedMapping { try restoreMapping(appliedMapping) }
            appliedMapping = nil
            capturedKeyboard = nil
            if let watchdog, let pipe = watchdog.standardInput as? Pipe {
                try? pipe.fileHandleForWriting.close()
                watchdog.waitUntilExit()
            }
            watchdog = nil
        } catch {
            status = "Could not restore keyboard: \(error.localizedDescription)"
        }
    }

    var usesLogiLinkLayout: Bool { profileID == USBKeyboard.logiLinkProfile }

    var layoutKeys: [DeckKey] {
        usesLogiLinkLayout ? logiLinkKeys : learnedUsages.map { DeckKey(id: $0, label: labelForUsage($0)) }
    }

    func chooseKeyboard(_ keyboard: USBKeyboard, useLogiLinkLayout: Bool = false) {
        let nextProfile = useLogiLinkLayout ? USBKeyboard.logiLinkProfile : keyboard.profileID
        if selectedKeyboard?.registryID != keyboard.registryID || profileID != nextProfile {
            releaseDevice()
            guard capturedKeyboard == nil else { return }
            learning = false
            lastPressed = nil
            learnedKey = nil
        }
        selectedKeyboardID = keyboard.id
        selectedKeyboard = keyboard
        preferences.set(keyboard.id, forKey: "selectedUSBKeyboard")
        if profileID != nextProfile {
            let loaded = Self.loadPages(preferences, profile: nextProfile)
            profileID = nextProfile
            pages = loaded.pages
            activePageID = loaded.active
            learnedUsages = preferences.array(forKey: preferenceKey("learnedKeys")) as? [Int] ?? []
            preferences.set(profileID, forKey: "selectedKeyboardProfile")
            persistPages()
        }
        refreshDevice()
    }

    func toggleLearning() {
        guard selectedKeyboard != nil, hasInputMonitoring, !usesLogiLinkLayout else { return }
        openListener()
        guard listening else { return }
        if !learning { learnedKey = nil }
        learning.toggle()
    }

    private func refreshDevice() {
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        let available = devices.compactMap(USBKeyboard.init).sorted { ($0.name, $0.port) < ($1.name, $1.port) }
        if keyboards != available { keyboards = available }
        let matching = available.filter { usesLogiLinkLayout ? $0.isLogiLink : $0.profileID == profileID }
        let exact = matching.first { $0.id == selectedKeyboardID }
        let resolved = exact ?? (matching.count == 1 ? matching.first : nil)
        if let resolved, selectedKeyboardID != resolved.id {
            selectedKeyboardID = resolved.id
            preferences.set(resolved.id, forKey: "selectedUSBKeyboard")
        }
        if selectedKeyboard != resolved {
            learning = false
            selectedKeyboard = resolved
        }
        if connected != (resolved != nil) { connected = resolved != nil }

        guard active else { return }
        guard let resolved else {
            if capturedKeyboard != nil { releaseDevice() }
            if capturedKeyboard == nil { status = "Choose or reconnect a USB keyboard" }
            return
        }

        let keys = usesLogiLinkLayout
            ? Set(logiLinkKeys.map(\.id))
            : Set(pages.flatMap { $0.assignments.keys }).intersection(learnedUsages)
        let desired = keys.isEmpty ? nil : DeviceMapping(match: resolved.match, keys: keys)
        guard capturedKeyboard != resolved || appliedMapping != desired else { return }
        releaseDevice()
        guard capturedKeyboard == nil else { return }
        capturedKeyboard = resolved
        guard let desired else {
            status = "Deck active"
            return
        }
        do {
            let existing = try currentMapping(desired)
            guard !existing.contains("HIDKeyboardModifierMappingSrc") || deckOwnsMapping(existing, keys: keys) else {
                throw DeckError("This keyboard already has a macOS key mapping.")
            }
            guard let executable = Bundle.main.executableURL else { throw DeckError("The recovery helper is unavailable.") }
            let helper = Process()
            helper.executableURL = executable
            helper.arguments = ["--restore-on-exit", try JSONEncoder().encode(desired).base64EncodedString()]
            helper.standardInput = Pipe()
            try helper.run()
            watchdog = helper
            appliedMapping = desired

            let mappings = keys.sorted().map {
                ["HIDKeyboardModifierMappingSrc": hidKeyboardPage + $0,
                 "HIDKeyboardModifierMappingDst": hidKeyboardPage]
            }
            let payload = String(decoding: try JSONEncoder().encode(["UserKeyMapping": mappings]), as: UTF8.self)
            _ = try hidutil(desired.match, ["--set", payload])
            guard try deckOwnsMapping(currentMapping(desired), keys: keys) else {
                throw DeckError("macOS did not apply the keyboard mapping.")
            }
            status = "Deck active"
        } catch {
            releaseDevice()
            active = false
            preferences.set(false, forKey: "runDeck")
            status = error.localizedDescription
        }
    }

    func assignment(for key: Int, on page: UUID) -> Assignment? {
        pages.first { $0.id == page }?.assignments[key]
    }

    var activePageName: String {
        pages.first { $0.id == activePageID }?.name ?? "Main"
    }

    @discardableResult
    func addPage(named name: String) -> UUID {
        let page = LayoutPage(name: name)
        pages.append(page)
        persistPages()
        return page.id
    }

    func renamePage(_ page: UUID, to name: String) {
        guard let index = pages.firstIndex(where: { $0.id == page }) else { return }
        pages[index].name = name
        persistPages()
    }

    func activatePage(_ page: UUID) {
        guard pages.contains(where: { $0.id == page }) else { return }
        returnFromTemporaryPage()
        activePageID = page
        preferences.set(page.uuidString, forKey: preferenceKey("activeLayoutPage"))
    }

    private func persistPages() {
        do {
            preferences.set(try JSONEncoder().encode(pages), forKey: preferenceKey("layoutPages"))
            if preferences.string(forKey: preferenceKey("activeLayoutPage")) == nil {
                preferences.set(activePageID.uuidString, forKey: preferenceKey("activeLayoutPage"))
            }
        } catch {
            feedback = "Could not save layout pages: \(error.localizedDescription)"
        }
    }

    func save(_ assignment: Assignment, for key: Int, on page: UUID) {
        guard let index = pages.firstIndex(where: { $0.id == page }) else { return }
        if activePageID == page {
            togglePresses.removeValue(forKey: key)
            releaseLatchedKey(for: key)
            releaseModifier(for: key)
            finishTemporaryVisitIfReady()
        }
        pages[index].assignments[key] = assignment.kind == .none ? nil : assignment
        feedback = "Saved \(labelForUsage(key))"
        persistPages()
        refreshDevice()
    }

    private func receive(_ usage: Int, down: Bool) {
        if learning && down {
            learning = false
            if appliedMapping?.keys.contains(usage) == true { keyUp(usage) }
            if !learnedUsages.contains(usage) {
                learnedUsages.append(usage)
                preferences.set(learnedUsages, forKey: preferenceKey("learnedKeys"))
            }
            learnedKey = usage
            return
        }
        guard active, appliedMapping?.keys.contains(usage) == true else { return }
        if down { keyDown(usage) } else { keyUp(usage) }
    }

    private func keyDown(_ usage: Int) {
        guard pressed.insert(usage).inserted else { return }
        lastPressed = usage

        if let switcherKey {
            if usage == 0x58 || usage == 0x28 {
                finishAppSwitcher(cancel: false)
            } else if usage == switcherKey {
                if !sendSwitcherKey(48) { finishAppSwitcher(cancel: true) }
            } else if let action = assignment(for: usage, on: activePageID),
                      action.kind == .shortcut, action.strokes.first?.code == 53,
                      action.strokes.first?.flags == 0 {
                finishAppSwitcher(cancel: true)
            }
            return
        }

        guard pendingOverrides[usage] == nil else { return }

        // A latched output stays owned by the physical key that started it.
        if latchedKeys.contains(usage) {
            togglePresses[usage] = (ProcessInfo.processInfo.systemUptime, true)
            return
        }

        if applyLatchOverride(for: usage) { return }
        if let visit = temporaryVisit, visit.actionKey == nil, visit.activation == .toggle, visit.trigger == usage {
            returnFromTemporaryPage()
            return
        }
        guard let action = assignment(for: usage, on: activePageID) else { return }
        dispatch(action, for: usage, assignmentPage: activePageID)
    }

    private func applyLatchOverride(for usage: Int) -> Bool {
        for source in latchRules.reversed() where !pressed.contains(source.owner) {
            guard let rule = source.rules.first(where: { $0.trigger == usage }) else { continue }
            if rule.releaseLatch {
                togglePresses.removeValue(forKey: source.owner)
                releaseLatchedKey(for: source.owner)
                finishTemporaryVisitIfReady()
            }

            let next: Assignment?
            let page: UUID
            switch rule.result {
            case .runOriginal:
                page = activePageID
                next = assignment(for: usage, on: page)
            case .runAnother:
                page = source.page
                next = rule.replacement.flatMap { assignment(for: $0, on: page) }
            case .suppress:
                return true
            }
            guard let next else { return true }
            if rule.delayMilliseconds <= 0 {
                dispatch(next, for: usage, assignmentPage: page)
            } else {
                pendingOverrides[usage] = Task { [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(rule.delayMilliseconds))
                    } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.pendingOverrides.removeValue(forKey: usage)
                    self.dispatch(next, for: usage, assignmentPage: page)
                }
            }
            return true
        }
        return false
    }

    private func cancelPendingOverrides() {
        for task in pendingOverrides.values { task.cancel() }
        pendingOverrides.removeAll()
    }

    private func dispatch(_ action: Assignment, for usage: Int, assignmentPage: UUID) {
        if let visit = temporaryVisit, let key = visit.actionKey {
            guard key == usage else { return }
            // Only a second press to release a latch is meaningful here.
            return
        }
        if action.kind == .page {
            navigate(action, trigger: usage)
            if !pressed.contains(usage), temporaryVisit?.activation == .hold {
                returnFromTemporaryPage()
            }
            return
        }

        let visitID = temporaryVisit?.id
        if visitID != nil { temporaryVisit?.actionKey = usage }
        let finished: () -> Void = { [weak self] in
            guard let self, let visitID, self.temporaryVisit?.id == visitID else { return }
            self.temporaryVisit?.actionFinished = true
            self.finishTemporaryVisitIfReady()
        }

        if action.kind == .appSwitcher {
            beginAppSwitcher(for: usage, completion: visitID == nil ? nil : finished)
        } else if action.togglesOnPress {
            let time = ProcessInfo.processInfo.systemUptime
            beginTogglePress(action, for: usage, at: time)
            if latchedKeys.contains(usage), let rules = action.latchOverrides, !rules.isEmpty {
                latchRules.append((usage, assignmentPage, rules))
            }
            if !pressed.contains(usage) { endTogglePress(for: usage, at: time) }
            finished()
        } else if action.kind == .shortcut, let modifier = action.modifier {
            pressModifier(modifier, for: usage)
            if !pressed.contains(usage) { releaseModifier(for: usage) }
            finished()
        } else {
            run(action, completion: visitID == nil ? nil : finished)
        }
    }

    private func keyUp(_ usage: Int) {
        guard pressed.remove(usage) != nil else { return }
        endTogglePress(for: usage, at: ProcessInfo.processInfo.systemUptime)
        if !latchedKeys.contains(usage) { releaseModifier(for: usage) }
        if lastPressed == usage { releaseCount &+= 1 }
        if let visit = temporaryVisit, visit.activation == .hold,
           visit.trigger == usage, visit.actionKey == nil {
            returnFromTemporaryPage()
        } else {
            finishTemporaryVisitIfReady()
        }
    }

    private func navigate(_ action: Assignment, trigger: Int) {
        guard let command = action.pageCommand,
              let index = pages.firstIndex(where: { $0.id == activePageID }) else { return }
        switch command {
        case .next: activatePage(pages[(index + 1) % pages.count].id)
        case .previous: activatePage(pages[(index + pages.count - 1) % pages.count].id)
        case .jump:
            if let target = action.targetPage { activatePage(target) }
        case .temporary:
            guard let target = action.targetPage, target != activePageID,
                  pages.contains(where: { $0.id == target }) else { return }
            let origin = temporaryVisit?.origin ?? activePageID
            let activation = action.pageActivation ?? .tap
            if target == origin {
                returnFromTemporaryPage()
                return
            }
            temporaryVisit = TemporaryPageVisit(origin: origin, trigger: trigger, activation: activation)
            temporaryPage = true
            activePageID = target
        }
    }

    private func finishTemporaryVisitIfReady() {
        guard let visit = temporaryVisit, let key = visit.actionKey,
              visit.actionFinished, !pressed.contains(key), !latchedKeys.contains(key) else { return }
        returnFromTemporaryPage()
    }

    private func returnFromTemporaryPage() {
        guard let visit = temporaryVisit else { return }
        temporaryVisit = nil
        temporaryPage = false
        activePageID = visit.origin
    }

    private func beginAppSwitcher(for usage: Int, completion: (() -> Void)?) {
        refreshPermissions()
        guard hasAccessibility else {
            feedback = "Allow Accessibility to open the app switcher."
            completion?()
            return
        }
        // A physical Command key must remain under the user's control.
        if CGEventSource.flagsState(.hidSystemState).contains(.maskCommand) {
            feedback = "Release Command before opening the app switcher."
            completion?()
            return
        }

        cancelPendingOverrides()
        pressModifier(.command, for: Self.switcherModifierOwner)
        guard heldModifiers[Self.switcherModifierOwner] != nil else {
            completion?()
            return
        }
        switcherKey = usage
        switcherCompletion = completion
        if sendSwitcherKey(48) {
            feedback = "App Switcher open. Press Enter to select."
        } else {
            finishAppSwitcher(cancel: true)
        }
    }

    private func sendSwitcherKey(_ code: CGKeyCode) -> Bool {
        guard let down = CGEvent(keyboardEventSource: modifierSource, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: modifierSource, virtualKey: code, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private func finishAppSwitcher(cancel: Bool) {
        guard switcherKey != nil else { return }
        if cancel { _ = sendSwitcherKey(53) }
        switcherKey = nil
        let completion = switcherCompletion
        switcherCompletion = nil
        releaseModifier(for: Self.switcherModifierOwner)
        feedback = cancel ? "App Switcher cancelled" : "App selected"
        completion?()
    }

    private func beginTogglePress(_ action: Assignment, for usage: Int, at time: TimeInterval) {
        let alreadyLatched = latchedKeys.contains(usage)
        if !alreadyLatched { holdToggleKey(action, for: usage) }
        if latchedKeys.contains(usage) {
            togglePresses[usage] = (time, alreadyLatched)
        }
    }

    private func endTogglePress(for usage: Int, at time: TimeInterval) {
        guard let press = togglePresses.removeValue(forKey: usage) else { return }
        if press.wasLatched || time - press.started >= longPressThreshold {
            releaseLatchedKey(for: usage)
        }
    }

    private func holdToggleKey(_ action: Assignment, for usage: Int) {
        refreshPermissions()
        guard hasAccessibility else {
            feedback = "Allow Accessibility to send keyboard actions."
            return
        }
        if let modifier = action.modifier {
            pressModifier(modifier, for: usage)
            guard heldModifiers[usage] != nil else { return }
        } else if let stroke = action.strokes.first {
            let code = Int64(stroke.code)
            let matchingKey = heldKeyUps.values.contains { $0.getIntegerValueField(.keyboardEventKeycode) == code }
            let playingKey = pendingKeyUp?.type == .keyUp && pendingKeyUp?.getIntegerValueField(.keyboardEventKeycode) == code
            guard !matchingKey, !playingKey, !CGEventSource.keyState(.hidSystemState, key: stroke.code) else {
                feedback = "That key is already held down."
                return
            }
            guard let (down, up) = events(for: stroke, source: modifierSource) else { return }
            heldKeyUps[usage] = up
            down.post(tap: .cghidEventTap)
        } else {
            return
        }
        latchedKeys.insert(usage)
        feedback = "Holding \(action.modifier?.rawValue ?? action.strokes.first?.title ?? "key")"
    }

    private func releaseLatchedKey(for usage: Int) {
        guard latchedKeys.remove(usage) != nil else { return }
        latchRules.removeAll { $0.owner == usage }
        if let up = heldKeyUps.removeValue(forKey: usage) {
            up.flags = CGEventSource.flagsState(.hidSystemState)
            up.post(tap: .cghidEventTap)
        }
        releaseModifier(for: usage)
        feedback = "Released held key"
    }

    private func pressModifier(_ modifier: DeckModifier, for usage: Int) {
        refreshPermissions()
        guard hasAccessibility else {
            feedback = "Allow Accessibility to send keyboard actions."
            return
        }
        let alreadyHeld = heldModifiers.values.contains(modifier)
        heldModifiers[usage] = modifier
        if !alreadyHeld { postModifier(modifier, down: true) }
    }

    private func releaseModifier(for usage: Int) {
        guard let modifier = heldModifiers.removeValue(forKey: usage),
              !heldModifiers.values.contains(modifier) else { return }
        postModifier(modifier, down: false)
    }

    private func postModifier(_ modifier: DeckModifier, down: Bool) {
        guard let event = CGEvent(keyboardEventSource: modifierSource, virtualKey: modifier.keyCode, keyDown: down) else { return }
        event.type = .flagsChanged
        var flags = CGEventSource.flagsState(.hidSystemState)
        if down {
            flags.insert(modifier.flag)
        } else if modifier.rightKeyCode.map({ !CGEventSource.keyState(.hidSystemState, key: $0) }) ?? true {
            flags.remove(modifier.flag)
        }
        for held in heldModifiers.values { flags.insert(held.flag) }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    private func refreshSpaceSnap() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: SpaceSnapCommand.bundleID)
            .first { !$0.isTerminated }
        let candidate = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: SpaceSnapCommand.bundleID)
        let installed = candidate.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        if spaceSnapURL != installed { spaceSnapURL = installed }
        if spaceSnapRunning != (running != nil) { spaceSnapRunning = running != nil }
    }

    func openSpaceSnap() {
        refreshSpaceSnap()
        if let spaceSnapURL { NSWorkspace.shared.open(spaceSnapURL) }
    }

    private func runSpaceSnap(_ command: SpaceSnapCommand, completion: (() -> Void)?) {
        refreshSpaceSnap()
        guard spaceSnapRunning else {
            feedback = "Open SpaceSnap before using its commands."
            completion?()
            return
        }
        let data = UserDefaults(suiteName: SpaceSnapCommand.bundleID)?.data(forKey: "settings")
        guard let stroke = command.resolveStroke(settingsData: data) else {
            feedback = "Enable this shortcut in SpaceSnap settings."
            completion?()
            return
        }
        run(Assignment(kind: .shortcut, strokes: [stroke]), completion: completion)
    }

    private func run(_ action: Assignment, completion: (() -> Void)? = nil) {
        switch action.kind {
        case .none, .page, .appSwitcher:
            completion?()
        case .spaceSnap:
            if let command = action.spaceSnapCommand {
                runSpaceSnap(command, completion: completion)
            } else {
                completion?()
            }
        case .shortcut, .sequence, .text:
            refreshPermissions()
            guard hasAccessibility else {
                feedback = "Allow Accessibility to send keyboard actions."
                completion?()
                return
            }
            pendingKeyboardActions.append((action, completion))
            if playback == nil {
                playback = Task { await playKeyboardActions() }
            }
        case .app:
            do {
                guard let bookmark = action.bookmark else {
                    completion?()
                    return
                }
                var stale = false
                let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
                NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
                    DispatchQueue.main.async {
                        if let error { self.feedback = error.localizedDescription }
                        completion?()
                    }
                }
            } catch {
                feedback = error.localizedDescription
                completion?()
            }
        case .script:
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", action.script]
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { process in
                let status = process.terminationStatus
                DispatchQueue.main.async {
                    self.feedback = status == 0 ? "Script finished" : "Script exited with status \(status)"
                    completion?()
                }
            }
            do {
                try process.run()
                feedback = "Script running"
            } catch {
                feedback = error.localizedDescription
                completion?()
            }
        }
    }

    private func playKeyboardActions() async {
        let source = CGEventSource(stateID: .privateState)
        while !pendingKeyboardActions.isEmpty && !Task.isCancelled {
            let (action, completion) = pendingKeyboardActions.removeFirst()
            if action.kind == .text {
                for character in action.text ?? "" {
                    guard !Task.isCancelled else { return }
                    sendText(character, source: source)
                    try? await Task.sleep(for: .milliseconds(8))
                }
                completion?()
                continue
            }
            let strokes = action.kind == .shortcut ? Array(action.strokes.prefix(1)) : action.strokes
            for stroke in strokes {
                guard !Task.isCancelled else { return }
                if stroke.media == nil,
                   heldKeyUps.values.contains(where: { $0.getIntegerValueField(.keyboardEventKeycode) == Int64(stroke.code) }) {
                    continue
                }
                guard let (down, up) = events(for: stroke, source: source) else { continue }
                pendingKeyUp = up
                down.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(stroke.hold))
                guard !Task.isCancelled else { return }
                up.post(tap: .cghidEventTap)
                pendingKeyUp = nil
                try? await Task.sleep(for: .milliseconds(stroke.gap))
            }
            completion?()
        }
        if !Task.isCancelled { playback = nil }
    }

    private func events(for stroke: Stroke, source: CGEventSource?) -> (CGEvent, CGEvent)? {
        if let media = stroke.media {
            guard let down = media.event(down: true), let up = media.event(down: false) else { return nil }
            return (down, up)
        }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: stroke.code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: stroke.code, keyDown: false) else { return nil }
        var flags = CGEventFlags(rawValue: stroke.flags)
        for modifier in heldModifiers.values { flags.insert(modifier.flag) }
        down.flags = flags
        up.flags = flags
        return (down, up)
    }

    private func sendText(_ character: Character, source: CGEventSource?) {
        let code: CGKeyCode
        switch character {
        case "\n", "\r", "\r\n": code = 36
        case "\t": code = 48
        default: code = 0
        }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return }
        if code == 0 {
            let units = Array(String(character).utf16)
            units.withUnsafeBufferPointer {
                down.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
                up.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
            }
        }
        down.flags = []
        up.flags = []
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func stopPlayback() {
        playback?.cancel()
        playback = nil
        pendingKeyboardActions.removeAll()
        pendingKeyUp?.post(tap: .cghidEventTap)
        pendingKeyUp = nil
    }

}

final class EditorState: ObservableObject {
    @Published var selected = 0x53
    @Published var keyBank = 0
    @Published var draft = Assignment()
    @Published var recording = false
    @Published var showTiming = false
    @Published var dirty = false
    @Published var pendingKey: Int?
    @Published var pageID: UUID?
    @Published var pendingPage: UUID?
    @Published var showingPageName = false
    @Published var renamingPage = false
    @Published var pageNameDraft = ""
    var monitor: Any?
}

struct DeckView: View {
    @ObservedObject var deck: Deck
    @StateObject private var editorState = EditorState()

    private var editedPage: UUID { editorState.pageID ?? deck.activePageID }
    private var selectedKey: DeckKey? { deck.layoutKeys.first { $0.id == editorState.selected } }
    private var bankCount: Int { max(1, (deck.layoutKeys.count + 19) / 20) }
    private var visibleRows: [[DeckKey]] {
        if deck.usesLogiLinkLayout { return logiLinkRows }
        let keys = Array(deck.layoutKeys.dropFirst(editorState.keyBank * 20).prefix(20))
        return stride(from: 0, to: keys.count, by: 4).map { Array(keys[$0..<min($0 + 4, keys.count)]) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.3x3.fill")
                    .font(.title2)
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Keypad Deck").font(.title2.bold())
                    Text(deck.hasInputMonitoring ? deck.status : "Enable Input Monitoring to start")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if !deck.hasInputMonitoring {
                    Button("Request Input Monitoring") { deck.requestInputMonitoring() }
                    Button("Settings") { deck.openPermissionSettings(inputMonitoring: true) }
                } else if !deck.hasAccessibility {
                    Button("Open Accessibility") { deck.openPermissionSettings(inputMonitoring: false) }
                }
                Button(deck.active ? "Pause Deck" : "Start Deck") {
                    if deck.active { deck.pause() } else { deck.start() }
                }
                .buttonStyle(.borderedProminent)
                .tint(deck.active ? .gray : .teal)
                .disabled(!deck.hasInputMonitoring)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    deviceControls
                    pageControls
                    ForEach(Array(visibleRows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8) {
                            ForEach(row) { key in tile(key) }
                        }
                    }
                    if let id = deck.lastPressed, let key = deck.layoutKeys.first(where: { $0.id == id }) {
                        Label("Last pressed: \(key.label)", systemImage: "waveform")
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityValue(String(deck.releaseCount))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(width: 380, alignment: .leading)
                .background(.quaternary.opacity(0.35))
                Divider()
                if selectedKey != nil {
                    editor
                } else {
                    ContentUnavailableView("No Key Selected", systemImage: "keyboard",
                                           description: Text("Learn a key or select a tile to assign an action."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            HStack {
                Circle().fill(deck.connected ? .teal : .gray).frame(width: 7, height: 7)
                Text(deck.connected ? "USB keyboard connected" : "USB keyboard disconnected")
                Toggle("Launch at Login", isOn: Binding(
                    get: { deck.loginStatus == .enabled || deck.loginStatus == .requiresApproval },
                    set: { deck.setLaunchAtLogin($0) }
                ))
                if deck.loginStatus == .requiresApproval {
                    Button("Approve in Settings") { SMAppService.openSystemSettingsLoginItems() }
                }
                Spacer()
                Text(deck.feedback).lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { select(deck.layoutKeys.first?.id ?? 0, page: editedPage) }
        .onChange(of: deck.profileID) {
            editorState.keyBank = 0
            select(deck.layoutKeys.first?.id ?? 0, page: deck.activePageID)
        }
        .onChange(of: deck.learnedKey) { _, usage in
            guard let usage, let index = deck.layoutKeys.firstIndex(where: { $0.id == usage }) else { return }
            editorState.keyBank = index / 20
            requestSelection(usage)
        }
        .onChange(of: deck.activePageID) { oldPage, newPage in
            if editorState.pageID == oldPage, !editorState.dirty, !editorState.recording {
                select(editorState.selected, page: newPage)
            }
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            stopRecording()
        }
        .confirmationDialog("Save changes to \(selectedKey?.label ?? "key")?", isPresented: Binding(
            get: { editorState.pendingKey != nil },
            set: { if !$0 { editorState.pendingKey = nil; editorState.pendingPage = nil } }
        ), titleVisibility: .visible) {
            if editorState.draft.isValid {
                Button("Save and Switch") {
                    if let pendingKey = editorState.pendingKey {
                        let page = editorState.pendingPage
                        save()
                        select(pendingKey, page: page)
                    }
                }
            }
            Button("Discard Changes", role: .destructive) {
                if let pendingKey = editorState.pendingKey { select(pendingKey, page: editorState.pendingPage) }
            }
            Button("Keep Editing", role: .cancel) {
                editorState.pendingKey = nil
                editorState.pendingPage = nil
            }
        }
        .alert(editorState.renamingPage ? "Rename Page" : "New Layout Page", isPresented: $editorState.showingPageName) {
            TextField("Page name", text: $editorState.pageNameDraft)
            Button("Cancel", role: .cancel) {}
            Button(editorState.renamingPage ? "Rename" : "Add Page") {
                let name = editorState.pageNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                if editorState.renamingPage {
                    deck.renamePage(editedPage, to: name)
                } else {
                    requestSelection(editorState.selected, page: deck.addPage(named: name))
                }
            }
        }
    }

    private var deviceControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Menu {
                if deck.keyboards.isEmpty { Text("No external USB keyboards found") }
                ForEach(deck.keyboards) { keyboard in
                    if keyboard.isLogiLink {
                        Button("LogiLink ID0120 · USB \(String(keyboard.port, radix: 16))") { deck.chooseKeyboard(keyboard, useLogiLinkLayout: true) }
                    }
                    let name = keyboard.isLogiLink ? "\(keyboard.name) (Learn Keys)" : keyboard.name
                    Button("\(name) · USB \(String(keyboard.port, radix: 16))") {
                        deck.chooseKeyboard(keyboard)
                    }
                }
            } label: {
                Label(deck.usesLogiLinkLayout ? "LogiLink ID0120" :
                      (deck.keyboards.first { $0.id == deck.selectedKeyboardID }?.name ?? "Choose USB Keyboard"),
                      systemImage: "keyboard")
                    .lineLimit(1)
            }
            .disabled(editorState.dirty || editorState.recording)
            .help("Save or revert your edits before changing keyboards.")

            if !deck.usesLogiLinkLayout {
                HStack {
                    Button(deck.learning ? "Cancel Learning" : "Learn Key") { deck.toggleLearning() }
                        .disabled(!deck.connected || !deck.hasInputMonitoring || editorState.recording)
                    if deck.learning { Text("Press a key on the selected USB keyboard").font(.caption) }
                    Spacer(minLength: 0)
                    if bankCount > 1 {
                        Button { editorState.keyBank -= 1 } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel("Previous Key Set")
                            .disabled(editorState.keyBank == 0)
                        Text("\(editorState.keyBank + 1)/\(bankCount)").font(.caption.monospacedDigit())
                        Button { editorState.keyBank += 1 } label: { Image(systemName: "chevron.right") }
                            .accessibilityLabel("Next Key Set")
                            .disabled(editorState.keyBank == bankCount - 1)
                    }
                }
            }
        }
    }

    private var pageControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Picker("Edit Page", selection: Binding(
                    get: { editedPage },
                    set: { requestSelection(editorState.selected, page: $0) }
                )) {
                    ForEach(deck.pages) { page in
                        Text(page.name).tag(page.id)
                    }
                }
                Button {
                    editorState.renamingPage = false
                    editorState.pageNameDraft = "Page \(deck.pages.count + 1)"
                    editorState.showingPageName = true
                } label: { Image(systemName: "plus") }
                .help("Add Page")
                .accessibilityLabel("Add Page")
                Button {
                    editorState.renamingPage = true
                    editorState.pageNameDraft = deck.pages.first(where: { $0.id == editedPage })?.name ?? ""
                    editorState.showingPageName = true
                } label: { Image(systemName: "pencil") }
                .help("Rename Page")
                .accessibilityLabel("Rename Page")
            }
            HStack {
                Text(deck.temporaryPage ? "Temporary: \(deck.activePageName)" : "Active: \(deck.activePageName)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Activate Page") { deck.activatePage(editedPage) }
                    .disabled(editedPage == deck.activePageID && !deck.temporaryPage)
            }
        }
        .controlSize(.small)
        .font(.caption)
        .padding(.bottom, 5)
    }

    private func requestSelection(_ key: Int, page: UUID? = nil) {
        stopRecording()
        if editorState.dirty {
            editorState.pendingPage = page
            editorState.pendingKey = key
        } else {
            select(key, page: page)
        }
    }

    private func tile(_ key: DeckKey) -> some View {
        let assignment = deck.assignment(for: key.id, on: editedPage)
        let held = editedPage == deck.activePageID && deck.latchedKeys.contains(key.id)
        let pageName = assignment?.kind == .page
            ? deck.pages.first { $0.id == assignment?.targetPage }?.name
            : nil
        return Button {
            guard key.id != editorState.selected else { return }
            requestSelection(key.id)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(key.label).font(.system(.subheadline, design: .monospaced, weight: .semibold))
                Text(held ? "Holding" : (pageName ?? assignment?.subtitle ?? "—"))
                    .font(.caption2).foregroundStyle(held ? Color.teal : Color.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .padding(.horizontal, 8)
            .background(editorState.selected == key.id ? Color.teal.opacity(0.19) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(editorState.selected == key.id ? Color.teal : Color.secondary.opacity(0.18))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(key.label)
        .accessibilityValue(held ? "Holding" : (pageName ?? assignment?.subtitle ?? "Unassigned"))
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Configure \(selectedKey?.label ?? "key")").font(.title2.bold())
            Picker("Action", selection: $editorState.draft.kind) {
                ForEach(ActionKind.allCases.filter {
                    $0 != .spaceSnap || deck.spaceSnapURL != nil || editorState.draft.kind == .spaceSnap
                }) { Text($0.rawValue).tag($0) }
            }
            .onChange(of: editorState.draft.kind) { _, _ in
                stopRecording()
            }
            .onChange(of: editorState.draft) { _, _ in editorState.dirty = editorState.draft != (deck.assignment(for: editorState.selected, on: editedPage) ?? Assignment()) }

            if editorState.draft.kind != .none {
                TextField("Button name", text: $editorState.draft.label, prompt: Text("Optional, shown on the keypad tile"))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch editorState.draft.kind {
                    case .none:
                        Text("Choose an action to assign this button.").foregroundStyle(.secondary)
                    case .shortcut, .sequence:
                        strokeEditor
                    case .text:
                        Text("Text to type").font(.headline)
                        TextEditor(text: Binding(
                            get: { editorState.draft.text ?? "" },
                            set: { editorState.draft.text = $0 }
                        ))
                        .frame(minHeight: 125)
                        .border(.secondary.opacity(0.25))
                        .accessibilityLabel("Text to type")
                    case .app:
                        Button("Choose Application…", action: chooseApp)
                        if !editorState.draft.appName.isEmpty { Text(editorState.draft.appName) }
                    case .spaceSnap:
                        Picker("Command", selection: $editorState.draft.spaceSnapCommand) {
                            Text("Choose a command").tag(nil as SpaceSnapCommand?)
                            ForEach(SpaceSnapCommand.allCases) { command in
                                Text(command.title).tag(Optional(command))
                            }
                        }
                        if deck.spaceSnapURL == nil {
                            Text("SpaceSnap is not installed.").foregroundStyle(.secondary)
                        } else if !deck.spaceSnapRunning {
                            Button("Open SpaceSnap") { deck.openSpaceSnap() }
                        } else {
                            Text("SpaceSnap switches the display under the pointer.").foregroundStyle(.secondary)
                        }
                    case .page:
                        pageAssignmentEditor
                    case .appSwitcher:
                        Text("Press to open the macOS app switcher. Press again to cycle, then press keypad Enter to select.")
                            .foregroundStyle(.secondary)
                    case .script:
                        Text("Shell script").font(.headline)
                        TextEditor(text: $editorState.draft.script)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 143)
                            .border(.secondary.opacity(0.25))
                            .accessibilityLabel("Shell script")
                        Text("Runs with zsh from your home folder.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 4)
            }
            HStack {
                Button("Revert") { select(editorState.selected) }.disabled(!editorState.dirty)
                Spacer()
                if let missing = editorState.draft.missingInput, !editorState.recording {
                    Text(missing).font(.caption).foregroundStyle(.secondary)
                }
                Button("Save Assignment", action: save)
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)
                    .disabled(!editorState.dirty || !editorState.draft.isValid || (editorState.recording && editorState.draft.kind == .shortcut))
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var pageAssignmentEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Command", selection: $editorState.draft.pageCommand) {
                Text("Choose a command").tag(nil as PageCommand?)
                ForEach(PageCommand.allCases) { command in
                    Text(command.rawValue).tag(Optional(command))
                }
            }
            if editorState.draft.pageCommand?.needsTarget == true {
                Picker("Destination", selection: $editorState.draft.targetPage) {
                    Text("Choose a page").tag(nil as UUID?)
                    ForEach(deck.pages.filter { $0.id != editedPage }) { page in
                        Text(page.name).tag(Optional(page.id))
                    }
                }
            }
            if editorState.draft.pageCommand == .temporary {
                Picker("Activate with", selection: Binding(
                    get: { editorState.draft.pageActivation ?? .tap },
                    set: { editorState.draft.pageActivation = $0 }
                )) {
                    ForEach(TemporaryPageActivation.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                Text("Returns after one assigned key finishes. A held or latched key must be released first.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var strokeEditor: some View {
        let shortcut = editorState.draft.kind == .shortcut
        let strokes = shortcut ? Array(editorState.draft.strokes.prefix(1)) : editorState.draft.strokes
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(recordingTitle(shortcut: shortcut, hasStrokes: !strokes.isEmpty)) {
                    if editorState.recording { stopRecording() } else { startRecording() }
                }
                if !strokes.isEmpty && !editorState.draft.togglesOnPress {
                    Toggle("Timing", isOn: $editorState.showTiming)
                        .toggleStyle(.button)
                }
            }
            if !editorState.recording {
                presetButtons(shortcut: shortcut)
            }
            if editorState.draft.supportsToggleHold && !editorState.recording {
                Toggle("Toggle Hold", isOn: Binding(
                    get: { editorState.draft.toggleHold == true },
                    set: { editorState.draft.toggleHold = $0 ? true : nil }
                ))
                if editorState.draft.togglesOnPress {
                    Text("Tap to latch or release. Hold to release when you lift your finger.")
                        .foregroundStyle(.secondary)
                    latchOverrideEditor
                } else if let modifier = editorState.draft.modifier {
                    Text("Holds \(modifier.rawValue) while you press this keypad button.")
                        .foregroundStyle(.secondary)
                }
            }
            if editorState.recording {
                Text(shortcut ? "Press a key with any modifiers." : "Press the keys in order, then click Done Recording or Save Assignment.")
                    .foregroundStyle(.secondary)
            }
            if editorState.showTiming && !editorState.draft.togglesOnPress && strokes.contains(where: {
                $0.hold != Stroke.defaultHold || $0.gap != Stroke.defaultGap
            }) {
                Button("Use Fast Timing for All") {
                    for index in editorState.draft.strokes.indices {
                        editorState.draft.strokes[index].hold = Stroke.defaultHold
                        editorState.draft.strokes[index].gap = Stroke.defaultGap
                    }
                }
            }
            ForEach(Array(strokes.enumerated()), id: \.element.id) { index, stroke in
                HStack(spacing: 9) {
                    Text(stroke.title).font(.system(.body, design: .monospaced, weight: .semibold))
                        .frame(minWidth: 54, alignment: .leading)
                    if editorState.showTiming && !editorState.draft.togglesOnPress {
                        Stepper("Hold \(stroke.hold) ms", value: $editorState.draft.strokes[index].hold, in: 10...5000, step: 10)
                            .controlSize(.small)
                        if !shortcut {
                            Stepper("Gap \(stroke.gap) ms", value: $editorState.draft.strokes[index].gap, in: 0...5000, step: 10)
                                .controlSize(.small)
                        }
                    }
                    if !shortcut {
                        Button { editorState.draft.strokes.swapAt(index, index - 1) } label: { Image(systemName: "arrow.up") }
                            .disabled(index == 0).help("Move earlier")
                    }
                    Button { editorState.draft.strokes.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .help("Remove keypress")
                }
                .font(.caption)
            }
        }
    }

    private var latchOverrideEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Overrides while held").font(.headline)
                Spacer()
                Button("Add Override") {
                    editorState.draft.latchOverrides = (editorState.draft.latchOverrides ?? []) + [LatchOverride()]
                }
            }

            ForEach(editorState.draft.latchOverrides ?? []) { rule in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker("When I press", selection: binding(for: rule, \.trigger)) {
                            Text("Choose a key").tag(nil as Int?)
                            ForEach(deck.layoutKeys.filter { $0.id != editorState.selected }) { key in
                                Text(key.label).tag(Optional(key.id))
                            }
                        }
                        Button {
                            editorState.draft.latchOverrides?.removeAll { $0.id == rule.id }
                            if editorState.draft.latchOverrides?.isEmpty == true { editorState.draft.latchOverrides = nil }
                        } label: { Image(systemName: "minus.circle") }
                            .accessibilityLabel("Remove Override")
                    }

                    Toggle("Release this latch", isOn: binding(for: rule, \.releaseLatch))
                    HStack {
                        Text("Then")
                        Picker("Then", selection: binding(for: rule, \.result)) {
                            ForEach(LatchOverrideResult.allCases) { result in
                                Text(result.rawValue).tag(result)
                            }
                        }
                        .labelsHidden()
                    }
                    if rule.result != .suppress {
                        HStack {
                            Text("Delay")
                            TextField("Delay in milliseconds",
                                      value: binding(for: rule, \.delayMilliseconds),
                                      format: .number.grouping(.never))
                                .frame(width: 88)
                            Text("ms").foregroundStyle(.secondary)
                        }
                    }
                    if rule.result == .runAnother {
                        Picker("Action from", selection: binding(for: rule, \.replacement)) {
                            Text("Choose a key").tag(nil as Int?)
                            ForEach(deck.layoutKeys) { key in
                                Text(key.label).tag(Optional(key.id))
                            }
                        }
                    }
                }
                .padding(10)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.top, 5)
    }

    private func binding<Value>(for rule: LatchOverride, _ field: WritableKeyPath<LatchOverride, Value>) -> Binding<Value> {
        Binding(
            get: { editorState.draft.latchOverrides?.first { $0.id == rule.id }?[keyPath: field] ?? rule[keyPath: field] },
            set: { value in
                guard let index = editorState.draft.latchOverrides?.firstIndex(where: { $0.id == rule.id }) else { return }
                editorState.draft.latchOverrides?[index][keyPath: field] = value
            }
        )
    }

    private func presetButtons(shortcut: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if shortcut {
                HStack(spacing: 6) {
                    ForEach(DeckModifier.allCases, id: \.self) { modifier in
                        Button(modifier.rawValue) {
                            editorState.draft.modifier = modifier
                            editorState.draft.strokes = []
                        }
                        .tint(editorState.draft.modifier == modifier ? .teal : nil)
                    }
                }
            }
            HStack(spacing: 6) {
                ForEach(ShortcutPreset.editing.prefix(3)) { preset in
                    Button(preset.title) { insertPreset(preset, shortcut: shortcut) }
                }
                let playPause = ShortcutPreset.media[0]
                Button(playPause.title) { insertPreset(playPause, shortcut: shortcut) }
                Menu("More") {
                    ForEach(ShortcutPreset.editing.dropFirst(3)) { preset in
                        Button(preset.title) { insertPreset(preset, shortcut: shortcut) }
                    }
                    Divider()
                    ForEach(ShortcutPreset.media.dropFirst()) { preset in
                        Button(preset.title) { insertPreset(preset, shortcut: shortcut) }
                    }
                }
                .fixedSize()
            }
        }
        .controlSize(.small)
    }

    private func insertPreset(_ preset: ShortcutPreset, shortcut: Bool) {
        var stroke = preset.stroke
        stroke.id = UUID()
        editorState.draft.modifier = nil
        if shortcut {
            editorState.draft.strokes = [stroke]
        } else {
            editorState.draft.strokes.append(stroke)
        }
    }

    private func recordingTitle(shortcut: Bool, hasStrokes: Bool) -> String {
        if shortcut { return editorState.recording ? "Cancel Recording" : "Record Shortcut" }
        if editorState.recording { return "Done Recording" }
        return hasStrokes ? "Record More Keys" : "Record Sequence"
    }

    private func select(_ key: Int, page: UUID? = nil) {
        stopRecording()
        editorState.pendingKey = nil
        editorState.pendingPage = nil
        editorState.pageID = page ?? editedPage
        editorState.selected = key
        editorState.draft = deck.assignment(for: key, on: editedPage) ?? Assignment()
        editorState.dirty = false
    }

    private func save() {
        stopRecording()
        var assignment = editorState.draft
        if assignment.kind == .shortcut { assignment.strokes = Array(assignment.strokes.prefix(1)) }
        if !assignment.supportsToggleHold { assignment.toggleHold = nil }
        deck.save(assignment, for: editorState.selected, on: editedPage)
        editorState.draft = assignment
        editorState.dirty = false
    }

    private func startRecording() {
        editorState.recording = true
        editorState.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.isARepeat { return nil }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let names: [UInt16: String] = [36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc", 76: "Enter",
                                           115: "Home", 116: "Page Up", 117: "Forward Delete", 119: "End",
                                           121: "Page Down", 123: "←", 124: "→", 125: "↓", 126: "↑"]
            let function = event.charactersIgnoringModifiers?.unicodeScalars.first?.value
            let functionName = function.flatMap { (0xF704...0xF726).contains($0) ? "F\($0 - 0xF703)" : nil }
            let name = names[event.keyCode] ?? functionName ?? event.charactersIgnoringModifiers?.uppercased() ?? "Key \(event.keyCode)"
            let stroke = Stroke(code: event.keyCode, name: name, flags: UInt64(flags.rawValue))
            switch editorState.draft.kind {
            case .shortcut:
                editorState.draft.modifier = nil
                editorState.draft.strokes = [stroke]
                stopRecording()
            case .sequence:
                editorState.draft.strokes.append(stroke)
            default:
                stopRecording()
                return event
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = editorState.monitor { NSEvent.removeMonitor(monitor) }
        editorState.monitor = nil
        editorState.recording = false
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            editorState.draft.bookmark = try url.bookmarkData()
            editorState.draft.appName = FileManager.default.displayName(atPath: url.path)
        } catch {
            deck.feedback = error.localizedDescription
        }
    }
}

extension Assignment: Equatable {}
extension Stroke: Equatable {}

if CommandLine.arguments.count == 3,
   CommandLine.arguments[1] == "--restore-on-exit",
   let data = Data(base64Encoded: CommandLine.arguments[2]),
   let mapping = try? JSONDecoder().decode(DeviceMapping.self, from: data) {
    _ = FileHandle.standardInput.readDataToEndOfFile()
    try? restoreMapping(mapping)
} else {
    MainActor.assumeIsolated {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let deck = Deck()
        application.delegate = deck
        withExtendedLifetime(deck) { application.run() }
    }
}
