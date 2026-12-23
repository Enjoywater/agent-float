import AppKit

// With a mouse attached macOS keeps scroll bars visible and lets them take width from the content. Text then wraps
// differently from the measured layout and the last lines are cut off, so use the floating kind in this app only.
UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")

let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
// Mirror LSUIElement in code so swift run without Info.plist also avoids a Dock icon.
app.setActivationPolicy(.accessory)
app.run()
