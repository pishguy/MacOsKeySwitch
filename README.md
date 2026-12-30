# KeySwitch for macOS

A small menu-bar utility that switches between Persian (`fa`) and English (`en`) keyboard input sources with **⌘ Space**, shows the active language as `FA` / `EN` in the menu bar, hides macOS's own input-source indicator, and displays a centered translucent glass HUD.

## Features

- **⌘ Space language switch** — intercepted globally with a `CGEvent` tap at the session level, so it takes precedence over Spotlight while KeySwitch is running and authorized. The event is consumed; all other events pass through untouched.
- **Two-letter menu-bar indicator** — the status item shows the current language (`FA` or `EN`) instead of an icon and stays in sync through `kTISNotifySelectedKeyboardInputSourceChanged` plus a 1-second fallback timer.
- **Double-tap ⌘ to show language** — two clean Command presses within 0.6 s (no other key or modifier in between) display the current language in the center HUD without switching it.
- **Hides the system input menu** — on launch the app sets `com.apple.TextInputMenu` → `visible = false` and restarts `TextInputMenuAgent`. The 🔤 / `A` indicator next to Wi-Fi/Control Center disappears; only KeySwitch's `FA` / `EN` remains. To restore it: **System Settings → Keyboard → Text Input → Show Input menu in menu bar**.
- **Centered HUD** — a 360×168 borderless, click-through panel with dark frosted glass, reduced background opacity (~72 %, tint 5 % white, 1 px 22 % white border) and white text, shown for 0.7 s. It is recreated once and reused.
- **Reliable switching** — English prefers `com.apple.keylayout.US` when present, otherwise the first selectable English source; Persian uses the first selectable input source advertising `fa`. Each switch is verified against the active input-source ID and retried up to 6 times with 90 ms between attempts.
- **No Dock icon** — `LSUIElement` is set in `Info.plist` and the app uses the `.accessory` activation policy.

## Project layout

```
Info.plist          App bundle metadata (bundle id: ir.keyswitch.app)
Sources/main.swift  Entire application (Cocoa + Carbon TIS + CGEvent tap)
build.sh            Compile, sign, verify, and install to /Applications
```

## Build, install, run

Requires macOS and Xcode Command Line Tools (`xcode-select --install`).

```bash
cd KeySwitch
./build.sh
open /Applications/KeySwitch.app
```

`build.sh`:

1. validates `Info.plist`, compiles `Sources/main.swift` with `swiftc -O` (Cocoa, Carbon, ApplicationServices),
2. creates a fresh `KeySwitch.app` bundle,
3. ad-hoc signs it with a **stable designated requirement** (see Problem 3 below),
4. verifies the signature, kills any running KeySwitch instance, and installs the bundle with `ditto` to `/Applications/KeySwitch.app`.

## First launch & Accessibility permission

1. Launch `/Applications/KeySwitch.app`.
2. macOS asks for **Accessibility** permission. Enable KeySwitch in **System Settings → Privacy & Security → Accessibility**.
3. The menu item shows `در انتظار دسترسی دسترس‌پذیری…` until permission is granted, then changes to `KeySwitch فعال است` and the event tap is installed automatically — **no relaunch is needed** (the app polls every second).
4. Make sure both a Persian and an English keyboard layout exist in **System Settings → Keyboard → Text Input**.
5. Use the menu-bar item (`FA` / `EN`) to open settings or quit KeySwitch.

## Problems found while building and running (exact causes and fixes)

These are the concrete issues that made earlier builds appear to "build fine but do nothing", and how they were fixed.

### Problem 1 — The app compiled and launched, but nothing existed: no menu-bar icon, no shortcut

**Symptom:** `./build.sh` succeeded and the process stayed alive, but there was no status item and the ⌘ Space event tap was never installed.

**Cause:** `AppDelegate` was marked with `@main` and compiled with `swiftc -parse-as-library`, with no nib/storyboard in the bundle. AppKit's `NSApplicationDelegate.main()` only calls `NSApplicationMain(...)`, which expects a main nib/storyboard to instantiate the application delegate. With no nib, **the `AppDelegate` instance was never created**, so `applicationDidFinishLaunching` never ran; the process was just an empty `NSApplication` run loop.

**Fix:** Removed `@main` and the `-parse-as-library` flag, and bootstrapped the app explicitly at top level in `Sources/main.swift`:

```swift
let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.run()
```

### Problem 2 — Running/opening the app again appeared to do nothing

**Symptom:** Double-clicking `KeySwitch.app` (or `open KeySwitch.app`) while it was already running produced no visible reaction.

**Cause:** The first instance was still running. Because KeySwitch is an `LSUIElement` menu-bar app with no Dock icon, LaunchServices only sent a *reopen* event to the existing process instead of launching a new one. When Accessibility permission was missing, the app silently waited and gave no feedback either.

**Fix:**

