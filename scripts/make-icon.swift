// Draws Stickmate's app icon (1024×1024 PNG). Run: swift scripts/make-icon.swift Resources/AppIcon-1024.png
import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon shape: rounded square with margin.
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let path = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(path); ctx.clip()
let colors = [NSColor(red: 0.98, green: 0.36, blue: 0.20, alpha: 1).cgColor,   // SoundCloud-ish orange
              NSColor(red: 0.55, green: 0.18, blue: 0.85, alpha: 1).cgColor]   // club purple
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
ctx.restoreGState()

// USB stick body.
let white = NSColor.white
let stick = CGRect(x: 372, y: 250, width: 280, height: 420)
ctx.addPath(CGPath(roundedRect: stick, cornerWidth: 46, cornerHeight: 46, transform: nil))
ctx.setFillColor(white.withAlphaComponent(0.95).cgColor); ctx.fillPath()
// Connector.
let plug = CGRect(x: 432, y: 670, width: 160, height: 120)
ctx.addPath(CGPath(roundedRect: plug, cornerWidth: 14, cornerHeight: 14, transform: nil))
ctx.setFillColor(white.withAlphaComponent(0.75).cgColor); ctx.fillPath()
ctx.setFillColor(NSColor(red: 0.55, green: 0.18, blue: 0.85, alpha: 0.8).cgColor)
ctx.fill(CGRect(x: 467, y: 720, width: 34, height: 34)); ctx.fill(CGRect(x: 523, y: 720, width: 34, height: 34))

// Music note on the stick.
if let note = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?
    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 230, weight: .bold)) {
    let tinted = NSImage(size: note.size, flipped: false) { r in
        note.draw(in: r)
        NSColor(red: 0.85, green: 0.27, blue: 0.45, alpha: 1).set()
        r.fill(using: .sourceAtop)
        return true
    }
    let w = note.size.width, h = note.size.height
    tinted.draw(in: NSRect(x: 512 - w / 2, y: 460 - h / 2, width: w, height: h))
}
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("wrote \(CommandLine.arguments[1])")
