import AppKit
import ApplicationServices

enum RemoteReading {
    private static func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    private static func window(of app: NSRunningApplication) -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.35)
        guard let w = attr(root, "AXFocusedWindow"), CFGetTypeID(w) == AXUIElementGetTypeID() else { return nil }
        return (w as! AXUIElement)
    }

    static func scroll(up: Bool) {
        guard let app = NSWorkspace.shared.frontmostApplication, let w = window(of: app),
              let position = attr(w, "AXPosition"), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attr(w, "AXSize"), CFGetTypeID(size) == AXValueGetTypeID() else { return }
        var p = CGPoint.zero
        var s = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &p),
              AXValueGetValue(size as! AXValue, .cgSize, &s), s.height > 0 else { return }
        let distance = Int32(min(1800, s.height * 0.64))
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                            wheel1: up ? distance : -distance, wheel2: 0, wheel3: 0)
        event?.location = CGPoint(x: p.x + s.width * 0.68, y: p.y + s.height * 0.48)
        event?.postToPid(app.processIdentifier)
    }

    static func copyReply() {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              ["com.openai.codex","com.anysphere.sand","com.meta.endo"].contains(id) else { NSSound.beep(); return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let w = window(of: app) else { return }
            var stack: [(AXUIElement, Bool)] = [(w, false)]
            var visited = 0
            // Search in reverse document order. Only the assistant footer of
            // the Codex transcript uses plain "Copy"; prompts use "Copy message".
            while let (e, inTranscript) = stack.popLast(), visited < 4000 {
                visited += 1
                let role = attr(e, "AXRole") as? String ?? ""
                if ["AXStaticText","AXLink","AXTextArea","AXTextField","AXToolbar","AXOutline"].contains(role) { continue }
                let classes = attr(e, "AXDOMClassList") as? [String] ?? []
                let transcript = inTranscript || classes.contains("thread-scroll-container")
                if role == "AXButton" {
                    let names = ["AXDescription","AXTitle","AXHelp"].compactMap { (attr(e, $0) as? String)?.lowercased() }
                    let specific = ["copy response","copy reply","copy assistant message","复制回复","复制回答","拷贝回复"]
                    let footerCopy = id == "com.openai.codex" && transcript && classes.contains("button-icon")
                        && names.contains(where: { ["copy","复制"].contains($0) })
                    if footerCopy || names.contains(where: specific.contains) {
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
                        if AXUIElementPerformAction(e, kAXPressAction as CFString) == .success { return }
                    }
                    continue
                }
                for child in attr(e, "AXChildren") as? [AXUIElement] ?? [] { stack.append((child, transcript)) }
            }
            DispatchQueue.main.async { NSSound.beep() }
        }
    }
}
