import AppKit

@MainActor
enum CaptureScroll {
    static var requestedText: String? { ProbeHarness.value(for: "--scroll-to") }

    private static var margin: CGFloat { ProbeHarness.points("--scroll-margin", or: 12) }

    static func reveal(_ text: String, in root: NSView) async -> Bool {
        guard let window = root.window else { return false }
        for _ in 0..<30 {
            if let screen = frame(of: text, under: root) {
                return bringToTop(window.convertFromScreen(screen), in: root)
            }
            guard let scroll = scrollViews(under: root).max(by: { overflow(of: $0) < overflow(of: $1) }) else { return false }
            let clip = scroll.contentView
            let before = clip.bounds.origin
            var origin = before
            origin.y += (clip.isFlipped ? 1 : -1) * clip.bounds.height * 0.6
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            scroll.reflectScrolledClipView(clip)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(300))
            if clip.bounds.origin == before { break }
        }
        let scrolls = scrollViews(under: root).map { "\(type(of: $0)) overflow \(Int(overflow(of: $0))) at \(Int($0.contentView.bounds.origin.y))" }
        FileHandle.standardError.write(Data("scroll views: \(scrolls)\nlabels: \(labels(under: root).prefix(60))\n".utf8))
        return false
    }

    private static func labels(under root: NSView) -> [String] {
        var found: [String] = []
        func walk(_ element: Any) {
            guard found.count < 400, let element = element as? NSAccessibilityProtocol else { return }
            let label = element.accessibilityLabel() ?? string(of: element.accessibilityValue())
            if !label.isEmpty { found.append(label) }
            for child in element.accessibilityChildren() ?? [] { walk(child) }
        }
        for start in descendants(of: root) {
            for child in start.accessibilityChildren() ?? [] { walk(child) }
        }
        return found
    }

    private static func bringToTop(_ target: NSRect, in root: NSView) -> Bool {
        let scrolls = scrollViews(under: root).filter { scroll in
            let visible = scroll.convert(scroll.bounds, to: nil)
            return target.midX >= visible.minX && target.midX <= visible.maxX
        }
        guard let scroll = scrolls.max(by: { $0.bounds.height < $1.bounds.height }) else { return false }
        let clip = scroll.contentView
        let inClip = clip.convert(target, from: nil)
        let top = clip.isFlipped ? inClip.minY : inClip.maxY
        let visibleTop = clip.isFlipped ? clip.bounds.minY : clip.bounds.maxY
        let delta = clip.isFlipped ? top - visibleTop : visibleTop - top
        var origin = clip.bounds.origin
        origin.y += clip.isFlipped ? delta - margin : -(delta - margin)
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        return true
    }

    private static func frame(of text: String, under root: NSView) -> NSRect? {
        var visited = 0
        func walk(_ element: Any) -> NSRect? {
            guard visited < 8_000, let element = element as? NSAccessibilityProtocol else { return nil }
            visited += 1
            let label = element.accessibilityLabel() ?? ""
            let value = string(of: element.accessibilityValue())
            if label == text || value == text {
                let frame = element.accessibilityFrame()
                if frame.width > 0, frame.height > 0 { return frame }
            }
            for child in element.accessibilityChildren() ?? [] {
                if let found = walk(child) { return found }
            }
            return nil
        }
        for start in descendants(of: root) {
            for child in start.accessibilityChildren() ?? [] {
                if let found = walk(child) { return found }
            }
        }
        return nil
    }

    private static func string(of value: Any?) -> String {
        (value as? String) ?? (value as? NSAttributedString)?.string ?? ""
    }

    private static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private static func overflow(of scroll: NSScrollView) -> CGFloat {
        (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
    }

    private static func scrollViews(under view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let scroll = view as? NSScrollView { found.append(scroll) }
        for subview in view.subviews { found += scrollViews(under: subview) }
        return found
    }
}
