import Cocoa
import Carbon
import ApplicationServices

private let hudDuration: TimeInterval = 0.7
private let maxAttempts = 6
private let retryDelay: TimeInterval = 0.09
private let doubleCommandInterval: TimeInterval = 0.6

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem?
    private var statusTitleTimer: Timer?
    private var permissionTimer: Timer?
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var hudPanel: NSPanel?
    private var hudHideWork: DispatchWorkItem?
    private var retryWork: DispatchWorkItem?
    private var attempts = 0
    private var desiredSourceID: String?
    private var isSwitching = false
    private var commandKeyDown = false
    private var commandChordUsed = false
    private var lastCommandTapTime: TimeInterval = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        hideSystemInputMenu()
        buildMenuBarItem()
        updateStatusTitle()
        observeInputSourceChanges()
        requestAccessibilityAndInstallTap()
        startPermissionPollingIfNeeded()
    }

    /// Hides the system "A" input-source indicator in the menu bar, since the
    /// current language is already shown as FA/EN by this app's status item.
    private func hideSystemInputMenu() {
        let domain = "com.apple.TextInputMenu" as CFString
        let current = CFPreferencesCopyAppValue("visible" as CFString, domain) as? Bool
        if current == false { return }
        CFPreferencesSetAppValue("visible" as CFString, kCFBooleanFalse, domain)
        CFPreferencesAppSynchronize(domain)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = ["TextInputMenuAgent"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
    }

    private func observeInputSourceChanges() {
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateStatusTitle()
        }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateStatusTitle()
        }
        RunLoop.main.add(timer, forMode: .common)
        statusTitleTimer = timer
    }

    private func updateStatusTitle() {
        let code = currentLanguageCode()
        guard let button = statusItem?.button, button.title != code else { return }
        button.title = code
    }

    private func currentLanguageCode() -> String {
        guard let unmanaged = TISCopyCurrentKeyboardInputSource() else { return "--" }
        let source = unmanaged.takeRetainedValue()
        guard let languages = property(source, kTISPropertyInputSourceLanguages) as? [String] else { return "--" }
        if languages.contains("fa") { return "FA" }
        if languages.contains("en") { return "EN" }
        if let first = languages.first { return String(first.prefix(2)).uppercased() }
        return "--"
    }

    private func startPermissionPollingIfNeeded() {
        guard eventTap == nil, permissionTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshPermissionState()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    private func refreshPermissionState() {
        guard eventTap == nil else {
            permissionTimer?.invalidate()
            permissionTimer = nil
            return
        }
        if AXIsProcessTrusted() {
            installEventTap()
            if eventTap != nil {
                permissionTimer?.invalidate()
                permissionTimer = nil
                updateStatusMenu(active: true)
            }
        }
    }

    private func updateStatusMenu(active: Bool) {
        statusMenuItem?.title = active ? "KeySwitch فعال است" : "در انتظار دسترسی دسترس‌پذیری…"
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let source = tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    private func buildMenuBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.font = .systemFont(ofSize: 13, weight: .semibold)
            button.title = currentLanguageCode()
            button.toolTip = "KeySwitch — Persian / English"
        }
        let menu = NSMenu()
        let status = NSMenuItem(title: "KeySwitch فعال است", action: nil, keyEquivalent: "")
        status.isEnabled = false
        statusMenuItem = status
        menu.addItem(status)
        menu.addItem(NSMenuItem.separator())
        let accessItem = NSMenuItem(title: "درخواست دسترسی و فعال‌سازی میانبر", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        accessItem.target = self
        menu.addItem(accessItem)
        let quitItem = NSMenuItem(title: "خروج از KeySwitch", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.menu = menu
    }

    private func requestAccessibilityAndInstallTap() {
        if AXIsProcessTrusted() {
            installEventTap()
            updateStatusMenu(active: eventTap != nil)
            return
        }
        updateStatusMenu(active: false)
        // Ask macOS to add the app to the Accessibility list and show its prompt.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        // If macOS does not show its own prompt (e.g. after a previous denial),
        // show our own instructions instead of silently waiting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.eventTap == nil, !AXIsProcessTrusted() else { return }
            if !self.isSystemPermissionPromptVisible() {
                self.presentPermissionAlert()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.eventTap == nil, AXIsProcessTrusted() {
                self.installEventTap()
                if self.eventTap != nil {
                    self.permissionTimer?.invalidate()
                    self.permissionTimer = nil
                    self.updateStatusMenu(active: true)
                }
            }
            if self.eventTap != nil {
                self.showCurrentLanguageHUD()
            } else if !self.isSystemPermissionPromptVisible() {
                self.presentPermissionAlert()
            }
        }
        return false
    }

    private func hudTitle(for code: String) -> String {
        switch code {
        case "FA": return "فارسی"
        case "EN": return "English"
        default: return code
        }
    }

    private func isSystemPermissionPromptVisible() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { info in
            let owner = (info[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            return layer > 0 && (owner.contains("universalaccessauthwarn") || owner.contains("universalauth"))
        }
    }

    private var isPresentingPermissionAlert = false

    private func presentPermissionAlert() {
        guard !isPresentingPermissionAlert else { return }
        isPresentingPermissionAlert = true
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "دسترسی دسترس‌پذیری برای KeySwitch فعال نیست"
        alert.informativeText = "برای کار کردن میانبر ⌘Space، KeySwitch باید در تنظیمات ← حریم خصوصی و امنیت ← دسترس‌پذیری روشن باشد.\n\nپس از روشن کردن، نیازی به اجرای دوباره برنامه نیست و میانبر خودکار فعال می‌شود."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "باز کردن تنظیمات")
        alert.addButton(withTitle: "بعداً")
        let response = alert.runModal()
        isPresentingPermissionAlert = false
        if response == .alertFirstButtonReturn {
            openAccessibilitySettings()
        }
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        startPermissionPollingIfNeeded()
        refreshPermissionState()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func showCurrentLanguageHUD() {
        let code = currentLanguageCode()
        updateStatusTitle()
        showHUD(hudTitle(for: code), code: code)
    }

    private func isCommandKey(_ keyCode: Int64) -> Bool {
        keyCode == 54 || keyCode == 55 // right / left Command
    }

    private func handleModifierChange(flags: CGEventFlags) {
        let isDown = flags.contains(.maskCommand)
        if isDown && !commandKeyDown {
            commandKeyDown = true
            commandChordUsed = flags.contains(.maskShift)
                || flags.contains(.maskControl)
                || flags.contains(.maskAlternate)
        } else if !isDown && commandKeyDown {
            commandKeyDown = false
            let cleanTap = !commandChordUsed
            commandChordUsed = false
            if cleanTap { registerCommandTap() }
        } else if commandKeyDown {
            // Another modifier changed while Command is held (e.g. Cmd+Shift).
            commandChordUsed = true
        }
    }

    private func noteKeyDown(keyCode: Int64) {
        if isCommandKey(keyCode) { return }
        if commandKeyDown { commandChordUsed = true }
        lastCommandTapTime = 0
    }

    private func registerCommandTap() {
        let now = ProcessInfo.processInfo.systemUptime
        if lastCommandTapTime > 0, now - lastCommandTapTime <= doubleCommandInterval {
            lastCommandTapTime = 0
            showCurrentLanguageHUD()
        } else {
            lastCommandTapTime = now
        }
    }

    private func resetCommandTapState() {
        commandKeyDown = false
        commandChordUsed = false
        lastCommandTapTime = 0
    }

    private func installEventTap() {
        guard eventTap == nil else { return }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { proxy, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let app = Unmanaged<AppDelegate>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                app.resetCommandTapState()
                if let tap = app.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            if type == .flagsChanged {
                app.handleModifierChange(flags: flags)
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown {
                app.noteKeyDown(keyCode: keyCode)
                let commandOnly = flags.contains(.maskCommand)
                    && !flags.contains(.maskControl)
                    && !flags.contains(.maskAlternate)
                    && !flags.contains(.maskShift)
                if keyCode == 49 && commandOnly {
                    DispatchQueue.main.async { app.toggleLanguage() }
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func toggleLanguage() {
        guard !isSwitching else { return }
        guard let current = currentSourceInfo() else {
            showHUD("زبان نامشخص", code: "?")
            return
        }
        let target: InputSourceInfo
        if current.language == "fa" {
            guard let english = findSource(language: "en") else {
                showHUD("English پیدا نشد", code: "EN")
                return
            }
            target = english
        } else {
            guard let persian = findSource(language: "fa") else {
                showHUD("فارسی پیدا نشد", code: "FA")
                return
            }
            target = persian
        }
        isSwitching = true
        desiredSourceID = target.id
        attempts = 0
        showHUD(target.language == "fa" ? "فارسی" : "English", code: target.language == "fa" ? "FA" : "EN")
        attemptSelection()
    }

    private func attemptSelection() {
        guard let desiredSourceID else { finishSwitch(success: false); return }
        attempts += 1
        if let current = currentSourceInfo(), current.id == desiredSourceID {
            finishSwitch(success: true)
            return
        }
        if let source = source(withID: desiredSourceID) {
            _ = TISSelectInputSource(source)
        }
        retryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isSwitching else { return }
            if let current = self.currentSourceInfo(), current.id == desiredSourceID {
                self.finishSwitch(success: true)
            } else if self.attempts < maxAttempts {
                self.attemptSelection()
            } else {
                self.finishSwitch(success: false)
            }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
    }

    private func finishSwitch(success: Bool) {
        retryWork?.cancel()
        isSwitching = false
        desiredSourceID = nil
        updateStatusTitle()
        if !success {
            showHUD("تغییر زبان انجام نشد", code: "!")
        }
    }

    private struct InputSourceInfo {
        let id: String
        let language: String
    }

    private func currentSourceInfo() -> InputSourceInfo? {
        guard let unmanaged = TISCopyCurrentKeyboardInputSource() else { return nil }
        let source = unmanaged.takeRetainedValue()
        guard let id = property(source, kTISPropertyInputSourceID) as? String,
              let languages = property(source, kTISPropertyInputSourceLanguages) as? [String],
              let language = languages.first(where: { $0 == "fa" || $0 == "en" }) else { return nil }
        return InputSourceInfo(id: id, language: language)
    }

    private func findSource(language: String) -> InputSourceInfo? {
        guard let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else { return nil }
        let candidates: [InputSourceInfo] = list.compactMap { source in
            guard let id = property(source, kTISPropertyInputSourceID) as? String,
                  let languages = property(source, kTISPropertyInputSourceLanguages) as? [String],
                  languages.contains(language),
                  (property(source, kTISPropertyInputSourceIsSelectCapable) as? NSNumber)?.boolValue == true else { return nil }
            return InputSourceInfo(id: id, language: language)
        }
        if language == "en", let us = candidates.first(where: { $0.id == "com.apple.keylayout.US" }) { return us }
        return candidates.first
    }

    private func source(withID id: String) -> TISInputSource? {
        guard let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else { return nil }
        return list.first { (property($0, kTISPropertyInputSourceID) as? String) == id }
    }

    private func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
        guard let value = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(value).takeUnretainedValue()
    }

    private func showHUD(_ title: String, code: String) {
        let panel: NSPanel
        if let existing = hudPanel {
            panel = existing
        } else {
            let width: CGFloat = 360
            let height: CGFloat = 168
            let cornerRadius: CGFloat = 28
            panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            let container = panel.contentView!
            let background = NSVisualEffectView(frame: container.bounds)
            background.autoresizingMask = [.width, .height]
            background.material = .underWindowBackground
            background.appearance = NSAppearance(named: .darkAqua)
            background.blendingMode = .behindWindow
            background.state = .active
            background.alphaValue = 0.72
            background.wantsLayer = true
            background.layer?.cornerRadius = cornerRadius
            background.layer?.masksToBounds = true
            container.addSubview(background)
            let tint = NSView(frame: container.bounds)
            tint.autoresizingMask = [.width, .height]
            tint.wantsLayer = true
            tint.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.05).cgColor
            tint.layer?.cornerRadius = cornerRadius
            tint.layer?.masksToBounds = true
            tint.layer?.borderWidth = 1
            tint.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
            container.addSubview(tint)
            let codeLabel = NSTextField(labelWithString: "")
            codeLabel.tag = 11
            codeLabel.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
            codeLabel.textColor = NSColor.white.withAlphaComponent(0.60)
            codeLabel.alignment = .center
            codeLabel.frame = NSRect(x: 20, y: 128, width: width - 40, height: 18)
            let titleLabel = NSTextField(labelWithString: "")
            titleLabel.tag = 12
            titleLabel.font = .systemFont(ofSize: 40, weight: .semibold)
            titleLabel.textColor = NSColor.white.withAlphaComponent(0.95)
            titleLabel.alignment = .center
            titleLabel.frame = NSRect(x: 20, y: 42, width: width - 40, height: 62)
            container.addSubview(codeLabel)
            container.addSubview(titleLabel)
            hudPanel = panel
        }
        (panel.contentView?.viewWithTag(11) as? NSTextField)?.stringValue = "KEYSWITCH  ·  \(code)"
        (panel.contentView?.viewWithTag(12) as? NSTextField)?.stringValue = title
        if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - panel.frame.width / 2,
                                         y: screen.visibleFrame.midY - panel.frame.height / 2))
        }
        panel.orderFrontRegardless()
        hudHideWork?.cancel()
        let work = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
        hudHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hudDuration, execute: work)
    }
}

// `@main` on an NSApplicationDelegate only calls NSApplicationMain, which expects a
// nib/storyboard to instantiate the delegate. Since this app has no nib, set it up manually.
let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.run()
