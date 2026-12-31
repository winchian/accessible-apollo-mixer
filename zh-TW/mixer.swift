import AppKit
// Apollo 混音器：把 Universal Audio Apollo 的通道排成一條一條，用 VoiceOver 就能調。
// 每個通道條由上往下：name、48V、mute、solo、volume fader、peak level、pan、input、output、send、audio plug-in。

// ---- 跟 UA Mixer Engine 的連線 ----
final class Engine {
    private var fd: Int32 = -1; private let cond = NSCondition(); private var got: [String: Any] = [:]; private var vals: [String: Any] = [:]
    private var watch: [String: [(Any) -> Void]] = [:]; var lost: (() -> Void)?
    init?() {
        fd = socket(AF_INET, SOCK_STREAM, 0); var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = (in_port_t(ProcessInfo.processInfo.environment["UAD_PORT"] ?? "") ?? 4710).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r != 0 { return nil }
        var one: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        Thread.detachNewThread { [self] in
            var buf = Data(), tmp = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(fd, &tmp, tmp.count); if n <= 0 { DispatchQueue.main.async { self.lost?() }; return }
                buf.append(contentsOf: tmp[0..<n])
                while let z = buf.firstIndex(of: 0) {
                    let m = buf.subdata(in: buf.startIndex..<z); buf.removeSubrange(buf.startIndex...z)
                    guard let j = try? JSONSerialization.jsonObject(with: m) as? [String: Any], let p = j["path"] as? String, let d = j["data"] else { continue }
                    cond.lock(); if p.hasSuffix("/value") { vals[p] = d } else { got[p] = d }; cond.broadcast(); cond.unlock()
                    if p.hasSuffix("/value") { DispatchQueue.main.async { self.deliver(p, d) } }
                }
            }
        }
    }
    // 剛改過的值先不聽回報：連按的時候，前一下的回報會晚到，會把新的值蓋掉。過 0.3 秒再對一次
    private var sent: [String: Date] = [:], late = Set<String>()
    private func deliver(_ p: String, _ d: Any) {
        cond.lock(); let t = sent[p]; cond.unlock(); guard let t = t, Date().timeIntervalSince(t) < 0.3 else { watch[p]?.forEach { $0(d) }; return }
        if late.insert(p).inserted { DispatchQueue.main.asyncAfter(deadline: .now() + 0.33) { self.late.remove(p); self.cond.lock(); let v = self.vals[p]; self.cond.unlock(); if let v = v { self.deliver(p, v) } } }
    }
    private func send(_ s: String) { let b = Array(s.utf8) + [0]; _ = b.withUnsafeBytes { write(fd, $0.baseAddress!, b.count) } }
    func get(_ p: String) -> [String: Any] {
        cond.lock(); got[p] = nil; send("get \(p)"); let end = Date(timeIntervalSinceNow: 2)
        while got[p] == nil { if !cond.wait(until: end) { break } }
        let r = got[p] as? [String: Any] ?? [:]; cond.unlock(); return r
    }
    func kids(_ p: String) -> [String] { ((get(p)["children"] as? [String: Any]) ?? [:]).keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }.map { "\(p)/\($0)" } }
    func props(_ p: String) -> [String: [String: Any]] { get(p)["properties"] as? [String: [String: Any]] ?? [:] }
    func set(_ p: String, _ v: String) { cond.lock(); sent["\(p)/value"] = Date(); send("set \(p)/value \(v)"); cond.unlock() }
    func subscribe(_ p: String, _ f: @escaping (Any) -> Void) { watch["\(p)/value", default: []].append(f); send("subscribe \(p)/value") }
    func value(_ p: String) -> Any? { cond.lock(); defer { cond.unlock() }; return vals["\(p)/value"] }
    // 等某個值變得跟原本不同，最多等 t 秒
    func change(_ p: String, from old: String, within t: Double) -> Bool {
        let end = Date(timeIntervalSinceNow: t); cond.lock(); defer { cond.unlock() }
        while (vals["\(p)/value"] as? String ?? "") == old { if !cond.wait(until: end) { return false } }
        return true
    }
}
var ua: Engine!
func dbText(_ v: Double) -> String { v <= -143 ? "-∞ dB" : String(format: "%.1f dB", v == 0 ? 0 : v) }

