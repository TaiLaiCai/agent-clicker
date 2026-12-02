import AppKit
import ApplicationServices

/// Opens the installed app's Dot profile and presses its native accessibility
/// action for a realtime call. All actions are scoped to the Dot web area.
final class DotVoiceCall {
    private let queue = DispatchQueue(label: "vRemote.dotVoiceCall")
    private var launching = false // accessed only on the main queue
    private var protectUntil: TimeInterval = 0
    var isStarting: Bool { launching || ProcessInfo.processInfo.systemUptime < protectUntil }
    private let bundleID = "com.openai.codex"

    func start() {
        guard !isStarting else {
            print("[DOT-CALL] ignored repeat during call setup")
            return
        }
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let url = URL(string: "codex://dots") else {
            print("[DOT-CALL] Codex or Accessibility unavailable")
            return
        }
        launching = true
        if let running = NSWorkspace.shared.frontmostApplication, running.bundleIdentifier == bundleID {
            let ax = AXUIElementCreateApplication(running.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.4)
            if dotArea(ax, pid: running.processIdentifier) != nil {
                attemptCall(in: running.processIdentifier)
                return
            }
        }
        AgentChatNavigation.rememberCodexChat()
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { running, error in
            DispatchQueue.main.async {
                guard let running, error == nil else {
                    self.launching = false
                    print("[DOT-CALL] Could not open Dot")
                    return
                }
                self.attemptCall(in: running.processIdentifier)
            }
        }
    }

    private func attemptCall(in pid: pid_t) {
        queue.async {
            let status = self.pressCall(in: pid)
            print("[DOT-CALL] " + status)
            DispatchQueue.main.async {
                if status == "pressed Dot Start call" {
                    self.protectUntil = ProcessInfo.processInfo.systemUptime + 10
                }
                if status == "pressed Dot End call" {
                    self.protectUntil = ProcessInfo.processInfo.systemUptime + 1.5
                }
                self.launching = false
            }
        }
    }

    private func attribute(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(e, key as CFString, &value)
        return value
    }

    private func dotArea(_ app: AXUIElement, pid: pid_t) -> AXUIElement? {
        guard let window = attribute(app, "AXFocusedWindow"),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let w = window as! AXUIElement
        guard let origin = attribute(w, "AXPosition"), let size = attribute(w, "AXSize"),
              CFGetTypeID(origin) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(origin as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(app, Float(p.x + s.width * 0.62), Float(p.y + s.height * 0.20), &hit)
        for _ in 0..<30 {
            guard let node = hit else { return nil }
            var owner: pid_t = 0
            AXUIElementGetPid(node, &owner)
            guard owner == pid else { return nil }
            if attribute(node, "AXRole") as? String == "AXWebArea" {
                let title = (attribute(node, "AXTitle") as? String ?? "").lowercased()
                return ["你的 dot", "your dot", "你的dot", "你的 dot 的个人资料"].contains(title) ? node : nil
            }
            hit = attribute(node, "AXParent").map { $0 as! AXUIElement }
        }
        return nil
    }

    private func controls(in area: AXUIElement) -> (call: AXUIElement?, profile: AXUIElement?, end: AXUIElement?) {
        var nodes = [area]
        var call: AXUIElement?
        var profile: AXUIElement?
        while let e = nodes.popLast() {
            let role = attribute(e, "AXRole") as? String ?? ""
            if ["AXCheckBox","AXButton","AXPopUpButton"].contains(role) {
                let name = ((attribute(e,"AXTitle") as? String).flatMap { $0.isEmpty ? nil : $0 }
                            ?? attribute(e,"AXDescription") as? String ?? "").lowercased()
                if ["挂断","挂断通话","结束通话","hang up","end call"].contains(name) { return (nil,nil,e) }
                if ["发起通话","开始通话","start call"].contains(name) { call = e }
                if role == "AXPopUpButton" && (name.contains("个人资料") || name.contains("profile")) && name.contains("dot") {
                    profile = e
                }
            }
            // Ignore message contents and sidebars. Search actionable controls
            // under the Dot header or its open profile.
            if ["AXLink","AXStaticText","AXTextArea","AXTable","AXOutline"].contains(role) { continue }
            nodes += attribute(e,"AXChildren") as? [AXUIElement] ?? []
        }
        return (call,profile,nil)
    }

    private func pressCall(in pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        var profileOpened = false
        var readySince: TimeInterval?
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        repeat {
            Thread.sleep(forTimeInterval: 0.15)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let area = dotArea(app,pid:pid) else {
                readySince = nil
                continue
            }
            let buttons = controls(in:area)
            if let end = buttons.end {
                guard (attribute(end, "AXEnabled") as? NSNumber)?.boolValue != false else { return "call already ending" }
                return AXUIElementPerformAction(end,kAXPressAction as CFString) == .success
                    ? "pressed Dot End call" : "Dot rejected End call"
            }
            if let call = buttons.call {
                if (attribute(call, "AXValue") as? NSNumber)?.boolValue == true { return "call already selected" }
                guard (attribute(call,"AXEnabled") as? NSNumber)?.boolValue != false else { return "call unavailable or already active" }
                // Navigation and opening the profile can replace the call UI.
                // Let the enabled control settle before initiating this one call.
                let now = ProcessInfo.processInfo.systemUptime
                if readySince == nil { readySince = now }
                guard now - (readySince ?? now) >= 1 else { continue }
                return AXUIElementPerformAction(call,kAXPressAction as CFString) == .success
                    ? "pressed Dot Start call" : "Dot rejected Start call"
            }
            readySince = nil
            if !profileOpened, let profile = buttons.profile {
                profileOpened = AXUIElementPerformAction(profile,kAXPressAction as CFString) == .success
            }
        } while ProcessInfo.processInfo.systemUptime < deadline
        return "Dot call control unavailable"
    }
}
