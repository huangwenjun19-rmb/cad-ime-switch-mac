import AppKit
import ApplicationServices
import Carbon
import SwiftUI

let cadID = "com.autodesk.AutoCAD2027"
// Ask about AutoCAD only on macOS versions that support per-app grants.
private func canReadCAD(prompt: Bool = false) -> Bool {
    #if CAD_IME_TARGET_GRANTS
    if #available(macOS 27.3, *) {
        let options: [String:Any] = [
            kAXTrustedCheckOptionTargetBundleIdentifier as String: cadID,
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt
        ]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
    #endif
    return AXIsProcessTrusted()
}
private let prefs = UserDefaults.standard
private let uptime = { ProcessInfo.processInfo.systemUptime }

final class Monitor: NSObject, ObservableObject {
    @Published var enabled = true
    @Published var simple = prefs.bool(forKey:"simple")
    @Published var authorized = false
    @Published var status = "正在检查"
    @Published var message = ""
    @Published var last = "还没有切换记录"
    @Published var keyboard = ""
    @Published var running = false
    @Published var launching = false
    @Published var errorText = ""
    @Published var options = [Source]()
    @Published var english = prefs.string(forKey:"english") ?? "com.apple.keylayout.ABC"
    @Published var chinese = prefs.string(forKey:"chinese") ?? "com.apple.inputmethod.SCIM.ITABC"
    @Published var restore = (prefs.object(forKey:"restoreOnLeave") as? Bool) ?? true
    var didChange: (() -> Void)?
    private var timer: Timer?
    private let inspector = Inspector()
    private let queue = DispatchQueue(label:"cad.ime.ax",qos:.utility)
    private var busy = false
    private var session = Session()
    private var ownership: Ownership?
    private var policy = SwitchPolicy()
    private var nextRead = 0.0
    private var misses = 0
    private var previousError: OSStatus = 0
    private var launchedAt = -Double.infinity
    private var tryingPID: pid_t?
    private var sessionPID: pid_t? { session.pid }
    private var front: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == cadID else { return nil }
        return app
    }
    var hasSources: Bool {
        options.contains{ $0.id == english } && (simple || (english != chinese && options.contains{ $0.id == chinese }))
    }
    private var cad: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier:cadID).first{!$0.isTerminated}
    }
    func start() {
        let c = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification,NSWorkspace.didDeactivateApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification,NSWorkspace.didTerminateApplicationNotification] {
            c.addObserver(self,selector:#selector(appChanged(_:)),name:name,object:nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(wake),name:NSWorkspace.didWakeNotification,object:nil)
        DistributedNotificationCenter.default().addObserver(self,selector:#selector(inputChanged),
            name:Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),object:nil)
        recheck()
    }
    private func update(_ state: String, _ detail: String) {
        if status != state { status = state }
        if message != detail { message = detail }
        didChange?()
    }
    @objc private func wake() { recheck() }
    @objc private func inputChanged() { DispatchQueue.main.async { [weak self] in self?.recheck() } }
    func recheck() {
        end(restoreNow:false)
        options = sources()
        misses = 0; nextRead = 0
        errorText = ""
        tick()
    }
    func choose(_ id: String, isChinese: Bool) {
        if isChinese { chinese = id } else { english = id }
        prefs.set(id,forKey:isChinese ? "chinese" : "english")
        recheck()
    }
    func setSimple(_ yes:Bool) { simple = yes; prefs.set(yes,forKey:"simple"); recheck() }
    func setRestore(_ value: Bool) { restore = value; prefs.set(value,forKey:"restoreOnLeave") }
    func toggle() { enabled.toggle(); end(restoreNow:false); tick() }
    func stop() {
        timer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        end(restoreNow:front != nil)
    }
    @objc private func appChanged(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == cadID else { return }
        if note.name == NSWorkspace.didDeactivateApplicationNotification || note.name == NSWorkspace.didTerminateApplicationNotification {
            if app.processIdentifier == sessionPID {
                end(restoreNow:note.name == NSWorkspace.didDeactivateApplicationNotification)
            }
            schedule(0.12)
        } else {
            if note.name == NSWorkspace.didLaunchApplicationNotification {
                tryingPID = app.processIdentifier; launchedAt = uptime()
            }
            tick()
        }
    }
    private func end(restoreNow: Bool) {
        if restoreNow, authorized || simple, let own = ownership,
           let id = own.restoreIfOwned(current:currentSource().id,restore:restore),
           let source = sources().first(where: { $0.id == id }) {
            _ = TISSelectInputSource(source.object)
            record("离开 CAD，恢复到 " + source.name)
        }
        session.enter(nil)
        ownership = nil
        policy.reset(); misses = 0; nextRead = 0
        queue.async { [inspector] in inspector.reset() }
    }
    private func schedule(_ delta: Double) {
        timer?.invalidate()
        let t = Timer(timeInterval:delta,repeats:false) { [weak self] _ in self?.tick() }
        t.tolerance = min(0.08,delta*0.10)
        RunLoop.main.add(t,forMode:.common)
        timer = t
    }
    private func tick() {
        var interval = 1.25
        defer { schedule(interval) }
        let trust = canReadCAD()
        if authorized != trust { authorized = trust }
        let cadApp = cad
        if running != (cadApp != nil) { running = cadApp != nil }
        if launching && uptime() - launchedAt > 35 {
            launching = false
            errorText = "启动等待时间较长，请检查 AutoCAD 窗口。助手不会反复启动它。"
        }
        let current = currentSource()
        if current.name != keyboard { keyboard = current.name }
        let active = front
        if sessionPID != nil && (!enabled || (!trust && !simple) || sessionPID != active?.processIdentifier || !hasSources) {
            end(restoreNow:false)
        }
        let path = route(enabled:enabled,simple:simple,trusted:trust,configured:hasSources,
                         foreground:active != nil,started:active?.isFinishedLaunching ?? false,
                         age:active?.launchDate.map { Date().timeIntervalSince($0) } ?? 60,
                         sinceLaunch:tryingPID == active?.processIdentifier ? uptime() - launchedAt : .infinity)
        switch path {
        case .pause: update("自动切换已暂停","可以继续使用 CAD。恢复后才会重新识别。"); return
        case .permission: update("需要辅助功能权限","允许助手访问 AutoCAD 2027，完成后会自动复查。"); return
        case .settings: update("请检查输入法",simple ? "请选择一个可用的英文输入法。" : "请选择两个不同且可用的输入法。"); return
        case .standby:
            if launching { update("正在启动 AutoCAD","启动期间不读取 CAD 界面。") }
            else if running { update("等待切回 CAD","AutoCAD 在后台，助手不扫描界面。") }
            else { update("准备就绪",simple ? "打开 AutoCAD 2027 后只切英文。" : "打开 AutoCAD 2027，进入图纸后开始识别。") }
            return
        case .starting:
            interval = 0.9
            update("等待 CAD 启动完成","暂不扫描界面，也不切换输入法。")
            return
        case .light, .inspect: break
        }
        guard let pid = active?.processIdentifier else {return}
        if sessionPID != pid {
            session.enter(pid)
            ownership = Ownership(initial:current.id)
            policy.reset()
            update(simple ? "轻量模式" : "正在识别绘图区",simple ? "仅切回 CAD 时切英文。" : "在开始页或对话框内保持当前输入法。")
        }
        if ownership?.update(current.id,at:uptime()) == true { record("已切换到 " + current.name) }
        interval = 0.19
        if path == .light {
            apply(Snapshot(command:"Command:",tabsEnabled:true,input:"",windowKey:1,complete:true))
            if policy.active == .command && (status.contains("轻量") || status == "保留手动选择" || status == "切换未成功") { interval = 1.1 }
            return
        }
        guard !busy else { return }
        if uptime() < nextRead { interval = min(1.1,max(0.14,nextRead - uptime())); return }
        let ticket = session.generation
        let sent = uptime()
        busy = true
        queue.async { [weak self] in
            guard let self else { return }
            let s = self.inspector.read(pid)
            DispatchQueue.main.async {
                self.busy = false
                guard self.session.valid(ticket,front:self.front?.processIdentifier,trusted:canReadCAD(),enabled:self.enabled) else { return }
                if uptime() - sent > 0.22 { self.apply(Snapshot()); return }
                self.apply(s)
            }
        }
    }
    private func record(_ event: String) {
        last = Date().formatted(date:.omitted,time:.standard) + "   " + event
    }
    private func apply(_ s:Snapshot) {
        let mode = classify(s)
        let current = currentSource()
        let target = mode == .text ? chinese : english
        let step = policy.observe(mode,window:s.modal ? nil : s.windowKey,current:current.id,target:target,at:uptime(),
                                  enforceTarget:!simple && s.isIdleCommand && mode == .command)
        if !s.complete {
            misses = min(12,misses + 1)
            nextRead = uptime() + nextDelay(misses:misses,dialog:s.modal)
            update(s.modal ? "对话框内不切换" : "等待绘图区就绪",
                   s.modal ? "关闭对话框后自动继续。" : "未识别到命令栏，已降低检查频率。请确认已打开图纸。")
            return
        }
        misses = 0; nextRead = 0
        switch step {
        case .idle: update("保持当前输入法","在其他输入框或未识别的界面不切换。")
        case .wait: break
        case .manual: update("保留手动选择","切换到下一种编辑状态后再接管。")
        case .satisfied: update((simple ? "轻量模式" : mode.rawValue) + " · " + current.name,
                               !simple && s.isIdleCommand ? "已回到命令栏，保持英文；文字编辑时切中文。" : "已确认输入法。你可以随时手动切换。")
        case .select:
            guard let source = sources().first(where: { $0.id == target }) else { recheck(); return }
            guard let f = front, f.processIdentifier == sessionPID, simple || canReadCAD(), enabled else { return }
            previousError = TISSelectInputSource(source.object)
            if previousError == noErr { ownership?.issued(target,at:uptime()) }
            update("正在确认" + source.name,"已尝试 \(policy.attempts) / 3 次。")
        case .failed:
            let msg = previousError == noErr ? "系统未确认切换" : "系统返回 \(previousError)"
            if status != "切换未成功" { record(msg + "，已停止重试") }
            update("切换未成功",msg + "。请手动切换或点「重新检测」。")
        }
    }
    @objc func openCAD() {
        if let app = cad { _ = app.activate(options:[.activateAllWindows,.activateIgnoringOtherApps]); return }
        guard !launching else { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:cadID) else {
            errorText = "未找到本机的 AutoCAD 2027。"; return
        }
        launching = true; launchedAt = uptime(); errorText = ""
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at:url,configuration:config) { [weak self] app,error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.launching = false
                if let error { self.errorText = "无法打开 CAD，\(error.localizedDescription)" }
                if let app { self.tryingPID = app.processIdentifier; self.launchedAt = uptime() }
                self.tick()
            }
        }
        tick()
    }
    #if CAD_IME_TARGET_GRANTS
    func askForCAD() {
        if #available(macOS 27.3, *) { _ = canReadCAD(prompt:true); tick() }
        else { permissions() }
    }
    #endif
    func permissions() {
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    func reveal() { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
}
