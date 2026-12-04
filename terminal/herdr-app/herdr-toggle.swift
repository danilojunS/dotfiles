// Ctrl+Tab shows or hides the Herdr app from anywhere, as Ghostty's
// `global:ctrl+tab=toggle_visibility` did. Herdr has no global key of its own:
// keys.json only acts while it is in front. A Carbon hot key needs no
// Accessibility permission. Built and started at login by install.sh.

import Cocoa
import Carbon.HIToolbox

let bundleID = "dev.herdr.app"

func toggle() {
    let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    if let app, app.isActive {
        app.hide()
        return
    }
    // Opening it again activates it from the background too, and launches it
    // when it isn't running; activate() from a background app can be refused.
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    NSWorkspace.shared.openApplication(at: url, configuration: config)
}

var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
    toggle()
    return noErr
}, 1, &pressed, nil, nil)

var ref: EventHotKeyRef?
let status = RegisterEventHotKey(UInt32(kVK_Tab), UInt32(controlKey),
                                 EventHotKeyID(signature: OSType(0x4844_5447), id: 1), // "HDTG"
                                 GetApplicationEventTarget(), 0, &ref)
if status != noErr {
    FileHandle.standardError.write("herdr-toggle: ctrl+tab is taken (\(status))\n".data(using: .utf8)!)
    exit(1)
}

NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
