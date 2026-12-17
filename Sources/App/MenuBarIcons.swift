import AppKit

/// Hand-drawn menu bar glyphs: a square memory chip and a battery that shows its fill level.
enum MenuBarIcons {
    /// Square chip with pins on all four sides and a pin-1 dot. Drawn in labelColor at draw time, so it matches light and dark menu bars.
    static let chip: NSImage = {
        let size: CGFloat = 15
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            NSColor.labelColor.set()
            let body = NSRect(x: 3, y: 3, width: 9, height: 9)
            let outline = NSBezierPath(roundedRect: body.insetBy(dx: 0.65, dy: 0.65), xRadius: 1.6, yRadius: 1.6)
            outline.lineWidth = 1.3
            outline.stroke()
            // pin-1 marker
            NSBezierPath(ovalIn: NSRect(x: 5.1, y: 7.9, width: 2, height: 2)).fill()
            // three pins per side
            for p in [4.6, 7.0, 9.4] as [CGFloat] {
                NSRect(x: p, y: 0.4, width: 1.1, height: 2.3).fill()        // bottom
                NSRect(x: p, y: 12.3, width: 1.1, height: 2.3).fill()       // top
                NSRect(x: 0.4, y: p, width: 2.3, height: 1.1).fill()        // left
                NSRect(x: 12.3, y: p, width: 2.3, height: 1.1).fill()       // right
            }
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = "Memory"
        return img
    }()

    /// Battery outline with a fill bar sized to `percent`. Shows a bolt while charging and a plug when on power but not charging.
    /// Low (≤ 20 %, on battery) draws a red fill. Drawn in labelColor at draw time.
    static func battery(percent: Double, charging: Bool, onAC: Bool) -> NSImage {
        let low = percent <= 20 && !onAC
        let w: CGFloat = 25, h: CGFloat = 12
        let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
            let ink = NSColor.labelColor
            let body = NSRect(x: 0.5, y: 0.5, width: 21.5, height: 11)
            let outline = NSBezierPath(roundedRect: body, xRadius: 3.2, yRadius: 3.2)
            outline.lineWidth = 1
            ink.withAlphaComponent(low ? 0.55 : 0.45).setStroke()
            outline.stroke()
            // terminal nub
            ink.withAlphaComponent(low ? 0.55 : 0.45).setFill()
            NSBezierPath(roundedRect: NSRect(x: 23, y: 4, width: 1.6, height: 4), xRadius: 0.8, yRadius: 0.8).fill()

            // fill level
            let inner = body.insetBy(dx: 2, dy: 2)
            let frac = CGFloat(max(0, min(100, percent)) / 100)
            if frac > 0 {
                let fillW = max(2.5, inner.width * frac)
                (low ? NSColor.systemRed : ink).setFill()
                NSBezierPath(roundedRect: NSRect(x: inner.minX, y: inner.minY, width: fillW, height: inner.height),
                             xRadius: 1.6, yRadius: 1.6).fill()
            }

            // status glyph in the middle, cut out of the fill so it reads on any level
            let glyph: NSBezierPath? = charging ? bolt(center: NSPoint(x: body.midX, y: body.midY))
                : (onAC ? plug(center: NSPoint(x: body.midX, y: body.midY)) : nil)
            if let g = glyph, let ctx = NSGraphicsContext.current {
                ctx.saveGraphicsState()
                ctx.compositingOperation = .clear
                g.lineWidth = 2.6
                g.lineJoinStyle = .round
                g.stroke()
                g.fill()
                ctx.restoreGraphicsState()
                ink.setFill()
                g.fill()
            }
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = String(format: "Battery %.0f%%", percent)
        return img
    }

    private static func bolt(center c: NSPoint) -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: c.x + 1.2, y: c.y + 5.2))
        p.line(to: NSPoint(x: c.x - 3.0, y: c.y - 0.4))
        p.line(to: NSPoint(x: c.x - 0.2, y: c.y - 0.4))
        p.line(to: NSPoint(x: c.x - 1.2, y: c.y - 5.2))
        p.line(to: NSPoint(x: c.x + 3.0, y: c.y + 0.4))
        p.line(to: NSPoint(x: c.x + 0.2, y: c.y + 0.4))
        p.close()
        return p
    }

    private static func plug(center c: NSPoint) -> NSBezierPath {
        let p = NSBezierPath()
        p.appendRect(NSRect(x: c.x - 2.6, y: c.y - 0.6, width: 5.2, height: 3.2))       // head
        p.appendRect(NSRect(x: c.x - 1.8, y: c.y + 2.6, width: 1.0, height: 2.0))       // prongs
        p.appendRect(NSRect(x: c.x + 0.8, y: c.y + 2.6, width: 1.0, height: 2.0))
        p.appendRect(NSRect(x: c.x - 0.6, y: c.y - 4.2, width: 1.2, height: 3.6))       // cord
        return p
    }

    /// Small lightning bolt that stands for the battery. Red when low (≤ 20 %) on battery power.
    static func smallBolt(low: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 9, height: 11), flipped: false) { _ in   // 2 pt gap after the bolt
            (low ? NSColor.systemRed : NSColor.labelColor).setFill()
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 4.6, y: 11))
            p.line(to: NSPoint(x: 0.2, y: 4.6))
            p.line(to: NSPoint(x: 3.1, y: 4.6))
            p.line(to: NSPoint(x: 2.3, y: 0))
            p.line(to: NSPoint(x: 6.8, y: 6.4))
            p.line(to: NSPoint(x: 3.9, y: 6.4))
            p.close()
            p.fill()
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = "Battery"
        return img
    }

    /// "[chip] 33%  41°  ⚡100%" for the status item (memory load, chip temperature, battery).
    static func statusTitle(_ s: Snapshot) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let out = NSMutableAttributedString()

        func icon(_ img: NSImage) -> NSAttributedString {
            let a = NSTextAttachment()
            a.image = img
            a.bounds = NSRect(x: 0, y: (font.capHeight - img.size.height) / 2,
                              width: img.size.width, height: img.size.height)
            return NSAttributedString(attachment: a)
        }

        out.append(icon(chip))
        let temp = s.temps?.chipMax.map { String(format: "%.0f°", $0) } ?? "—"
        out.append(NSAttributedString(string: String(format: " %.0f%%  %@", s.memory.load * 100, temp), attributes: attrs))
        if let b = s.battery {
            out.append(NSAttributedString(string: "  ", attributes: attrs))
            out.append(icon(smallBolt(low: b.percent <= 20 && !b.onAC)))
            out.append(NSAttributedString(string: String(format: "%.0f%%", b.percent), attributes: attrs.merging([.kern: 0.0]) { $1 }))
        }
        return out
    }
}