- Implemented `applicationShouldHandleReopen(_:hasVisibleWindows:)`:
  - if the event tap is active → shows the HUD with the current language;
  - otherwise → shows a Persian `NSAlert` explaining that Accessibility permission is required, with a **«باز کردن تنظیمات»** button that opens the Accessibility pane directly.
- On launch, if not trusted, the app calls `AXIsProcessTrustedWithOptions(prompt: true)` so macOS registers it and shows the system prompt. If macOS does not show its prompt (for example after a previous denial), the app waits 1.2 s and shows its own alert instead (unless the system prompt is already visible on screen).

### Problem 3 — Accessibility was enabled, but the app still said «در انتظار دسترسی…» and ⌘ Space did not work

**Symptom:** The Accessibility switch was on (or turning it on did not help), yet the menu kept waiting and no shortcut worked.

**Cause:** Ad-hoc signing without an explicit requirement produces a designated requirement tied to the binary's **cdhash**:

```
designated => cdhash H"745f87da..."
```

Every rebuild changes the binary's cdhash, so the signature requirement changes. TCC still had the old record whose stored `csreq` was the old cdhash; `tccd` logged:

```
Failed to match existing code requirement for subject ir.keyswitch.app and service kTCCServiceAccessibility
```

Simply toggling the stale switch in System Settings once more did not fix it, because the stored requirement remained pinned to the old binary.

**Fix:**

1. Sign with a stable designated requirement pinned only to the bundle identifier:

```bash
codesign --force --deep --sign - \
  --requirements '=designated => identifier "ir.keyswitch.app"' \
  --timestamp=none "$APP"
```

2. Reset the stale TCC record once, then relaunch so the system re-registers the current app:

```bash
tccutil reset Accessibility ir.keyswitch.app
open /Applications/KeySwitch.app
```

3. Grant Accessibility again (or remove the old KeySwitch entry with `−` in **System Settings → Privacy & Security → Accessibility** and add `/Applications/KeySwitch.app` again).

After this, the TCC requirement is `identifier "ir.keyswitch.app"` and **permission survives future rebuilds**: verified by rebuilding and reinstalling while the menu immediately showed «KeySwitch فعال است» and ⌘ Space kept working.

> Because the signature is ad-hoc, this is intended for local use, not distribution. If you ever move the app or change the bundle identifier, TCC treats it as a different app and you will need to repeat the reset/grant step once.

### Problem 4 — Both the system input indicator and the app indicator were visible

**Symptom:** The default `A` / input-source icon stayed next to Wi-Fi next to KeySwitch's own indicator.

**Fix:** On launch, `hideSystemInputMenu()` writes `visible = false` to the `com.apple.TextInputMenu` preferences domain with `CFPreferencesSetAppValue`/`CFPreferencesAppSynchronize` and restarts `TextInputMenuAgent` via `killall`. The app's own status item then is the only language indicator. This is a system-wide preference; restore the system indicator from System Settings → Keyboard → Text Input if needed.

### Problem 5 — HUD appearance and size

- Original: 250×116 dark HUD.
- Enlarged to **360×168** with 28 px corner radius and 40 pt title text.
- Background opacity was lowered as requested: the `NSVisualEffectView` (`.underWindowBackground`, forced `.darkAqua`, `blendingMode = .behindWindow`) is now a sibling of the labels with `alphaValue = 0.72`, a 5 % white tint overlay and a 22 % white 1 px border. Labels are no longer subviews of the effect view, so **only the background becomes transparent while the text stays fully opaque**.
- Content examples: `فارسی` / `FA`, `English` / `EN`, `زبان نامشخص` / `?`, `تغییر زبان انجام نشد` / `!`.

### Problem 6 — Double-tap Command

- The event tap now subscribes to `.flagsChanged` as well as `.keyDown`.
- A **clean Command tap** is a Command press+release with no other modifier held and no other key pressed in between. Any ordinary key press resets the sequence; chords such as ⌘C or ⌘Space are marked as chords via `commandChordUsed` and never counted as taps.
- Two clean Command releases within `doubleCommandInterval = 0.6 s` call `showCurrentLanguageHUD()`, which reads the current source, updates the `FA`/`EN` title and shows the HUD without changing the language.
- The tap callback runs on the main run loop thread; `resetCommandTapState()` clears state if macOS disables/re-enables the tap due to timeout or user input.

## Behavior notes

- `⌘ Space` is only consumed when Command is held without Control, Option or Shift; its key-up is left to the system like before.
- The HUD is shown with the *target* language as soon as a switch starts, then error HUDs appear for missing Persian/English layouts or failed switching.
- The status item title is refreshed by a distributed notification (`kTISNotifySelectedKeyboardInputSourceChanged`) and a 1-second timer, so switching the language from the macOS input menu or another tool also updates `FA` / `EN`.
- `applicationWillTerminate` removes the run-loop source and disables the tap.
