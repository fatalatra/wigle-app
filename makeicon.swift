import Cocoa
let S = CGFloat(Int(CommandLine.arguments[1])!)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!; NSGraphicsContext.current = ctx
let k = S / 1024
let r = NSRect(x: 100*k, y: 100*k, width: 824*k, height: 824*k)
let path = NSBezierPath(roundedRect: r, xRadius: 185*k, yRadius: 185*k)
let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.3); sh.shadowBlurRadius = 20*k; sh.shadowOffset = NSSize(width: 0, height: -8*k)
NSGraphicsContext.saveGraphicsState(); sh.set(); NSColor.black.setFill(); path.fill(); NSGraphicsContext.restoreGraphicsState()
NSGradient(colors: [NSColor(srgbRed: 0.00, green: 0.78, blue: 0.75, alpha: 1),
                    NSColor(srgbRed: 0.04, green: 0.42, blue: 0.98, alpha: 1),
                    NSColor(srgbRed: 0.33, green: 0.20, blue: 0.86, alpha: 1)])!.draw(in: path, angle: -70)
// subtle top gloss
NSGraphicsContext.saveGraphicsState(); path.addClip()
NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: r.minX, y: r.midY, width: r.width, height: r.height/2), angle: -90)
// map grid lines
NSColor.white.withAlphaComponent(0.08).setStroke()
for i in 1..<6 { let p = NSBezierPath(); p.lineWidth = 6*k
  let x = r.minX + r.width*CGFloat(i)/6; p.move(to: NSPoint(x: x, y: r.minY)); p.line(to: NSPoint(x: x, y: r.maxY)); p.stroke()
  let q = NSBezierPath(); q.lineWidth = 6*k; let y = r.minY + r.height*CGFloat(i)/6; q.move(to: NSPoint(x: r.minX, y: y)); q.line(to: NSPoint(x: r.maxX, y: y)); q.stroke() }
NSGraphicsContext.restoreGraphicsState()
let cfg = NSImage.SymbolConfiguration(pointSize: 430*k, weight: .semibold)
    .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
if let sym = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    let sz = sym.size
    let dst = NSRect(x: (S - sz.width)/2, y: (S - sz.height)/2 + 20*k, width: sz.width, height: sz.height)
    let s2 = NSShadow(); s2.shadowColor = NSColor.black.withAlphaComponent(0.25); s2.shadowBlurRadius = 14*k; s2.shadowOffset = NSSize(width: 0, height: -6*k)
    NSGraphicsContext.saveGraphicsState(); s2.set(); sym.draw(in: dst); NSGraphicsContext.restoreGraphicsState()
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
