import AppKit
import CoreGraphics
import Foundation

// usage: geometry display | anchor <right> <top> | windows <pid>   (global coordinates, origin at the top left)

// A locked display renders none of the captured windows.
let session = CGSessionCopyCurrentDictionary() as? [String: Any]
if session?["CGSSessionScreenIsLocked"] as? Bool == true {
    FileHandle.standardError.write(Data("Screen is locked; media capture is paused.\n".utf8))
    exit(2)
}

func printJSON(_ value: Any) throws {
    print(String(data: try JSONSerialization.data(withJSONObject: value), encoding: .utf8)!)
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "display":
    let screen = NSScreen.screens.first { screen in
        CGDisplayIsBuiltin(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID) != 0
    }
    guard let screen else { fatalError("Built-in display not found") }
    let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID
    let bounds = CGDisplayBounds(id)
    try printJSON(["id": Int(id), "x": bounds.minX, "y": bounds.minY, "width": bounds.width, "height": bounds.height])
case "anchor":
    guard arguments.count == 3, let right = Double(arguments[1]), let top = Double(arguments[2]) else { fatalError("anchor <right> <top>") }
    // Configure only the isolated media bundle, never the installed app's preferences.
    let defaults = UserDefaults(suiteName: "dev.enjoywater.agent-float.media")!
    let primaryHeight = NSScreen.screens[0].frame.height
    defaults.set(["x": right, "y": primaryHeight - top, "trailing": true], forKey: "panelAnchor")
    defaults.synchronize()
case "windows":
    guard arguments.count == 2, let pid = Int32(arguments[1]) else { fatalError("windows <pid>") }
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    try printJSON(windows.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }.map { $0[kCGWindowBounds as String]! })
default:
    fatalError("display | anchor | windows")
}