// ---- 控制項 ----
// 推桿和旋鈕。VoiceOver 念 text，上下調整走 step；Shift 加方向鍵是細調。
final class Slide: NSView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true; if window?.firstResponder === self || moving { NSAccessibility.post(element: self, notification: .valueChanged) } } } }
    var norm = 0.0 { didSet { needsDisplay = true } }
    let label: String; let hint: String; var step: (Int, Bool) -> Void = { _, _ in }; var drag: ((Double) -> Void)?; private var moving = false
    init(_ l: String, _ h: String) { label = l; hint = h; super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false; heightAnchor.constraint(equalToConstant: 24).isActive = true; focusRingType = .exterior }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }
    override func draw(_ r: NSRect) {
        NSColor.controlBackgroundColor.setFill(); bounds.fill(); NSColor.controlAccentColor.withAlphaComponent(0.45).setFill(); NSRect(x: 0, y: 0, width: bounds.width * min(1, max(0, norm)), height: bounds.height).fill()
        NSColor.separatorColor.setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        ("\(label)  \(text)" as NSString).draw(at: NSPoint(x: 5, y: 4), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
    }
    func go(_ d: Int, _ fine: Bool) { moving = true; step(d, fine); moving = false }
    override func keyDown(with e: NSEvent) { let f = e.modifierFlags.contains(.shift); switch e.keyCode { case 126, 124: go(1, f); case 125, 123: go(-1, f); default: super.keyDown(with: e) } }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); mouseDragged(with: e) }
    override func mouseDragged(with e: NSEvent) { drag?(min(1, max(0, Double(convert(e.locationInWindow, from: nil).x / bounds.width)))) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { label }
    override func accessibilityHelp() -> String? { hint }
    override func accessibilityValue() -> Any? { text }
    override func accessibilityPerformIncrement() -> Bool { go(1, false); return true }
    override func accessibilityPerformDecrement() -> Bool { go(-1, false); return true }
    override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }
    override func setAccessibilityFocused(_ f: Bool) { if f { window?.makeFirstResponder(self) } }
}
// 開關。跟 Logic 一樣念 on、off
final class Switch: NSButton {
    var tap: (Bool) -> Void = { _ in }
    convenience init(_ t: String, _ h: String) { self.init(frame: .zero); title = t; setButtonType(.pushOnPushOff); bezelStyle = .rounded; setAccessibilityLabel(t); setAccessibilityHelp(h); target = self; action = #selector(hit) }
    @objc func hit() { tap(state == .on) }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .switch }
    override func accessibilityValue() -> Any? { state == .on ? "on" : "off" }
    func show(_ on: Bool) { let s: NSControl.StateValue = on ? .on : .off; if state != s { state = s; NSAccessibility.post(element: self, notification: .valueChanged) } }
}
final class Push: NSButton {
    var tap: () -> Void = {}
    convenience init(_ t: String, _ label: String, _ h: String) { self.init(frame: .zero); title = t; bezelStyle = .rounded; setAccessibilityLabel(label); setAccessibilityHelp(h); target = self; action = #selector(hit) }
    @objc func hit() { tap() }
}
final class Check: NSButton {
    var tap: (Bool) -> Void = { _ in }
    convenience init(_ t: String) { self.init(frame: .zero); setButtonType(.switch); title = t; setAccessibilityLabel(t); target = self; action = #selector(hit) }
    @objc func hit() { tap(state == .on) }
}
final class Pick: NSMenuItem { var run: () -> Void = {}; convenience init(_ t: String, on: Bool = false, _ f: @escaping () -> Void) { self.init(title: t, action: #selector(hit), keyEquivalent: ""); target = self; run = f; state = on ? .on : .off } ; @objc func hit() { run() } }
func popUp(_ m: NSMenu, _ v: NSView) { m.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.height), in: v) }
// 名字包住幾個控制項，像 Logic 的插槽
final class Box: NSStackView {
    convenience init(_ name: String, _ v: [NSView]) { self.init(views: v); orientation = .vertical; alignment = .leading; spacing = 3; edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 0); setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel(name) }
}
func num(_ a: Any?) -> Double { (a as? NSNumber)?.doubleValue ?? 0 }
func flag(_ a: Any?) -> Bool { (a as? NSNumber)?.boolValue ?? false }

// 錄音軟體收到效果後（on）還是效果前（off）的聲音。Console 裡叫 UAD REC 和 UAD MON
func recSwitch(_ inputs: [String], _ h: String) -> Switch {
    let s = Switch("UAD REC", h); var dry = Set(inputs)
    for p in inputs { ua.subscribe("\(p)/RecordPreEffects") { if flag($0) { dry.insert(p) } else { dry.remove(p) }; s.show(dry.isEmpty) } }
    s.tap = { on in for p in inputs { ua.set("\(p)/RecordPreEffects", on ? "false" : "true") } }; return s
}
// dB 推桿：-144 到上限。低於 -60 直接到 -∞
func dbSlide(_ s: Slide, _ path: String, max top: Double) {
    let put = { (v: Double) in ua.set(path, String(format: "%.2f", v)); s.text = dbText(v); s.norm = v <= -143 ? 0 : (v + 60) / (top + 60) }
    var now = -144.0
    ua.subscribe(path) { now = num($0); s.text = dbText(now); s.norm = now <= -143 ? 0 : (now + 60) / (top + 60) }
    s.step = { d, fine in var v = now <= -143 ? (d > 0 ? -60 : -144) : now + Double(d) * (fine ? 0.1 : 1); if v < -60 { v = -144 }; now = min(top, v); put(now) }
    s.drag = { x in now = x < 0.01 ? -144 : -60 + x * (top + 60); put(now) }
}
func boolSwitch(_ s: Switch, _ path: String) { ua.subscribe(path) { s.show(flag($0)) }; s.tap = { ua.set(path, $0 ? "true" : "false") } }
func announce(_ t: String) { NSAccessibility.post(element: NSApp.mainWindow ?? NSApp!, notification: .announcementRequested, userInfo: [.announcement: t, .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
// ---- 48V ----
// 弄錯會傷設備，所以：放在通道名稱正下方、通道名稱直接帶著開或關、讀不到就說讀不到，不會當成關著。
// 接成一對的，左右各有一顆 48V。任何一顆開著就報 on；開和關都是兩顆一起。
func phantoms(_ p: String, _ stereo: Bool) -> [String] {
    var c = [p]; if stereo, let i = p.lastIndex(of: "/"), let n = Int(p[p.index(after: i)...]) { c.append("\(p[...i])\(n + 1)") }
    let analog = ["Mic", "Line"].contains(ua.props(p)["IOType"]?["value"] as? String ?? "")      // ADAT 也有這一項，但沒接前級時標成不能用，就不要列
    return c.compactMap { ua.kids("\($0)/preamps").first }.filter { guard let q = ua.props($0)["48V"] else { return false }; return analog || q["enabled"].map(flag) ?? true }.map { "\($0)/48V" }
}
func phantomRead(_ l: [String]) -> Bool? { let v = l.map { ua.props(String($0.dropLast(4)))["48V"]?["value"] as? NSNumber }; return v.contains { $0?.boolValue == true } ? true : v.contains { $0 == nil } ? nil : false }
final class Phantom {
    let sw = Switch("48V", "48V 幻象電源。電容式麥克風才需要，打開之前會先問。"), name: String, list: [String]; var said: (String) -> Void = { _ in }
    private var on: [String: Bool] = [:], now: Bool?, mine = Date.distantPast
    init(_ n: String, _ l: [String]) {
        name = n; list = l; now = phantomRead(l)
        for x in l { ua.subscribe(x) { [weak self] v in self?.on[x] = flag(v); self?.update() } }
        sw.tap = { [weak self] in self?.turn($0) }
    }
    var text: String { now.map { $0 ? "48V on" : "48V off" } ?? "48V 讀不到" }
    func draw() { sw.show(now ?? false); sw.bezelColor = now == true ? .systemRed : nil; said(text) }
    private func update() {
        guard on.count == list.count || on.values.contains(true) else { return }; let v = on.values.contains(true); if v == now { return draw() }
        now = v; draw(); if Date().timeIntervalSince(mine) > 1.5 { announce("\(name), \(text)") }      // 在原廠 Console 或別的地方被改了，馬上告訴你
    }
    private func turn(_ v: Bool) {
        if v && !sure("要打開 \(name) 的 48V 嗎？電容式麥克風才需要。鋁帶麥克風，或是接著其他設備的輸出，開了可能會弄壞。") { return draw() }
        mine = Date(); list.forEach { ua.set($0, v ? "true" : "false") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [self] in let r = phantomRead(list); if r != v { now = r; draw(); announce("沒有改成功。\(name), \(text)") } }      // 讀回來確認
    }
}

// ---- 效果器視窗：每個旋鈕一個推桿，名稱和數值都是 UAD 自己的 ----
// 每個通道最前面的數位 EQ。聲音是 UAD Cambridge，名稱和順序照 Logic 的 Channel EQ。
let eqPlug = "UAD Cambridge", eqFlat = [0.05, 0.2511, 0, 0.5, 0.4628, 0, 1, 0, 1, 0.5, 0.6333, 0.3333, 0, 0, 1, 0.5, 0.5624, 0.3333, 0, 0, 1, 0.5, 0.4979, 0.3333, 0, 0, 1, 0.5, 0.6990, 0, 1, 0, 1, 0.05, 1, 0, 0, 0, 1, 0.5]
let eqRows: [(Int, String)] = {
    var r: [(Int, String)] = [(2, "Low Cut On/Off"), (1, "Low Cut Frequency"), (0, "Low Cut Slope")]
    let bands: [(String, Int)] = [("Low Shelf", 3), ("Peak 1", 9), ("Peak 2", 15), ("Peak 3", 21), ("High Shelf", 27)]
    for (n, i) in bands { r.append((i + 5, n + " On/Off")); r.append((i + 1, n + " Frequency")); r.append((i, n + " Gain")); r.append((i + 2, n + " Q-Factor")) }
    r.append((35, "High Cut On/Off")); r.append((34, "High Cut Frequency")); r.append((33, "High Cut Slope")); r.append((39, "Master Gain")); return r
}()
func eqText(_ n: String, _ t: String) -> String { n.hasSuffix("Slope") && Int(t) != nil ? "\(t) dB/Oct" : t.hasSuffix(" k") ? t + "Hz" : t }
func plugName(_ n: String) -> String { n == eqPlug ? "Channel EQ" : n.hasPrefix("UAD ") ? String(n.dropFirst(4)) : n }
func putPlugin(_ slot: String, _ n: String) {
    windows[slot]?.close(); ua.set("\(slot)/EffectName", n); guard n == eqPlug else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { for (i, v) in eqFlat.enumerated() { ua.set("\(slot)/parameters/\(i)/NormalizedValue", String(v)) } }
}
var windows: [String: NSWindow] = [:]
func openPlugin(_ slot: String, _ strip: String, _ name: String) {
    if let w = windows[slot], w.title.hasSuffix(name) { w.makeKeyAndOrderFront(nil); return }
    windows[slot]?.close(); var rows: [NSView] = []
    let by = Check("bypass"); ua.subscribe("\(slot)/Power") { by.state = flag($0) ? .off : .on }; by.tap = { ua.set("\(slot)/Power", $0 ? "false" : "true") }; rows.append(by)
    let isEQ = name == "Channel EQ", list: [(String, String)] = isEQ ? eqRows.map { ("\(slot)/parameters/\($0.0)", $0.1) } : ua.kids("\(slot)/parameters").map { ($0, "") }
    for (p, title) in list {
        let q = ua.props(p); guard let n = isEQ ? title : q["Name"]?["value"] as? String else { continue }; let nv = "\(p)/NormalizedValue", sv = "\(p)/StringValue"
        if n.hasSuffix("On/Off") { let k = Switch(n, ""); k.show(num(q["NormalizedValue"]?["value"]) > 0.5); ua.subscribe(nv) { k.show(num($0) > 0.5) }; k.tap = { ua.set(nv, $0 ? "1" : "0") }; rows.append(k); continue }
        let s = Slide(n, "\(n)。上下調整，Shift 加方向鍵細調。"), say = { (t: String) in isEQ ? eqText(n, t) : t }, top = isEQ && n.hasSuffix("Slope") ? 0.3 : 1
        s.text = say(q["StringValue"]?["value"] as? String ?? ""); var x = num(q["NormalizedValue"]?["value"]); s.norm = x; let stepped = q["StepValue"] != nil
        ua.subscribe(sv) { if let t = $0 as? String { s.text = say(t) } }; ua.subscribe(nv) { x = num($0); s.norm = x }
        s.step = { d, fine in      // 一直走到念出來的數值真的變了為止，不會按了沒反應
            let old = ua.value(sv) as? String ?? s.text; for _ in 0..<20 { let y = min(top, max(0, x + Double(d) * (stepped ? 0.05 : fine ? 0.002 : 0.01))); if y == x { break }; x = y; ua.set(nv, String(format: "%.4f", x)); if ua.change(sv, from: old, within: 0.08) { break } }
            if let t = ua.value(sv) as? String { s.text = say(t) }; s.norm = x
        }
        s.drag = { y in x = min(top, y); ua.set(nv, String(format: "%.4f", x)) }; rows.append(s)
    }
    let st = NSStackView(views: rows); st.orientation = .vertical; st.alignment = .leading; st.spacing = 6; st.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    for r in rows where r is Slide { r.widthAnchor.constraint(equalToConstant: 340).isActive = true }
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 364, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.title = "\(strip): \(name)"; w.contentView = st; w.center(); windows[slot] = w; if testing { w.orderBack(nil) } else { w.makeKeyAndOrderFront(nil) }
    ua.subscribe("\(slot)/EffectName") { [weak w] in if let v = w, v.isVisible, plugName($0 as? String ?? "") != name { v.close() } }      // 插槽換成別的，舊視窗的旋鈕就不對了
    if rows.count > 1 { w.makeFirstResponder(rows[1]) }
}
// 只列已授權的效果，照類別分
var catalog: [(String, [String])] = []
func loadCatalog() {
    var m: [String: [String]] = [:]
    for p in ua.kids("/plugins") { let q = ua.props(p); guard flag(q["Authorized"]?["value"]), let n = q["Name"]?["value"] as? String else { continue }; for c in (q["Categories"]?["value"] as? String ?? "其他").split(separator: ",") { m[String(c), default: []].append(n) } }
    catalog = m.keys.sorted().map { ($0, m[$0]!.sorted()) }
}

// ---- 控制台設定 ----
// 引擎會說每個設定的型別、範圍和選項，照著產生開關、選單和推桿，所以換別台 Apollo 也能用。名稱用 Console 裡的說法。
let conNames: [String: String] = ["MaxDelayComp": "Input Delay Compensation", "TOSLink": "Digital Input", "TOSLinkOutput": "Digital Output", "DimAttenuation": "Dim Level", "FuncSwitchMode": "FCN Switch", "AltMonSelection": "Alt Monitor Selection", "CueBusCount": "Cue Bus Count", "Enable24dBMode": "+24 dBu Mode", "InputJackSensingDisabled": "Disable Input Jack Sensing", "CRMonitorLevel": "Monitor Level", "MixToMono": "Mono", "MixInSource": "Source", "DimOn": "Dim", "MirrorsToDigital": "Mirror To Digital", "OutputDestination": "Output", "HiZ": "Hi-Z", "IOType": "Input Type", "Stereo": "Stereo Link", "SoloSafe": "Solo Safe", "PostFaderOverride": "Send Position Override", "RecordPreEffects": "Record Dry (UAD MON)", "SendPostFader": "Send Post Fader", "HP1SendPostFader": "HP 1 Sends Post Fader", "HP2SendPostFader": "HP 2 Sends Post Fader", "HP3SendPostFader": "HP 3 Sends Post Fader", "HP4SendPostFader": "HP 4 Sends Post Fader", "IOMapPreset": "I/O Matrix Preset", "AltMonTrim": "Alt Trim", "AltMonEnabled": "Use As Alt Monitor", "TotalDSPLoad": "DSP", "TotalPGMLoad": "PGM", "TotalMEMLoad": "MEM", "Pan2": "Pan Right", "TalkbackMicSelect": "Talkback Mic", "Pad": "Pad"]
// 引擎只給數字的
let conChoices: [String: [(String, String)]] = ["AltMonSelection": [("0", "Main"), ("1", "Alt 1"), ("2", "Alt 2")], "PostFaderOverride": [("-1", "Follow HP / Cue setting"), ("0", "Pre Fader"), ("1", "Post Fader")]]
let dims: [Double] = [9, 17, 26, 34, 43, 51, 60]      // Dim 引擎只收這幾個值
extension String { var cap: String { capitalized.replacingOccurrences(of: "Hp", with: "HP").replacingOccurrences(of: "Adat", with: "ADAT").replacingOccurrences(of: "S/Pdif", with: "S/PDIF") } }
// 引擎內部用的，或引擎說能改但其實不收的
let conHide: Set<String> = ["Type", "Name", "StereoName", "ID", "Active", "DeviceName", "DeviceHwID", "DeviceTypeID", "DeviceOnline", "MultiUnitOrder", "AppCommand", "MixerState", "MeterPulse", "Dirty", "UndoRedo", "UndoRecording", "SerialNumber", "ProtocolVersion", "Progress", "OverridingApp", "PTMode", "PrimedSnapshot", "ModifiedSessions", "IOMapPresetDirty", "IOMapUsingDefault", "ClockLocked", "AudioStreaming", "DeviceConnectionMode", "DefaultSpans", "ActiveSpans", "DSPSpanning", "AnalogBoardID", "SelectedOnFront", "PreampInputKnobSteps", "PreampGainCustomDisplayText", "CustomIntegratedPreampInputMeter", "AdatDeviceUid", "ControlsMode", "ChannelHidden", "PGADisabledInLineMode", "RemoteSolo", "TalkbackMaster", "ChannelIndex", "SurroundStereoFoldDown", "DanteDeviceLatency", "DelayCompGroup", "Isolate", "TalkbackInPhysicalCR"]
func conLabel(_ k: String) -> String { conNames[k] ?? k.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression) }
func conShown(_ k: String, _ m: [String: Any]) -> Bool {
    if ["TotalDSPLoad", "TotalPGMLoad", "TotalMEMLoad", "Version"].contains(k) { return true }
    if conHide.contains(k) || flag(m["readonly"]) || k.hasSuffix("Tapered") || k.hasSuffix("ListChanged") || k.hasPrefix("TotalDriver") || k.hasPrefix("Max") && k != "MaxDelayComp" || k.hasPrefix("LLMDisk") || k.hasPrefix("FirstMADI") { return false }
    if m["type"] as? String == "string" { return !(m["values"] as? [Any] ?? []).isEmpty }; return true
}
func conAsk(_ path: String, _ k: String) -> String? {
    switch k {
    case "SampleRate": return "要改取樣率嗎？正在用 Apollo 的程式聲音會斷一下。直播或錄音中不要改。"
    case "ClockSource": return "要改時脈來源嗎？外部沒有接時脈的話會沒有聲音。"
    case "Mute", "MixInSource": return ua.props(path)["IOType"]?["value"] as? String == "Monitor" ? "這是監聽輸出，改了之後 VoiceOver 可能會跟著沒聲音。要繼續嗎？" : nil
    default: return nil
    }
}
func sure(_ q: String?) -> Bool { guard let q = q else { return true }; let a = NSAlert(); a.messageText = q; a.addButton(withTitle: "取消"); a.addButton(withTitle: "繼續"); return a.runModal() == .alertSecondButtonReturn }
func conRow(_ path: String, _ k: String, _ m: [String: Any]) -> NSView? {
    guard conShown(k, m) else { return nil }; let n = conLabel(k), full = "\(path)/\(k)".replacingOccurrences(of: "//", with: "/"), v = m["value"]
    if k.hasPrefix("Total") || k == "Version" { let t = Slide(n, "用量，只能看"); t.text = k == "Version" ? "\(v ?? "")" : String(format: "%.1f %%", num(v)); t.norm = num(v) / 100; ua.subscribe(full) { if k != "Version" { t.text = String(format: "%.1f %%", num($0)); t.norm = num($0) / 100 } }; return t }
    if m["type"] as? String == "bool" {
        let s = Switch(n, ""); s.show(flag(v)); s.isEnabled = m["enabled"].map(flag) ?? true; ua.subscribe(full) { s.show(flag($0)) }
        s.tap = { on in if !sure(on || k == "Mute" ? conAsk(path, k) : nil) { s.show(!on); return }; ua.set(full, on ? "true" : "false") }; return s
    }
    if let list = m["values"] as? [Any] ?? conChoices[k]?.map({ ["value": $0.0, "string": $0.1] as [String: Any] }), !list.isEmpty {
        let p = Push("", n, "選一個"), text = { (x: Any?) -> String in for i in list { if let d = i as? [String: Any], "\(d["value"] ?? "")" == "\(x ?? "")" { return d["string"] as? String ?? "\(d["value"] ?? "")" } }; return "\(x ?? "")" }
        let show = { (x: Any?) in let t = text(x); p.title = t.isEmpty ? "—" : t; p.setAccessibilityLabel(t.isEmpty ? n : "\(n)，\(t)") }; show(v); ua.subscribe(full) { show($0) }
        p.tap = { [weak p] in guard let p = p else { return }; let menu = NSMenu(), now = ua.props(path)[k]?["value"]
            func fill(_ m: NSMenu, _ l: [Any], _ pre: String) { for i in l {
                let d = i as? [String: Any], val = "\(d?["value"] ?? i)", name = d?["string"] as? String ?? val
                if let c = d?["children"] as? [Any] { let f = NSMenuItem(title: name, action: nil, keyEquivalent: ""), s = NSMenu(); fill(s, c, "\(pre)\(val)/"); f.submenu = s; m.addItem(f); continue }
                let it = Pick(name, on: "\(now ?? "")" == val) { if sure(conAsk(path, k)) { ua.set(full, pre + val) } }; if let e = d?["enabled"], !flag(e) { it.action = nil }; m.addItem(it) } }
            fill(menu, ua.props(path)[k]?["values"] as? [Any] ?? list, ""); popUp(menu, p) }
        return p
    }
    let lo = num(m["min"]), hi = num(m["max"]); guard hi > lo else { return nil }; let s = Slide(n, "\(n)。上下調整，Shift 加方向鍵細調。")
    if lo <= -144 { dbSlide(s, full, max: hi); s.text = dbText(num(v)); return s }
    let float = m["type"] as? String == "float", db = float && (hi - lo > 5) && k != "Tempo" && k != "BassMgrXOverFreq" || k == "DimAttenuation", pan = float && lo == -1 && hi == 1; var x = num(v)
    let show = { s.text = pan ? (x == 0 ? "0" : String(format: "%+d", Int((x * (x < 0 ? 64 : 63)).rounded()))) : db ? String(format: "%.1f dB", x) : k == "BassMgrXOverFreq" ? String(format: "%.0f Hz", x) : float ? String(format: "%.1f", x) : String(Int(x)); s.norm = (x - lo) / (hi - lo) }
    show(); ua.subscribe(full) { x = num($0); show() }; let put = { ua.set(full, float ? String(format: "%.4f", x) : String(Int(x.rounded()))); show() }
    s.step = { d, fine in if k == "DimAttenuation" { x = d > 0 ? dims.first { $0 > x } ?? 60 : dims.last { $0 < x } ?? 9; put(); return }; x = min(hi, max(lo, x + Double(d) * (pan ? (fine ? 1 : 4) / 64 : float && fine ? 0.1 : 1))); put() }; s.drag = { x = lo + $0 * (hi - lo); if !float { x = x.rounded() }; put() }; return s
}
func conRows(_ path: String, skip: Set<String> = []) -> [NSView] {
    let q = ua.props(path); return q.keys.filter { !skip.contains($0) }.sorted { conLabel($0) < conLabel($1) }.compactMap { conRow(path, $0, q[$0]!) }
}
// 一條設定，跟通道條一樣的走法
func conStrip(_ name: String, _ v: [NSView]) -> NSView {
    let t = NSTextField(labelWithString: name); t.font = .boldSystemFont(ofSize: 13); let s = NSStackView(views: [t] + v); s.orientation = .vertical; s.alignment = .leading; s.spacing = 5; s.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
    s.setHuggingPriority(.required, for: .vertical); s.setAccessibilityElement(true); s.setAccessibilityRole(.layoutItem); s.setAccessibilityLabel(name); for r in v where r is Slide { r.widthAnchor.constraint(equalToConstant: 230).isActive = true }; return s
}
func conPage(_ dev: String) -> [NSView] {
    let undo = Push("Undo", "Undo", "復原 UAD 的上一個動作"); undo.tap = { conUndo("undo") }; let redo = Push("Redo", "Redo", "重做"); redo.tap = { conUndo("redo") }
    let surround: Set<String> = ["SurroundTrimLevel", "SurroundSolo", "SurroundMute", "SurroundOutputEnabled", "StereoSubOutputEnabled", "BassMgrHPOn", "BassMgrLPOn", "BassMgrXOverFreq", "DigitalMirrorPreGainAndMute"], sm = ua.props(dev)["SurroundMonitorMode"]?["value"] as? String ?? "STEREO"
    var out = [conStrip("System", conRows("/") + [undo, redo]), conStrip("Hardware", conRows(dev, skip: ["Enable24dBMode"]))]
    for o in ua.kids("\(dev)/outputs") {
        let q = ua.props(o), n = (q["Name"]?["value"] as? String ?? "").cap, type = q["IOType"]?["value"] as? String ?? ""; let v = conRows(o, skip: (sm == "STEREO" ? surround : []).union(["IOType"] + (["Monitor", "Cue", "Headphone"].contains(type) ? ["Stereo"] : [])))
        if v.isEmpty || type.hasPrefix("Monitor R") && sm == "STEREO" || type == "Cue" && !flag(q["Active"]?["value"]) { continue }; out.append(conStrip(["Monitor", "Headphone"].contains(type) ? n : type == "Cue" ? (n.hasPrefix("Cue") ? n : "\(n) cue") : "\(n) output", v))
    }
    return out
}
func conUndo(_ t: String) { if let l = ua.props("/")["UndoRedo"]?["values"] as? [[String: Any]], let i = l.last(where: { $0["type"] as? String == t && flag($0["enabled"]) }) ?? nil { ua.set("/UndoRedo", "\(i["value"]!)") } else { NSSound.beep() } }
// 通道條上沒有列出來的其他設定
func openSetup(_ path: String, _ name: String) {
    let key = path + "#setup"; if let w = windows[key] { w.makeKeyAndOrderFront(nil); return }
    var v = conRows(path, skip: ["Mute", "Solo", "FaderLevel", "Pan", "RecordPreEffects"]); if let p = ua.kids("\(path)/preamps").first { v += conRows(p, skip: ["Gain", "48V", "LowCut", "Pad", "Phase"]) }
    for s in ua.kids("\(path)/sends") { let q = ua.props(s), id = q["ID"]?["value"] as? String ?? "", aux = id.hasPrefix("aux"); if q["Pan"]?["value"] == nil && aux { continue }; let b = conRows(s, skip: aux ? ["Gain", "Bypass"] : []); if !b.isEmpty { v.append(Box("\((q["Name"]?["value"] as? String ?? id).cap) send", b)) } }
    let st = NSStackView(views: v); st.orientation = .vertical; st.alignment = .leading; st.spacing = 6; st.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12); var all = v; for b in v { if let x = b as? Box { all += x.arrangedSubviews } }; for r in all where r is Slide { r.widthAnchor.constraint(equalToConstant: 320).isActive = true }
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 364, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.title = "\(name): setup"; w.contentView = st; w.center(); windows[key] = w; if testing { w.orderBack(nil) } else { w.makeKeyAndOrderFront(nil) }; if let f = v.first { w.makeFirstResponder(f) }
}

// ---- 通道條 ----
final class Strip: NSStackView {
    let path: String; let name: String; var peak = -144.0; let isAux: Bool; private var slotsAt = 0, phantom: Phantom?
    required init?(coder: NSCoder) { nil }
    init(_ p: String, _ q: [String: [String: Any]], aux: Bool) {
        path = p; isAux = aux; let raw = q[flag(q["Stereo"]?["value"]) ? "StereoName" : "Name"]?["value"] as? String ?? ""; name = raw.cap; super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 5; edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8); setHuggingPriority(.required, for: .vertical)
        setAccessibilityElement(true); setAccessibilityRole(.layoutItem); setAccessibilityLabel(name); setAccessibilityHelp("\(name) 通道條")
        let nm = NSTextField(labelWithString: name); nm.font = .boldSystemFont(ofSize: 13); nm.setAccessibilityLabel("name"); add(nm)
        let ph = phantoms(p, flag(q["Stereo"]?["value"])); if !ph.isEmpty { let k = Phantom(name, ph); phantom = k; k.said = { [weak self, name] in self?.setAccessibilityLabel("\(name), \($0)"); nm.stringValue = "\(name)   \($0)" }; k.draw(); add(k.sw) }
        let mute = Switch("mute", aux ? "靜音，只影響這條 AUX" : "靜音這一路"); boolSwitch(mute, "\(p)/Mute"); add(mute)
        if q["Solo"] != nil { let s = Switch("solo", "獨奏"); boolSwitch(s, "\(p)/Solo"); add(s) }
        if q["RecordPreEffects"] != nil { add(recSwitch([p], "這一路錄音時，要不要把 UAD 效果錄進去")) }
        let f = Slide("volume fader", "音量推桿。一格 1 dB，Shift 加方向鍵 0.1 dB。"), top = num(q["FaderLevel"]?["max"]); dbSlide(f, "\(p)/FaderLevel", max: top == 0 ? 12 : top); add(f)
        let lv = NSTextField(string: ""); lv.setAccessibilityLabel("volume fader level"); lv.setAccessibilityHelp("直接輸入分貝數，按 Return"); lv.target = self; lv.action = #selector(typed(_:)); ua.subscribe("\(p)/FaderLevel") { if lv.currentEditor() == nil { lv.stringValue = dbText(num($0)) } }; add(lv)
        let pk = Push("-∞ dB", "peak level meter", "最大音量。按一下重新計算。"); pk.tap = { [weak self] in self?.peak = -144; pk.title = "-∞ dB"; pk.setAccessibilityValue("signal clipping off") }; pk.setAccessibilityValue("signal clipping off")
        ua.subscribe("\(p)/meters/0/MeterPeakLevel") { [weak self] in guard let s = self else { return }; let v = num($0); if v > s.peak { s.peak = v; pk.title = v <= -77 ? "-∞ dB" : String(format: "%.1f dB", v); pk.setAccessibilityLabel("peak level meter, \(pk.title)"); if v >= -0.1 { pk.setAccessibilityValue("signal clipping on") } } }; add(pk)
        if q["Pan"] != nil {
            let s = Slide("pan", "左右位置，-64 到 +63"); var x = 0.0; let show = { s.text = x == 0 ? "0" : String(format: "%+d", Int((x * (x < 0 ? 64 : 63)).rounded())); s.norm = (x + 1) / 2 }
            ua.subscribe("\(p)/Pan") { x = num($0); show() }; s.step = { d, fine in x = min(1, max(-1, ((x * 64).rounded() + Double(d) * (fine ? 1 : 4)) / 64)); ua.set("\(p)/Pan", String(format: "%.4f", x)); show() }; s.drag = { x = $0 * 2 - 1; ua.set("\(p)/Pan", String(format: "%.4f", x)); show() }; add(s)
        }
        if let pre = ua.kids("\(p)/preamps").first {
            let r = ua.props(pre); let g = Slide("input gain", "麥克風前級增益"); let lo = num(r["Gain"]?["min"]), hi = num(r["Gain"]?["max"]); var x = lo
            let show = { g.text = String(format: "%.0f dB", x); g.norm = (x - lo) / max(1, hi - lo) }; ua.subscribe("\(pre)/Gain") { x = num($0); show() }
            g.step = { d, _ in x = min(hi, max(lo, x + Double(d))); ua.set("\(pre)/Gain", String(format: "%.0f", x)); show() }; g.drag = { x = (lo + $0 * (hi - lo)).rounded(); ua.set("\(pre)/Gain", String(format: "%.0f", x)); show() }
            var v: [NSView] = [g]
            for (k, t) in [("LowCut", "low cut"), ("Pad", "pad"), ("Phase", "phase invert")] where r[k] != nil { let s = Switch(t, t); boolSwitch(s, "\(pre)/\(k)"); v.append(s) }
            let b = Box("input", v); add(b); g.widthAnchor.constraint(equalToConstant: 186).isActive = true
        }
        for s in ua.kids("\(p)/sends") {
            let r = ua.props(s); guard let id = r["ID"]?["value"] as? String, id.hasPrefix("aux") else { continue }; let t = (r["Name"]?["value"] as? String ?? id).cap
            let b = Check("bypass"); ua.subscribe("\(s)/Bypass") { b.state = flag($0) ? .on : .off }; b.tap = { ua.set("\(s)/Bypass", $0 ? "true" : "false") }; add(Box(t, [b]))
            let k = Slide("send knob", "送到 \(t) 的量"); dbSlide(k, "\(s)/Gain", max: 12); add(k)
        }
        let more = Push("setup", "setup", "這個通道的其他設定：輸入種類、立體聲、輸出、Cue 送出"); more.tap = { [name] in openSetup(p, name) }; add(more)
        slotsAt = arrangedSubviews.count; slots()
        for s in ua.kids("\(p)/effects") { ua.subscribe("\(s)/EffectName") { [weak self] _ in self?.slots() } }
    }
    func add(_ v: NSView) { addArrangedSubview(v); if v is Slide || v is NSTextField { v.widthAnchor.constraint(equalToConstant: 196).isActive = true } }
    @objc func typed(_ f: NSTextField) { let t = f.stringValue.replacingOccurrences(of: "dB", with: "").trimmingCharacters(in: .whitespaces); if let v = Double(t), v <= 12 { ua.set("\(path)/FaderLevel", String(v)) } else { NSSound.beep() } }
    func slots() {
        var focus = -1; let old = Array(arrangedSubviews[slotsAt...]); for (i, v) in old.enumerated() where (window?.firstResponder as? NSView)?.isDescendant(of: v) == true { focus = i }
        old.forEach { $0.removeFromSuperview() }
        var blank = false
        for s in ua.kids("\(path)/effects") {
            let n = (ua.props(s)["EffectName"]?["value"] as? String ?? ""), short = plugName(n); let ls = Push(n.isEmpty ? "＋" : "list", n.isEmpty ? "audio plug-in" : "list", "選效果器"); ls.tap = { [weak self] in self?.choose(s, n, ls) }
            if n.isEmpty { if !blank { add(ls); blank = true }; continue }      // 跟 Logic 一樣，只留一個空插槽
            let b = Check("bypass"); ua.subscribe("\(s)/Power") { b.state = flag($0) ? .off : .on }; b.tap = { ua.set("\(s)/Power", $0 ? "false" : "true") }
            let o = Push(short, "open", "打開 \(short) 的旋鈕"); o.tap = { [name] in openPlugin(s, name, short) }; add(Box(short, [b, o, ls]))
        }
        if focus >= 0, slotsAt + focus < arrangedSubviews.count { let v = arrangedSubviews[slotsAt + focus]; window?.makeFirstResponder(v is Push ? v : (v as? Box)?.arrangedSubviews.last) }
    }
    func choose(_ s: String, _ now: String, _ v: NSView) {
        let m = NSMenu(); m.addItem(Pick("No Plug-in", on: now.isEmpty) { windows[s]?.close(); ua.set("\(s)/EffectName", "") }); m.addItem(Pick("Channel EQ", on: now == eqPlug) { putPlugin(s, eqPlug) }); m.addItem(.separator())
        for (c, l) in catalog { let i = NSMenuItem(title: c, action: nil, keyEquivalent: ""), sub = NSMenu(); for n in l where n != eqPlug { sub.addItem(Pick(plugName(n), on: n == now) { putPlugin(s, n) }) }; i.submenu = sub; m.addItem(i) }
        popUp(m, v)
    }
}

let testing = ProcessInfo.processInfo.environment["MIXER_TEST"] != nil

// ---- 混音設定：整份存檔、叫回來 ----
// 真正做事的是 App 裡面的 mix（Perl），這裡只負責選單和問話
let mixDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Apollo Mixer"), mixLast = "叫回之前的設定"
func mixNames() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: mixDir.path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)).precomposedStringWithCanonicalMapping }.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
func runMix(_ a: [String], _ done: @escaping (String) -> Void) {
    let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/perl"); p.arguments = [(Bundle.main.resourcePath ?? "") + "/mix"] + a; p.standardOutput = o; p.standardError = FileHandle.nullDevice
    DispatchQueue.global().async { var t = "混音設定的程式打不開。"; if (try? p.run()) != nil { let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); t = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? t }; DispatchQueue.main.async { done(t) } }
}
func askName() -> String? {
    let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); a.messageText = "這份混音設定叫什麼名字？"; f.setAccessibilityLabel("名稱"); a.accessoryView = f; a.addButton(withTitle: "存"); a.addButton(withTitle: "取消"); a.window.initialFirstResponder = f
    let ok = a.runModal() == .alertFirstButtonReturn, n = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines); return ok && !n.isEmpty ? n : nil
}
final class MixBar: NSStackView {
    let b = Push("混音設定", "混音設定", "把整個混音器的設定存起來，或叫回存過的"), t = NSTextField(labelWithString: ""); var changed: () -> Void = {}
    convenience init(_ done: @escaping () -> Void) { self.init(views: []); changed = done; spacing = 8; addArrangedSubview(b); addArrangedSubview(t); b.tap = { [weak self] in guard let s = self else { return }; popUp(s.menu(), s.b) } }
    func say(_ x: String) { t.stringValue = x; announce(x) }
    func go(_ a: [String], _ wait: String) { b.isEnabled = false; say(wait); runMix(a) { [weak self] r in guard let s = self else { return }; s.b.isEnabled = true; s.say(r); if a[0] == "load" { s.changed() } } }
    func menu() -> NSMenu {
        let m = NSMenu(), names = mixNames()
        m.addItem(Pick("存成新的…") { [weak self] in guard let n = askName(), !names.contains(n) || sure("已經有「\(n)」，要蓋過去嗎？") else { return }; self?.go(["save", n], "存檔中") })
        if !names.isEmpty { m.addItem(.separator()) }
        for n in names {
            let i = NSMenuItem(title: n, action: nil, keyEquivalent: ""), k = NSMenu(); i.submenu = k; m.addItem(i)
            k.addItem(Pick("叫回來") { [weak self] in if sure("要換成「\(n)」嗎？現在的設定會先自動存一份。") { let p = phantomIn(n); self?.go(["load", n] + (!p.isEmpty && sure("這份設定要打開 \(p.joined(separator: "、")) 的 48V。現在接在上面的是電容式麥克風嗎？不確定就按取消，其他設定照樣會換。") ? ["48v"] : []), "換設定中") } })
            if n != mixLast { k.addItem(Pick("用現在的設定蓋過去") { [weak self] in if sure("要用現在的設定蓋過「\(n)」嗎？") { self?.go(["save", n], "存檔中") } }) }
            k.addItem(Pick("刪掉") { [weak self] in if sure("要刪掉「\(n)」嗎？刪掉就救不回來。") { self?.go(["delete", n], "刪除中") } })
        }
        return m
    }
}
// 存檔裡開著、現在關著的 48V 是哪幾個通道
func phantomIn(_ n: String) -> [String] {
    guard let d = try? Data(contentsOf: mixDir.appendingPathComponent(n + ".json")), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let s = j["set"] as? [String: Any] else { return [] }
    return s.filter { $0.key.hasSuffix("|48V") && flag($0.value) }.map { String($0.key.dropLast(4)) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.filter { !flag(ua.props($0)["48V"]?["value"]) }.map { (ua.props($0.components(separatedBy: "/preamps")[0])["Name"]?["value"] as? String ?? $0).cap }
}

// ---- 主視窗 ----
final class App: NSObject, NSApplicationDelegate {
    var win: NSWindow!; var links: [String: Bool] = [:]; let row = NSStackView(); var dev = ""; let modes = NSSegmentedControl(labels: ["Tracks", "All", "Console"], trackingMode: .selectOne, target: nil, action: nil)
    func applicationDidFinishLaunching(_ n: Notification) {
        guard let e = Engine() else { return fail("UAD 混音器沒有開。請確認 Apollo 有接上電源和連接線。") }
        ua = e; ua.lost = { [weak self] in self?.fail("跟 Apollo 的連線斷了。") }
        guard let d = ua.kids("/devices").first(where: { flag(ua.props($0)["DeviceOnline"]?["value"]) }) else { return fail("找不到 Apollo。") }
        dev = d; loadCatalog()
        for p in ua.kids("\(d)/inputs") { ua.subscribe("\(p)/Stereo") { [weak self] v in guard let s = self else { return }; if let o = s.links[p], o != flag(v) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if s.modes.selectedSegment < 2 { s.fill() } } }; s.links[p] = flag(v) } }      // 在 Console 接成一對或拆開，這裡跟著改
         let title = ua.props(d)["DeviceName"]?["value"] as? String ?? "Apollo"
        row.orientation = .horizontal; row.alignment = .top; row.spacing = 1; row.setAccessibilityElement(true); row.setAccessibilityRole(.layoutArea); row.setAccessibilityLabel("Mixer"); row.translatesAutoresizingMaskIntoConstraints = false
        modes.selectedSegment = testing ? 0 : min(2, UserDefaults.standard.integer(forKey: "page")); modes.target = self; modes.action = #selector(fill); modes.setAccessibilityLabel("顯示的通道")
        let sc = NSScrollView(); sc.hasHorizontalScroller = true; sc.hasVerticalScroller = true; let flip = Flip(); flip.translatesAutoresizingMaskIntoConstraints = false; flip.addSubview(row); sc.documentView = flip
        NSLayoutConstraint.activate([row.topAnchor.constraint(equalTo: flip.topAnchor), row.leadingAnchor.constraint(equalTo: flip.leadingAnchor), row.trailingAnchor.constraint(equalTo: flip.trailingAnchor), row.bottomAnchor.constraint(equalTo: flip.bottomAnchor)])
        let ins = ua.kids("\(dev)/inputs").filter { (ua.props($0)["Name"]?["value"] as? String ?? "").hasPrefix("ANALOG") }
        let rec = recSwitch(ins, "所有類比輸入：on 是把 UAD 效果錄進錄音軟體，off 是錄乾聲。"); let mix = MixBar { [weak self] in self?.fill() }; let head = NSStackView(views: [rec, modes, mix]); head.spacing = 12
        let all = NSStackView(views: [head, sc]); all.orientation = .vertical; all.alignment = .leading; all.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 0, right: 0)
        sc.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -8).isActive = true
        win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 860), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false); win.title = "\(title) - Mixer"; win.contentView = all; win.center(); fill(); win.initialFirstResponder = rec; if testing { win.orderBack(nil) } else { win.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    }
    @objc func fill() {
        if !testing { UserDefaults.standard.set(modes.selectedSegment, forKey: "page") }; row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if modes.selectedSegment == 2 { conPage(dev).forEach { row.addArrangedSubview($0) }; return }
        for (k, aux) in [("inputs", false), ("auxs", true)] { for p in ua.kids("\(dev)/\(k)") {
            let q = ua.props(p), n = q["Name"]?["value"] as? String ?? ""; if !flag(q["Active"]?["value"]) || !flag(q["EnabledByUser"]?["value"]) || n.hasPrefix("N/A") { continue }
            if modes.selectedSegment == 0 && !aux && !n.hasPrefix("ANALOG") { continue }
            row.addArrangedSubview(Strip(p, q, aux: aux)) } }
    }
    func fail(_ t: String) { let a = NSAlert(); a.messageText = t; a.runModal(); NSApp.terminate(nil) }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}
final class Flip: NSView { override var isFlipped: Bool { true } }
let app = NSApplication.shared, del = App(); app.delegate = del; app.setActivationPolicy(.regular)
let bar = NSMenu(), a1 = NSMenuItem(), m1 = NSMenu(), a2 = NSMenuItem(), m2 = NSMenu(title: "視窗"); bar.addItem(a1); bar.addItem(a2); a1.submenu = m1; a2.submenu = m2
m1.addItem(withTitle: "結束 Apollo 混音器", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); m2.addItem(withTitle: "關閉視窗", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"); app.mainMenu = bar; app.windowsMenu = m2; app.run()
