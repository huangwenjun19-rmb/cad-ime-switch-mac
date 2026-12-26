import AppKit
import SwiftUI

struct Dashboard: View {
    @ObservedObject var model: Monitor
    private var warning: Bool { (!model.authorized && !model.simple) || !model.hasSources || model.status == "切换未成功" }
    private var color: Color { model.enabled ? (warning ? .orange : .teal) : .secondary }
    private func picker(_ cn: Bool) -> some View {
        let id = cn ? model.chinese : model.english
        return HStack {
            Text(cn ? "多行文字" : (model.simple ? "切回 CAD" : "命令栏"))
            Spacer()
            Picker(cn ? "多行文字输入法" : "命令输入法",selection: Binding(
                get: { cn ? model.chinese : model.english },
                set: { model.choose($0,isChinese:cn) })) {
                    if !model.options.contains(where: { $0.id == id }) { Text("请选择").tag(id) }
                    ForEach(model.options, id: \.id) { source in Text(source.name).tag(source.id) }
            }.labelsHidden().frame(width:174)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:12) {
                Image(systemName: "keyboard").font(.system(size: 34)).foregroundStyle(.teal)
                    .frame(width:54,height:54).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text("CAD 输入法").font(.system(size:22,weight:.semibold))
                    Text("AutoCAD 2027   ·   0.2.0").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.running ? "切回 AutoCAD" : (model.launching ? "正在启动…" : "启动 AutoCAD")) { model.openCAD() }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.launching)
            }
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Circle().fill(color).frame(width:9,height:9)
                    Text(model.status).font(.system(size:16,weight:.semibold))
                    Spacer()
                    Button(model.enabled ? "暂停" : "恢复") { model.toggle() }
                }
                Text(model.message).fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
                if !model.authorized && !model.simple {
                    HStack {
                        #if CAD_IME_TARGET_GRANTS
                        if #available(macOS 27.3, *) {
                            Button("申请访问 AutoCAD") { model.askForCAD() }.buttonStyle(.borderedProminent)
                        }
                        #endif
                        Button("打开系统设置") { model.permissions() }
                        Button("在访达中显示助手") { model.reveal() }
                    }
                    Text("若系统允许，建议只选 AutoCAD 2027。请先确认授权范围，也可以使用无需授权的轻量模式。").font(.callout).fixedSize(horizontal:false,vertical:true)
                }
                if !model.errorText.isEmpty { Text(model.errorText).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(color.opacity(0.09),in:RoundedRectangle(cornerRadius:14))
            Picker("工作模式",selection:Binding(get:{model.simple},set:{model.setSimple($0)})) {
                Text("自动中英文").tag(false)
                Text("轻量模式").tag(true)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
            Text(model.simple ? "只在切回 CAD 后切英文。中文请手动切换，无需辅助功能权限。" :
                    "命令栏用英文。进入 MTEXT 编辑时切中文，退出后回到英文。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            VStack(alignment:.leading,spacing:10) {
                picker(false)
                if !model.simple { Divider(); picker(true) }
                Divider()
                Toggle("离开 CAD 时恢复之前的输入法",isOn:Binding(get:{model.restore},set:{model.setRestore($0)})).toggleStyle(.checkbox)
            }.padding(14).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:5) {
                Text("当前输入法  " + model.keyboard + "     ·     " + (model.running ? "CAD 已启动" : "CAD 未启动") + "     ·     " + (model.simple ? "无需辅助功能" : (model.authorized ? "辅助功能已授权" : "辅助功能未授权")))
                Text(model.last).foregroundStyle(.secondary)
            }.font(.callout)
            Spacer(minLength:0)
            Divider()
            HStack {
                Button("重新检测") { model.recheck() }
                Button("退出助手") { NSApp.terminate(nil) }
                Spacer()
                Text("关闭窗口后，可在菜单栏找到 CAD 中/英。").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(24).frame(width:536,height:620,alignment:.topLeading)
    }
}

final class App: NSObject, NSApplicationDelegate {
    let monitor = Monitor()
    var window: NSWindow!
    var item: NSStatusItem!
    func applicationDidFinishLaunching(_ note: Notification) {
        let main = NSMenu()
        let appEntry = main.addItem(withTitle:"CAD 输入法",action:nil,keyEquivalent:"")
        let sub = NSMenu()
        appEntry.submenu = sub
        sub.addItem(withTitle:"显示设置",action:#selector(show),keyEquivalent:",").target = self
        sub.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        sub.addItem(withTitle:"退出 CAD 输入法",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        NSApp.mainMenu = main
        item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item.button?.target = self; item.button?.action = #selector(menu)
        monitor.didChange = { [weak self] in self?.refresh() }
        monitor.start()
        let host = NSHostingController(rootView:Dashboard(model:monitor))
        window = NSWindow(contentViewController:host)
        window.title = "CAD 输入法"
        window.styleMask = [.titled,.closable,.miniaturizable]
        window.setContentSize(NSSize(width:536,height:620))
        window.isReleasedWhenClosed = false
        window.center()
        show()
    }
    func refresh() {
        let text = !monitor.enabled ? "CAD 暂停" : (monitor.simple ? "CAD 轻量" : (monitor.authorized ? "CAD 中/英" : "CAD 中/英 !"))
        if item.button?.title != text { item.button?.title = text }
        item.button?.toolTip = monitor.status + " · " + monitor.message
    }
    @objc func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool { show();return true }
    @objc func toggle() { monitor.toggle() }
    @objc func recheck() { monitor.recheck() }
    @objc func changeMode() { monitor.setSimple(!monitor.simple) }
    @objc func menu() {
        let m = NSMenu()
        m.addItem(withTitle:monitor.status,action:nil,keyEquivalent:"")
        m.addItem(withTitle:monitor.last,action:nil,keyEquivalent:"")
        m.addItem(.separator())
        m.addItem(withTitle:"显示设置…",action:#selector(show),keyEquivalent:"").target = self
        m.addItem(withTitle:monitor.running ? "切回 AutoCAD" : "启动 AutoCAD",action:#selector(Monitor.openCAD),keyEquivalent:"").target = monitor
        m.addItem(withTitle:monitor.enabled ? "暂停自动切换" : "恢复自动切换",action:#selector(toggle),keyEquivalent:"").target = self
        m.addItem(withTitle:monitor.simple ? "改用自动中英文" : "改用轻量模式",action:#selector(changeMode),keyEquivalent:"").target = self
        m.addItem(withTitle:"重新检测",action:#selector(recheck),keyEquivalent:"").target = self
        m.addItem(.separator())
        m.addItem(withTitle:"退出助手",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        item.menu = m; item.button?.performClick(nil); item.menu = nil
    }
    func applicationWillTerminate(_ n:Notification) { monitor.stop() }
}
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
withExtendedLifetime(delegate) { app.run() }
