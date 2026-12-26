import Foundation
import ApplicationServices

// Use only on the serial AX queue. The cache never stores text or command values.
final class Inspector {
    private var pid: pid_t?
    private var window: AXUIElement?
    private var serial = 0
    private var controls: [String: AXUIElement] = [:]
    private var pending: [AXUIElement] = []
    private var visited = 0
    private var retries = 0
    private var nextScan: TimeInterval = 0
    private var deadline: TimeInterval = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func reset() {
        pid = nil
        window = nil
        invalidate()
    }

    private func invalidate(after delay: TimeInterval = 0) {
        controls.removeAll()
        pending.removeAll()
        visited = 0
        retries = 0
        nextScan = now + delay
    }

    private func element(_ object: AnyObject) -> AXUIElement? {
        guard CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }

    // AX timeouts apply to individual handles. Never change the process-wide setting.
    // Unsupported attributes in a successful batch are AXValue errors / CFNull.
    private func values(_ node: AXUIElement, _ keys: [String]) -> [AnyObject]? {
        let left = deadline - now
        guard left > 0.002,
              AXUIElementSetMessagingTimeout(node, Float(min(0.025, left))) == .success else { return nil }
        var array: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, keys as CFArray, [], &array) == .success,
              let data = array as? [AnyObject], data.count == keys.count else { return nil }
        return data
    }

    // A canvas or the MTEXT editor can legitimately have no focused AX element.
    // Do not mistake an AX timeout for this case.
    private func absent(_ value: AnyObject) -> Bool {
        if CFGetTypeID(value) == CFNullGetTypeID() { return true }
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        let v = value as! AXValue
        var error: AXError = .failure
        return AXValueGetValue(v, .axError, &error) && (error == .noValue || error == .attributeUnsupported)
    }
    private func locate(in win: AXUIElement) -> Bool {
        if controls.count == 3 { return true }
        guard now >= nextScan else { return false }
        if pending.isEmpty { pending = [win] }
        // Resume next tick instead of walking the same prefix on each attempt.
        for _ in 0..<128 {
            guard now < deadline - 0.010 else { return false }
            guard visited < 3200, let node = pending.popLast() else {
                invalidate(after: 0.8)
                return false
            }
            guard let a = values(node, [kAXIdentifierAttribute, kAXRoleAttribute, kAXChildrenAttribute]) else {
                if retries < 2 { pending.append(node); retries += 1 }
                else { retries = 0; visited += 1 }
                return false
            }
            visited += 1
            retries = 0
            if a[1] as? String == "AXSheet" { invalidate(after: 0.25); return false }
            if let id = a[0] as? String, ["cmdStatus", "cmdInput", "filetab"].contains(id) {
                controls[id] = node
                if controls.count == 3 { pending.removeAll(); return true }
            }
            if let children = a[2] as? [AXUIElement] {
                pending.append(contentsOf: children.prefix(max(0, 3200 - pending.count)))
            }
            if pending.isEmpty { invalidate(after: 0.8); return false }
        }
        return false
    }

    private func control(_ id: String, _ key: String, in win: AXUIElement) -> AnyObject? {
        guard let node = controls[id],
              let a = values(node, [kAXIdentifierAttribute, key, kAXWindowAttribute]),
              a[0] as? String == id else { return nil }
        if let owner = element(a[2]), !CFEqual(owner, win) { return nil }
        return a[1]
    }

    func read(_ pid: pid_t) -> Snapshot {
        deadline = now + 0.085
        var s = Snapshot()
        if self.pid != pid { reset(); self.pid = pid }
        let app = AXUIElementCreateApplication(pid)
        let keys = [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute]
        guard let pair = values(app, keys), let win = element(pair[0]) else { return s }
        if window.map({ !CFEqual($0, win) }) ?? true {
            invalidate()
            window = win
            serial &+= 1
        }
        s.windowKey = serial
        guard let w = values(win, [kAXRoleAttribute, kAXSubroleAttribute, kAXModalAttribute, "AXSheets"]),
              let role = w[0] as? String else { return s }
        if role == "AXSheet" || (w[2] as? Bool) == true ||
            ["AXDialog", "AXSystemDialog"].contains(w[1] as? String ?? "") ||
            (w[3] as? [AXUIElement])?.isEmpty == false {
            s.modal = true
            return s
        }
        let focus = element(pair[1])
        if let focus {
            guard let f = values(focus, [kAXRoleAttribute, kAXIdentifierAttribute, kAXTopLevelUIElementAttribute]),
                  let focusRole = f[0] as? String else { return s }
            s.focusedRole = focusRole
            s.focusedID = f[1] as? String
            if focusRole == "AXSheet" || element(f[2]).map({ !CFEqual($0, win) }) == true {
                s.modal = true
                return s
            }
        } else if !absent(pair[1]) { return s }
        guard locate(in: win), now < deadline - 0.009 else { return s }
        guard let command = control("cmdStatus", kAXHelpAttribute, in: win) as? String,
              let enabled = control("filetab", kAXEnabledAttribute, in: win) as? Bool,
              let input = control("cmdInput", kAXValueAttribute, in: win) as? String else {
            if now < deadline - 0.002 { invalidate(after: 0.1) }
            return s
        }
        // Reject results from a search that overlapped a focus/window transition.
        guard let current = values(app, keys),
              let currentWin = element(current[0]), CFEqual(win, currentWin),
              now < deadline else { return s }
        if let focus {
            guard let checked = element(current[1]), CFEqual(checked, focus) else { return s }
        } else if !absent(current[1]) { return s }
        s.command = command
        s.tabsEnabled = enabled
        s.input = input.isEmpty ? "" : "*"
        s.complete = true
        return s
    }
}
