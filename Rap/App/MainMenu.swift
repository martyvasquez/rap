import AppKit

enum MainMenu {
    /// Check for Updates… (only where Rap updates itself, not Rap Debug; see
    /// Updater) and Check Agent Setup… (Settings ▸ Agents: every agent's
    /// state, with its fix).
    private static func updateItems() -> [NSMenuItem] {
        let setup = NSMenuItem(title: "Check Agent Setup…", action: #selector(SettingsWindow.showAgents(_:)), keyEquivalent: "")
        setup.target = SettingsWindow.shared
        guard Updater.isAvailable else { return [setup] }
        let update = NSMenuItem(title: "Check for Updates…", action: #selector(Updater.checkForUpdates(_:)), keyEquivalent: "")
        update.target = Updater.shared
        return [update, setup]
    }

    private static func settingsItem() -> NSMenuItem {
        let i = NSMenuItem(title: "Settings…", action: #selector(SettingsWindow.show(_:)), keyEquivalent: ",")
        i.target = SettingsWindow.shared
        return i
    }

    static func make() -> NSMenu {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Rap"
        let main = NSMenu()

        let appItems: [NSMenuItem] = [
            item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
        ] + updateItems() + [
            .separator(),
            settingsItem(),
            .separator(),
            item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
        ]
        main.addItem(submenu: NSMenu(title: name, items: appItems))

        main.addItem(submenu: NSMenu(title: "File", items: [
            item("New Tab", #selector(AppDelegate.newTab(_:)), "t"),
            item("New Terminal Tab", #selector(AppDelegate.newTerminalTab(_:)), "t", [.command, .option]),
            item("New Window", #selector(AppDelegate.newWindow(_:)), "n"),
            item("New Project…", #selector(AppDelegate.newProject(_:)), "N"),
            .separator(),
            item("Close Tab", #selector(AppDelegate.closeTab(_:)), "w"),
            item("Close Window", #selector(AppDelegate.closeWindow(_:)), "W"),
        ]))

        main.addItem(submenu: NSMenu(title: "Edit", items: [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "Z"),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            NSMenuItem(submenu: NSMenu(title: "Spelling and Grammar", items: [
                item("Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:)), ":"),
                item("Check Document Now", #selector(NSText.checkSpelling(_:)), ";"),
                .separator(),
                item("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:))),
                item("Correct Spelling Automatically", #selector(NSTextView.toggleAutomaticSpellingCorrection(_:))),
            ])),
        ]))

        main.addItem(submenu: NSMenu(title: "View", items: [
            item("Switch Project…", #selector(AppDelegate.showSwitcher(_:)), "p"),
            item("Git…", #selector(AppDelegate.showGit(_:)), "g"),
            item("Notifications…", #selector(AppDelegate.showActivity(_:)), "j"),
            .separator(),
            item("Full-Width Conversations", #selector(AppDelegate.toggleFullWidthConversations(_:))),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))

        main.addItem(submenu: NSMenu(title: "Pane", items: [
            item("Split Right", #selector(AppDelegate.splitRight(_:)), "d"),
            item("Split Down", #selector(AppDelegate.splitDown(_:)), "D"),
            item("Maximize Pane", #selector(AppDelegate.toggleZoomPane(_:)), "\r", [.command, .shift]),
            item("Float Pane", #selector(AppDelegate.toggleFloatPane(_:)), "f", [.command, .option]),
            .separator(),
            item("Select Pane Left", #selector(AppDelegate.focusPaneLeft(_:)), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option]),
            item("Select Pane Right", #selector(AppDelegate.focusPaneRight(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .option]),
            item("Select Pane Above", #selector(AppDelegate.focusPaneUp(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option]),
            item("Select Pane Below", #selector(AppDelegate.focusPaneDown(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option]),
        ]))

        let window = NSMenu(title: "Window", items: [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Show Next Tab", #selector(AppDelegate.nextTab(_:)), "]", [.command, .shift]),
            item("Show Previous Tab", #selector(AppDelegate.previousTab(_:)), "[", [.command, .shift]),
            item("Show Next Tab", #selector(AppDelegate.nextTab(_:)), "\t", [.control], alternate: false),
            item("Show Previous Tab", #selector(AppDelegate.previousTab(_:)), "\t", [.control, .shift], alternate: false),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        // The ⌃Tab pair works without cluttering the menu.
        for i in window.items where i.keyEquivalent == "\t" { i.isHidden = true; i.allowsKeyEquivalentWhenHidden = true }
        main.addItem(submenu: window)
        NSApp.windowsMenu = window
        return main
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command, alternate: Bool = false) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { i.keyEquivalentModifierMask = modifiers }
        return i
    }
}

private extension NSMenuItem {
    /// An item that opens a submenu, titled as it is.
    convenience init(submenu: NSMenu) {
        self.init(title: submenu.title, action: nil, keyEquivalent: "")
        self.submenu = submenu
    }
}

private extension NSMenu {
    convenience init(title: String, items: [NSMenuItem]) {
        self.init(title: title)
        for i in items { addItem(i) }
    }

    func addItem(submenu: NSMenu) {
        let i = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        i.submenu = submenu
        addItem(i)
    }
}
