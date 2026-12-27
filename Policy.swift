import Foundation

enum Mode: String {
    case command = "命令栏"
    case text = "多行文字"
    case hold = "保持当前输入法"
}
struct Snapshot {
    var command: String?
    var tabsEnabled: Bool?
    var input: String?
    var focusedID: String?
    var focusedRole: String?
    var modal = false
    var windowKey: Int?
    var complete = false
    var normalizedCommand: String {
        let trimmed = (command ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return String(trimmed.drop(while: { "._'".contains($0) }))
            .trimmingCharacters(in: CharacterSet(charactersIn: "：: \t\n\r"))
    }
    var isIdleCommand: Bool { ["COMMAND", "命令"].contains(normalizedCommand) }
}
func classify(_ s: Snapshot) -> Mode {
    guard s.complete, !s.modal, s.command != nil, let tabs = s.tabsEnabled else { return .hold }
    let cmd = s.normalizedCommand
    if let role = s.focusedRole, ["AXTextField","AXTextArea","AXComboBox","AXSearchField","AXSecureTextField"].contains(role), s.focusedID != "cmdInput" { return .hold }
    if ["MTEXT","MTEDIT","DDEDIT","TEXTEDIT","多行文字","编辑多行文字","编辑文字","文字编辑"].contains(cmd), !tabs, s.input == "" { return .text }
    if tabs && (cmd == "COMMAND" || cmd == "命令" || s.focusedID == "cmdInput") { return .command }
    return .hold
}

enum Action: Equatable {
    case idle, wait, satisfied, manual, select, failed
}
// Two successive observations select a mode. A missing sample cannot undo an override.
struct SwitchPolicy {
    private(set) var active: Mode = .hold
    private(set) var attempts = 0
    private var candidate: Mode = .hold
    private var samples = 0
    private var settled = false
    private var manual = false
    private var issuedAt = -Double.infinity
    private var before = ""
    private var window: Int?
    private var lastTime = -Double.infinity
    private(set) var revision = 0
    mutating func reset() {
        let next = revision &+ 1
        self = SwitchPolicy()
        revision = next
    }
    mutating func observe(_ mode: Mode, window key: Int?, current: String, target: String, at t: Double, enforceTarget: Bool = false) -> Action {
        if let key {
            if let seen = window, seen != key { reset() }
            window = key
        }
        if mode == .hold || current.isEmpty || target.isEmpty || key == nil {
            candidate = .hold
            samples = 0
            return .idle
        }
        if candidate != mode || t - lastTime > 0.85 { candidate = mode; samples = 0 }
        samples = min(samples + 1, 2)
        lastTime = t
        guard samples >= 2 else { return .wait }
        if active != mode {
            active = mode
            attempts = 0
            settled = false
            manual = false
            issuedAt = -Double.infinity
            before = current
        }
        if current == target { settled = true; manual = false; return .satisfied }
        // Returning to an idle command line must not inherit a Chinese override
        // from an unobserved/brief text edit. Retry only after a confirmed mode.
        if enforceTarget && mode == .command && (settled || manual) {
            settled = false; manual = false; attempts = 0
            issuedAt = -Double.infinity; before = current
        }
        if manual { return .manual }
        if !enforceTarget && (settled || (attempts > 0 && current != before)) { manual = true; return .manual }
        if t - issuedAt < 0.32 { return .wait }
        guard attempts < 3 else { return .failed }
        attempts += 1
        issuedAt = t
        return .select
    }
}

// Ownership is acquired on read-back only. A later manual change releases it.
struct Ownership {
    var initial: String
    private(set) var confirmed: String?
    private var pending: String?
    private var sentAt: Double = 0
    mutating func issued(_ id: String, at t: Double) { pending = id; sentAt = t }
    @discardableResult mutating func update(_ id: String, at t: Double) -> Bool {
        if let next = pending {
            if id == next && t - sentAt < 0.9 {
                confirmed = next; pending = nil
                return true
            }
            if t - sentAt >= 0.9 { pending = nil }
        }
        if confirmed != nil && confirmed != id { confirmed = nil }
        return false
    }
    func restoreIfOwned(current: String, restore: Bool) -> String? {
        guard restore, !initial.isEmpty, confirmed == current, current != initial else { return nil }
        return initial
    }
}

struct Session {
    private(set) var generation = 0
    private(set) var pid: Int32?
    mutating func enter(_ value: Int32?) { generation &+= 1; pid = value }
    func valid(_ ticket: Int, front: Int32?, trusted: Bool, enabled: Bool) -> Bool {
        generation == ticket && pid != nil && front == pid && trusted && enabled
    }
}

enum Route { case pause, permission, settings, standby, starting, light, inspect }

func route(enabled:Bool, simple:Bool, trusted:Bool, configured:Bool, foreground:Bool, started:Bool,
           age:TimeInterval, sinceLaunch:TimeInterval) -> Route {
    guard enabled else { return .pause }
    guard simple || trusted else { return .permission }
    guard configured else { return .settings }
    guard foreground else { return .standby }
    guard started, age >= 6, sinceLaunch >= 3 else { return .starting }
    return simple ? .light : .inspect
}

func nextDelay(misses:Int, dialog:Bool) -> TimeInterval {
    if dialog { return 0.45 }
    return misses >= 6 ? 1.5 : (misses >= 3 ? 0.55 : 0.20)
}
