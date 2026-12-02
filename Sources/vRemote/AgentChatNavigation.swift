import AppKit
import ApplicationServices

enum AgentChatNavigation {
    private static let codexID = "com.openai.codex"
    private static let titleKey = "remotePreviousCodexChatTitle"
    private static let threadKey = "remotePreviousCodexThreadID"
    private static var previousRow: AXUIElement?

    private static func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(node, key as CFString, &result)
        return result
    }

    private static func focusedWindow(_ app: NSRunningApplication) -> AXUIElement? {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.4)
        guard let w = value(ax, "AXFocusedWindow"), CFGetTypeID(w) == AXUIElementGetTypeID() else { return nil }
        return (w as! AXUIElement)
    }

    private static func isDot(_ title: String) -> Bool {
        ["你的 dot", "你的dot", "你的 dot 的个人资料", "your dot", "your dot’s profile"].contains(title.lowercased())
    }

    private static func sidebarChat(_ title: String, in window: AXUIElement) -> AXUIElement? {
        var nodes = [window]
        while let node = nodes.popLast() {
            let role = value(node, "AXRole") as? String ?? ""
            if role == "AXButton" {
                if value(node, "AXTitle") as? String == title || value(node, "AXDescription") as? String == title,
                   (value(node, "AXDOMClassList") as? [String])?.contains("before:sidebar-item") == true {
                    return node
                }
            }
            if ["AXStaticText","AXTextArea","AXLink","AXButton"].contains(role) { continue }
            nodes += (value(node, "AXChildren") as? [AXUIElement] ?? []).reversed()
        }
        return nil
    }

    // The local session index provides stable deep links without touching the
    // clipboard, which may be carrying a reply between two assistants.
    private static func threadID(for title: String) -> String? {
        let index = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/session_index.jsonl")
        guard let text = try? String(contentsOf: index, encoding: .utf8) else { return nil }
        var matches = Set<String>()
        for line in text.split(separator: "\n") {
            guard let row = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  row["thread_name"] as? String == title, let id = row["id"] as? String,
                  UUID(uuidString: id) != nil else { continue }
            matches.insert(id)
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func rememberCodexChat() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: codexID).first,
              let window = focusedWindow(app), let title = value(window, "AXTitle") as? String,
              !title.isEmpty, !isDot(title) else { return }
        let id = threadID(for: title)
        let row = sidebarChat(title, in: window)
        guard row != nil || id != nil else { return }
        previousRow = row
        UserDefaults.standard.set(title, forKey: titleKey)
        UserDefaults.standard.set(id, forKey: threadKey)
    }

    static func open(_ target: RemoteMappingTarget) {
        let workspace = NSWorkspace.shared
        let bundleID: String
        switch target {
        case .openCodex, .openDot: bundleID = codexID
        case .openGrokBot: bundleID = "com.anysphere.sand"
        case .openMuse: bundleID = "com.meta.endo"
        default: return
        }
        guard let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        let window = bundleID == codexID ? running.flatMap(focusedWindow) : nil
        let onDot = window.flatMap { value($0, "AXTitle") as? String }.map(isDot) == true
        var link: URL?
        if target == .openDot && !onDot {
            rememberCodexChat()
            link = URL(string: "codex://dots")
        } else if target == .openCodex && (onDot || running == nil) {
            if let id = UserDefaults.standard.string(forKey: threadKey), UUID(uuidString: id) != nil {
                link = URL(string: "codex://threads/" + id)
            } else if let window, let title = UserDefaults.standard.string(forKey: titleKey) {
                running?.activate(options: [.activateIgnoringOtherApps])
                if let row = previousRow, AXUIElementPerformAction(row, kAXPressAction as CFString) == .success { return }
                if let row = sidebarChat(title, in: window), AXUIElementPerformAction(row, kAXPressAction as CFString) == .success { return }
            }
        }
        if let link {
            workspace.open([link], withApplicationAt: appURL, configuration: .init(), completionHandler: nil)
        } else if let running, running.activate(options: [.activateIgnoringOtherApps]) {
            if let window { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
        } else {
            workspace.openApplication(at: appURL, configuration: .init(), completionHandler: nil)
        }
    }
}
