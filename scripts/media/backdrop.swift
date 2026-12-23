import AppKit
import CoreGraphics

final class SyntheticBackdrop: NSView {
    let mode: String
    init(frame: CGRect, mode: String) { self.mode = mode; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let dark = mode == "dark" || mode == "code"
        (dark ? NSColor(srgbRed: 0.086, green: 0.086, blue: 0.09, alpha: 1) : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1)).setFill()
        bounds.fill()
        switch mode {
        case "vivid":
            // Pill clips show about 300 by 130 points near the top; fit every color into that part.
            NSGradient(colors: [.systemPink, .systemPurple, .systemBlue, .systemTeal, .systemYellow])!.draw(
                from: NSPoint(x: 250, y: bounds.height - 130), to: NSPoint(x: 575, y: bounds.height - 20), options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation]
            )
        case "sonoma":
            drawHills()
        case "doc", "doc-ko", "code":
            drawLines(dark: dark)
        default:
            break
        }
    }

    /// A drawn stand-in for a wallpaper; the person's own must never appear.
    private func drawHills() {
        NSGradient(colors: [NSColor(srgbRed: 0.42, green: 0.55, blue: 1, alpha: 1), NSColor(srgbRed: 0.72, green: 0.78, blue: 1, alpha: 1)])!.draw(in: bounds, angle: 90)
        for (index, height) in [0.98, 0.93, 0.86, 0.74, 0.55].enumerated() {
            let top = bounds.height * height, wave = 26 + CGFloat(index) * 9
            let hill = NSBezierPath()
            hill.move(to: .zero)
            hill.line(to: NSPoint(x: 0, y: top))
            hill.curve(to: NSPoint(x: bounds.width, y: top - wave * 2), controlPoint1: NSPoint(x: bounds.width * 0.35, y: top - wave * 3), controlPoint2: NSPoint(x: bounds.width * 0.62, y: top + wave))
            hill.line(to: NSPoint(x: bounds.width, y: 0))
            hill.close()
            NSColor(srgbRed: 0.40 - CGFloat(index) * 0.03, green: 0.44 - CGFloat(index) * 0.05, blue: 1, alpha: 0.55).setFill()
            hill.fill()
        }
    }

    private func drawLines(dark: Bool) {
        let lines = switch mode {
        case "code": ["struct Example {", "    let retries = 3", "    func run() async throws {", "        for attempt in 0..<retries {", "            print(\"Sample output\", attempt)", "        }", "    }", "}", ""]
        case "doc-ko": ["프로젝트 메모", "화면 확인용으로 만든 가상의 문서입니다.", "배치와 간격, 대비를 살펴봅니다.", "이 배경의 내용은 모두 지어낸 것입니다.", "실제 세션이나 문서는 나오지 않습니다."]
        default: ["Project notes", "A fictional document for visual testing.", "Review the layout, spacing, and contrast.", "All content on this background is synthetic.", "No real sessions or documents are shown."]
        }
        let font = mode == "code" ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) : NSFont.systemFont(ofSize: 14)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: dark ? NSColor.systemMint : NSColor.darkGray]
        // Code reads as code only when its indentation is visible, so start one column at the left edge of the pill clips.
        let start: CGFloat = mode == "code" ? 275 : 14, columnWidth: CGFloat = mode == "code" ? 500 : 300
        for column in 0..<Int((bounds.width - start) / columnWidth) + 1 {
            for row in 0..<Int(bounds.height / 24) {
                // Count from the top so the text reads downward.
                let origin = NSPoint(x: start + CGFloat(column) * columnWidth, y: bounds.height - CGFloat(row + 1) * 24)
                lines[(row + column * 2) % lines.count].draw(at: origin, withAttributes: attributes)
            }
        }
    }
}

// usage: background <mode> <x> <y> <width> <height>   (global coordinates, origin at the top left)
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 5, let x = Double(arguments[1]), let y = Double(arguments[2]), let width = Double(arguments[3]), let height = Double(arguments[4]) else {
    fatalError("background <mode> <x> <y> <width> <height>")
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let frame = CGRect(x: x, y: NSScreen.screens[0].frame.height - y - height, width: width, height: height)
let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = SyntheticBackdrop(frame: CGRect(origin: .zero, size: frame.size), mode: arguments[0])
// Sit directly below the media panel. Cover only the recorded area and leave focus with the person's app.
window.level = .floating
window.collectionBehavior = [.canJoinAllSpaces, .stationary]
window.orderFrontRegardless()
app.run()
