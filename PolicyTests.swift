import Foundation
#if CAD_IME_TEST_ONLY
@main
struct PolicyChecks {
    static func main() { selfTest() }
}
#endif
func selfTest() {
    var tests = 0
    func check(_ ok: Bool, _ what: String) {
        if !ok { fatalError("FAIL: \(what)") }
        tests += 1
        print("✓ \(what)")
    }
    func raw(_ cmd:String, _ tabs:Bool, _ input:String? = "", _ focus:String? = nil, _ role:String? = nil, _ modal:Bool = false) -> Mode {
        classify(Snapshot(command:cmd,tabsEnabled:tabs,input:input,focusedID:focus,focusedRole:role,modal:modal,windowKey:1,complete:true))
    }
    check(classify(Snapshot()) == .hold,"incomplete")
    for token in ["Command: ", "命令：", "命令:", " COMMAND ："] { check(raw(token,true) == .command, token) }
    check(raw("MTEXT",true,"corner","cmdInput","AXTextField") == .command,"placement")
    check(raw("MTEXT",true) == .hold,"placement without focus")
    for token in ["MTEXT ", "mtedit", "DDEDIT", "TEXTEDIT", "_.MText:", "多行文字", "编辑多行文字"] { check(raw(token,false) == .text,token) }
    check(raw("MTEXT",false,"*") == .hold,"ambiguous prompt")
    check(raw("MTEXT",false,nil) == .hold,"missing command input")
    check(raw("Command:",true,"",nil,"AXTextField") == .hold,"properties")
    check(raw("MTEXT",false,"","other","AXTextArea") == .hold,"text viewed elsewhere")
    check(raw("MTEXT",false,"",nil,nil,true) == .hold,"sheet")
    check(raw("XREF",false) == .hold,"unrecognized")
    var p = SwitchPolicy()
    func step(_ m: Mode, _ s: String, _ t: Double, _ w: Int? = 1) -> Action {
        p.observe(m,window:w,current:s,target:m == .text ? "CN" : "EN",at:t)
    }
    check(step(.command,"CN",0) == .wait && step(.command,"CN",0.18) == .select,"stable command")
    check(step(.command,"EN",0.36) == .satisfied,"verified")
    check(step(.command,"CN",0.54) == .manual,"manual respected")
    check(step(.hold,"CN",0.72,nil) == .idle && step(.command,"CN",0.9) == .wait && step(.command,"CN",1.08) == .manual,"transient loss does not steal manual choice")
    check(step(.text,"CN",1.26) == .wait && step(.text,"CN",1.44) == .satisfied,"already correct")
    check(step(.text,"EN",1.62) == .manual && step(.text,"EN",1.8) == .manual,"manual override while typing")
    check(step(.command,"CN",2) == .wait && step(.command,"CN",2.18) == .select,"exit editor")
    check(step(.command,"CN",2.36) == .wait && step(.command,"CN",2.54) == .select,"first retry")
    check(step(.command,"CN",2.9) == .select && step(.command,"CN",3.26) == .failed && step(.command,"CN",3.62) == .failed,"bounded retry")
    check(step(.command,"EN",3.8) == .satisfied,"late success")
    check(step(.command,"CN",4,2) == .wait && step(.command,"CN",4.18,2) == .select,"new window")
    check(step(.command,"THIRD",4.36,2) == .manual,"unexpected manual change during retry")
    p.reset()
    check(step(.text,"EN",5) == .wait && step(.text,"EN",6) == .wait && step(.text,"EN",6.18) == .select,"stale sample not counted")
    check(step(.text,"EN",6.54) == .select && step(.text,"CN",6.72) == .satisfied,"retry confirmed")
    var o = Ownership(initial:"CN")
    o.issued("EN",at:0)
    check(o.restoreIfOwned(current:"EN",restore:true) == nil,"never restore unconfirmed source")
    check(o.update("EN",at:0.2) && o.restoreIfOwned(current:"EN",restore:true) == "CN","restore owned source")
    check(o.restoreIfOwned(current:"EN",restore:false) == nil && o.restoreIfOwned(current:"FR",restore:true) == nil,"respect setting and switched app")
    o.update("FR",at:0.4)
    check(o.restoreIfOwned(current:"EN",restore:true) == nil,"release on manual change")
    o.issued("EN",at:0.6)
    check(!o.update("EN",at:2),"stale confirmation")
    var s = Session()
    s.enter(99)
    let ticket = s.generation
    check(s.valid(ticket,front:99,trusted:true,enabled:true),"current session")
    check(!s.valid(ticket,front:100,trusted:true,enabled:true),"wrong foreground")
    check(!s.valid(ticket,front:99,trusted:false,enabled:true),"permission revoked")
    check(!s.valid(ticket,front:99,trusted:true,enabled:false),"paused")
    s.enter(nil); s.enter(99)
    check(!s.valid(ticket,front:99,trusted:true,enabled:true),"old callback after quick return to same process")
    func r(light:Bool=false, trust:Bool=true, active:Bool=true, started:Bool=true, since:Double=10, age:Double=20,
           enabled:Bool=true, configured:Bool=true) -> Route {
        route(enabled:enabled,simple:light,trusted:trust,configured:configured,foreground:active,
              started:started,age:age,sinceLaunch:since)
    }
    check(r() == .inspect, "ready in foreground")
    check(r(trust:false) == .permission, "show missing permission")
    check(r(light:true,trust:false) == .light, "no AX in light mode")
    check(r(light:true) == .light, "light stays light when authorized")
    check(r(active:false) == .standby && r(light:true,active:false) == .standby, "no work outside CAD")
    check(r(started:false) == .starting, "do not scan unfinished startup")
    check(r(age:5.99) == .starting && r(since:2.9) == .starting, "protect startup window")
    check(r(light:true,age:3) == .starting, "light mode startup protection")
    check(r(enabled:false) == .pause && r(light:true,enabled:false) == .pause, "no sampling on pause")
    check(r(configured:false) == .settings, "unavailable input")
    check(nextDelay(misses:6,dialog:false) > nextDelay(misses:2,dialog:false), "back off on busy UI")
    check(nextDelay(misses:10,dialog:true) == 0.45, "dialog waiting")
    var strict = SwitchPolicy()
    func idle(_ current:String, _ time:Double) -> Action {
        strict.observe(.command,window:1,current:current,target:"EN",at:time,enforceTarget:true)
    }
    check(idle("EN",0) == .wait && idle("EN",0.2) == .satisfied, "idle English initially confirmed")
    check(idle("CN",0.4) == .select, "idle English recovers after missed editor transition")
    check(idle("CN",0.6) == .wait && idle("CN",0.8) == .select && idle("CN",1.2) == .select && idle("CN",1.6) == .failed, "idle enforcement retains bounded retries")
    check(idle("EN",1.8) == .satisfied && idle("CN",2) == .select, "idle enforcement rearms only after confirmed success")
    check(Snapshot(command:" Command: ").isIdleCommand && !Snapshot(command:"MTEDIT").isIdleCommand, "strict behavior restricted to idle command status")
    print("PASS \(tests)")
}
