import AppKit
// Apollo Mixer: lays out the channels of a Universal Audio Apollo as strips that work with VoiceOver.
// Each channel strip from top to bottom: name, 48V, mute, solo, volume fader, peak level, pan, input, output, send, audio plug-in.

// ---- Connection to the UA Mixer Engine ----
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
    // Ignore reports for a value that was just changed: when a key is pressed repeatedly, the report for the previous press arrives late and would overwrite the new value. Check again after 0.3 seconds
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
    // Wait until a value differs from what it was, at most t seconds
    func change(_ p: String, from old: String, within t: Double) -> Bool {
        let end = Date(timeIntervalSinceNow: t); cond.lock(); defer { cond.unlock() }
        while (vals["\(p)/value"] as? String ?? "") == old { if !cond.wait(until: end) { return false } }
        return true
    }
}
var ua: Engine!
func dbText(_ v: Double) -> String { v <= -143 ? "-∞ dB" : String(format: "%.1f dB", v == 0 ? 0 : v) }

// ---- Controls ----
// Faders and knobs. VoiceOver reads text, adjusting goes through step; Shift with the arrow keys is fine adjustment.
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
// A switch. Reads on and off, like Logic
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
// A named group of controls, like a slot in Logic
final class Box: NSStackView {
    convenience init(_ name: String, _ v: [NSView]) { self.init(views: v); orientation = .vertical; alignment = .leading; spacing = 3; edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 0); setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel(name) }
}
func num(_ a: Any?) -> Double { (a as? NSNumber)?.doubleValue ?? 0 }
func flag(_ a: Any?) -> Bool { (a as? NSNumber)?.boolValue ?? false }

// Whether recording software gets the sound after the effects (on) or before (off). Console calls these UAD REC and UAD MON
func recSwitch(_ inputs: [String], _ h: String) -> Switch {
    let s = Switch("UAD REC", h); var dry = Set(inputs)
    for p in inputs { ua.subscribe("\(p)/RecordPreEffects") { if flag($0) { dry.insert(p) } else { dry.remove(p) }; s.show(dry.isEmpty) } }
    s.tap = { on in for p in inputs { ua.set("\(p)/RecordPreEffects", on ? "false" : "true") } }; return s
}
// A dB fader from -144 to the top. Below -60 it goes straight to -∞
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
// A mistake here can damage equipment. So it sits right below the channel name, the name itself says on or off, and if it cannot be read it says so instead of claiming off.
// A stereo pair has one 48V on each side. If either is on, it says on; switching always does both.
func phantoms(_ p: String, _ stereo: Bool) -> [String] {
    var c = [p]; if stereo, let i = p.lastIndex(of: "/"), let n = Int(p[p.index(after: i)...]) { c.append("\(p[...i])\(n + 1)") }
    let analog = ["Mic", "Line"].contains(ua.props(p)["IOType"]?["value"] as? String ?? "")      // ADAT has this entry too, but marks it unavailable when no preamp is attached; leave it out then
    return c.compactMap { ua.kids("\($0)/preamps").first }.filter { guard let q = ua.props($0)["48V"] else { return false }; return analog || q["enabled"].map(flag) ?? true }.map { "\($0)/48V" }
}
func phantomRead(_ l: [String]) -> Bool? { let v = l.map { ua.props(String($0.dropLast(4)))["48V"]?["value"] as? NSNumber }; return v.contains { $0?.boolValue == true } ? true : v.contains { $0 == nil } ? nil : false }
final class Phantom {
    let sw = Switch("48V", "48V phantom power. Only condenser microphones need it. It asks before switching on."), name: String, list: [String]; var said: (String) -> Void = { _ in }
    private var on: [String: Bool] = [:], now: Bool?, mine = Date.distantPast
    init(_ n: String, _ l: [String]) {
        name = n; list = l; now = phantomRead(l)
        for x in l { ua.subscribe(x) { [weak self] v in self?.on[x] = flag(v); self?.update() } }
        sw.tap = { [weak self] in self?.turn($0) }
    }
    var text: String { now.map { $0 ? "48V on" : "48V off" } ?? "48V unknown" }
    func draw() { sw.show(now ?? false); sw.bezelColor = now == true ? .systemRed : nil; said(text) }
    private func update() {
        guard on.count == list.count || on.values.contains(true) else { return }; let v = on.values.contains(true); if v == now { return draw() }
        now = v; draw(); if Date().timeIntervalSince(mine) > 1.5 { announce("\(name), \(text)") }      // it was changed in the UAD Console or elsewhere: say so at once
    }
    private func turn(_ v: Bool) {
        if v && !sure("Switch on 48V for \(name)? Only condenser microphones need it. It can damage ribbon microphones, or equipment whose output is connected here.") { return draw() }
        mine = Date(); list.forEach { ua.set($0, v ? "true" : "false") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [self] in let r = phantomRead(list); if r != v { now = r; draw(); announce("That did not work. \(name), \(text)") } }      // read it back to be sure
    }
}

// ---- Effect window: one slider per knob, with the names and values UAD gives ----
// The digital EQ. The sound is UAD Cambridge; names and order follow the Logic Channel EQ.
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
        let s = Slide(n, "\(n). Adjust up and down, Shift with the arrow keys for fine steps."), say = { (t: String) in isEQ ? eqText(n, t) : t }, top = isEQ && n.hasSuffix("Slope") ? 0.3 : 1
        s.text = say(q["StringValue"]?["value"] as? String ?? ""); var x = num(q["NormalizedValue"]?["value"]); s.norm = x; let stepped = q["StepValue"] != nil
        ua.subscribe(sv) { if let t = $0 as? String { s.text = say(t) } }; ua.subscribe(nv) { x = num($0); s.norm = x }
        s.step = { d, fine in      // Keep going until the spoken value really changes, so no key press is wasted
            let old = ua.value(sv) as? String ?? s.text; for _ in 0..<20 { let y = min(top, max(0, x + Double(d) * (stepped ? 0.05 : fine ? 0.002 : 0.01))); if y == x { break }; x = y; ua.set(nv, String(format: "%.4f", x)); if ua.change(sv, from: old, within: 0.08) { break } }
            if let t = ua.value(sv) as? String { s.text = say(t) }; s.norm = x
        }
        s.drag = { y in x = min(top, y); ua.set(nv, String(format: "%.4f", x)) }; rows.append(s)
    }
    let st = NSStackView(views: rows); st.orientation = .vertical; st.alignment = .leading; st.spacing = 6; st.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    for r in rows where r is Slide { r.widthAnchor.constraint(equalToConstant: 340).isActive = true }
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 364, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.title = "\(strip): \(name)"; w.contentView = st; w.center(); windows[slot] = w; if testing { w.orderBack(nil) } else { w.makeKeyAndOrderFront(nil) }
    ua.subscribe("\(slot)/EffectName") { [weak w] in if let v = w, v.isVisible, plugName($0 as? String ?? "") != name { v.close() } }      // The slot now holds something else, so the knobs in the old window are wrong
    if rows.count > 1 { w.makeFirstResponder(rows[1]) }
}
// Only authorized effects, by category
var catalog: [(String, [String])] = []
func loadCatalog() {
    var m: [String: [String]] = [:]
    for p in ua.kids("/plugins") { let q = ua.props(p); guard flag(q["Authorized"]?["value"]), let n = q["Name"]?["value"] as? String else { continue }; for c in (q["Categories"]?["value"] as? String ?? "Other").split(separator: ",") { m[String(c), default: []].append(n) } }
    catalog = m.keys.sorted().map { ($0, m[$0]!.sorted()) }
}

// ---- Console settings ----
// The engine reports the type, range and choices of every setting. Switches, menus and sliders are built from that, so other Apollo models work too. Names are the ones Console uses.
let conNames: [String: String] = ["MaxDelayComp": "Input Delay Compensation", "TOSLink": "Digital Input", "TOSLinkOutput": "Digital Output", "DimAttenuation": "Dim Level", "FuncSwitchMode": "FCN Switch", "AltMonSelection": "Alt Monitor Selection", "CueBusCount": "Cue Bus Count", "Enable24dBMode": "+24 dBu Mode", "InputJackSensingDisabled": "Disable Input Jack Sensing", "CRMonitorLevel": "Monitor Level", "MixToMono": "Mono", "MixInSource": "Source", "DimOn": "Dim", "MirrorsToDigital": "Mirror To Digital", "OutputDestination": "Output", "HiZ": "Hi-Z", "IOType": "Input Type", "Stereo": "Stereo Link", "SoloSafe": "Solo Safe", "PostFaderOverride": "Send Position Override", "RecordPreEffects": "Record Dry (UAD MON)", "SendPostFader": "Send Post Fader", "HP1SendPostFader": "HP 1 Sends Post Fader", "HP2SendPostFader": "HP 2 Sends Post Fader", "HP3SendPostFader": "HP 3 Sends Post Fader", "HP4SendPostFader": "HP 4 Sends Post Fader", "IOMapPreset": "I/O Matrix Preset", "AltMonTrim": "Alt Trim", "AltMonEnabled": "Use As Alt Monitor", "TotalDSPLoad": "DSP", "TotalPGMLoad": "PGM", "TotalMEMLoad": "MEM", "Pan2": "Pan Right", "TalkbackMicSelect": "Talkback Mic", "Pad": "Pad"]
// The engine gives only numbers for these
let conChoices: [String: [(String, String)]] = ["AltMonSelection": [("0", "Main"), ("1", "Alt 1"), ("2", "Alt 2")], "PostFaderOverride": [("-1", "Follow HP / Cue setting"), ("0", "Pre Fader"), ("1", "Post Fader")]]
let dims: [Double] = [9, 17, 26, 34, 43, 51, 60]      // The only Dim levels the engine accepts
extension String { var cap: String { capitalized.replacingOccurrences(of: "Hp", with: "HP").replacingOccurrences(of: "Adat", with: "ADAT").replacingOccurrences(of: "S/Pdif", with: "S/PDIF") } }
// Used inside the engine, or reported as changeable but not accepted
let conHide: Set<String> = ["Type", "Name", "StereoName", "ID", "Active", "DeviceName", "DeviceHwID", "DeviceTypeID", "DeviceOnline", "MultiUnitOrder", "AppCommand", "MixerState", "MeterPulse", "Dirty", "UndoRedo", "UndoRecording", "SerialNumber", "ProtocolVersion", "Progress", "OverridingApp", "PTMode", "PrimedSnapshot", "ModifiedSessions", "IOMapPresetDirty", "IOMapUsingDefault", "ClockLocked", "AudioStreaming", "DeviceConnectionMode", "DefaultSpans", "ActiveSpans", "DSPSpanning", "AnalogBoardID", "SelectedOnFront", "PreampInputKnobSteps", "PreampGainCustomDisplayText", "CustomIntegratedPreampInputMeter", "AdatDeviceUid", "ControlsMode", "ChannelHidden", "PGADisabledInLineMode", "RemoteSolo", "TalkbackMaster", "ChannelIndex", "SurroundStereoFoldDown", "DanteDeviceLatency", "DelayCompGroup", "Isolate", "TalkbackInPhysicalCR"]
func conLabel(_ k: String) -> String { conNames[k] ?? k.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression) }
func conShown(_ k: String, _ m: [String: Any]) -> Bool {
    if ["TotalDSPLoad", "TotalPGMLoad", "TotalMEMLoad", "Version"].contains(k) { return true }
    if conHide.contains(k) || flag(m["readonly"]) || k.hasSuffix("Tapered") || k.hasSuffix("ListChanged") || k.hasPrefix("TotalDriver") || k.hasPrefix("Max") && k != "MaxDelayComp" || k.hasPrefix("LLMDisk") || k.hasPrefix("FirstMADI") { return false }
    if m["type"] as? String == "string" { return !(m["values"] as? [Any] ?? []).isEmpty }; return true
}
func conAsk(_ path: String, _ k: String) -> String? {
    switch k {
    case "SampleRate": return "Change the sample rate? Programs using the Apollo will lose sound for a moment. Do not do this while live or recording."
    case "ClockSource": return "Change the clock source? Without an external clock connected there will be no sound."
    case "Mute", "MixInSource": return ua.props(path)["IOType"]?["value"] as? String == "Monitor" ? "This is the monitor output. VoiceOver may go silent as well. Continue?" : nil
    default: return nil
    }
}
func sure(_ q: String?) -> Bool { guard let q = q else { return true }; let a = NSAlert(); a.messageText = q; a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Continue"); return a.runModal() == .alertSecondButtonReturn }
func conRow(_ path: String, _ k: String, _ m: [String: Any]) -> NSView? {
    guard conShown(k, m) else { return nil }; let n = conLabel(k), full = "\(path)/\(k)".replacingOccurrences(of: "//", with: "/"), v = m["value"]
    if k.hasPrefix("Total") || k == "Version" { let t = Slide(n, "Usage, read only"); t.text = k == "Version" ? "\(v ?? "")" : String(format: "%.1f %%", num(v)); t.norm = num(v) / 100; ua.subscribe(full) { if k != "Version" { t.text = String(format: "%.1f %%", num($0)); t.norm = num($0) / 100 } }; return t }
    if m["type"] as? String == "bool" {
        let s = Switch(n, ""); s.show(flag(v)); s.isEnabled = m["enabled"].map(flag) ?? true; ua.subscribe(full) { s.show(flag($0)) }
        s.tap = { on in if !sure(on || k == "Mute" ? conAsk(path, k) : nil) { s.show(!on); return }; ua.set(full, on ? "true" : "false") }; return s
    }
    if let list = m["values"] as? [Any] ?? conChoices[k]?.map({ ["value": $0.0, "string": $0.1] as [String: Any] }), !list.isEmpty {
        let p = Push("", n, "Choose one"), text = { (x: Any?) -> String in for i in list { if let d = i as? [String: Any], "\(d["value"] ?? "")" == "\(x ?? "")" { return d["string"] as? String ?? "\(d["value"] ?? "")" } }; return "\(x ?? "")" }
        let show = { (x: Any?) in let t = text(x); p.title = t.isEmpty ? "—" : t; p.setAccessibilityLabel(t.isEmpty ? n : "\(n), \(t)") }; show(v); ua.subscribe(full) { show($0) }
        p.tap = { [weak p] in guard let p = p else { return }; let menu = NSMenu(), now = ua.props(path)[k]?["value"]
            func fill(_ m: NSMenu, _ l: [Any], _ pre: String) { for i in l {
                let d = i as? [String: Any], val = "\(d?["value"] ?? i)", name = d?["string"] as? String ?? val
                if let c = d?["children"] as? [Any] { let f = NSMenuItem(title: name, action: nil, keyEquivalent: ""), s = NSMenu(); fill(s, c, "\(pre)\(val)/"); f.submenu = s; m.addItem(f); continue }
                let it = Pick(name, on: "\(now ?? "")" == val) { if sure(conAsk(path, k)) { ua.set(full, pre + val) } }; if let e = d?["enabled"], !flag(e) { it.action = nil }; m.addItem(it) } }
            fill(menu, ua.props(path)[k]?["values"] as? [Any] ?? list, ""); popUp(menu, p) }
        return p
    }
    let lo = num(m["min"]), hi = num(m["max"]); guard hi > lo else { return nil }; let s = Slide(n, "\(n). Adjust up and down, Shift with the arrow keys for fine steps.")
    if lo <= -144 { dbSlide(s, full, max: hi); s.text = dbText(num(v)); return s }
    let float = m["type"] as? String == "float", db = float && (hi - lo > 5) && k != "Tempo" && k != "BassMgrXOverFreq" || k == "DimAttenuation", pan = float && lo == -1 && hi == 1; var x = num(v)
    let show = { s.text = pan ? (x == 0 ? "0" : String(format: "%+d", Int((x * (x < 0 ? 64 : 63)).rounded()))) : db ? String(format: "%.1f dB", x) : k == "BassMgrXOverFreq" ? String(format: "%.0f Hz", x) : float ? String(format: "%.1f", x) : String(Int(x)); s.norm = (x - lo) / (hi - lo) }
    show(); ua.subscribe(full) { x = num($0); show() }; let put = { ua.set(full, float ? String(format: "%.4f", x) : String(Int(x.rounded()))); show() }
    s.step = { d, fine in if k == "DimAttenuation" { x = d > 0 ? dims.first { $0 > x } ?? 60 : dims.last { $0 < x } ?? 9; put(); return }; x = min(hi, max(lo, x + Double(d) * (pan ? (fine ? 1 : 4) / 64 : float && fine ? 0.1 : 1))); put() }; s.drag = { x = lo + $0 * (hi - lo); if !float { x = x.rounded() }; put() }; return s
}
func conRows(_ path: String, skip: Set<String> = []) -> [NSView] {
    let q = ua.props(path); return q.keys.filter { !skip.contains($0) }.sorted { conLabel($0) < conLabel($1) }.compactMap { conRow(path, $0, q[$0]!) }
}
// One group of settings, navigated like a channel strip
func conStrip(_ name: String, _ v: [NSView]) -> NSView {
    let t = NSTextField(labelWithString: name); t.font = .boldSystemFont(ofSize: 13); let s = NSStackView(views: [t] + v); s.orientation = .vertical; s.alignment = .leading; s.spacing = 5; s.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
    s.setHuggingPriority(.required, for: .vertical); s.setAccessibilityElement(true); s.setAccessibilityRole(.layoutItem); s.setAccessibilityLabel(name); for r in v where r is Slide { r.widthAnchor.constraint(equalToConstant: 230).isActive = true }; return s
}
func conPage(_ dev: String) -> [NSView] {
    let undo = Push("Undo", "Undo", "Undo the last action in UAD"); undo.tap = { conUndo("undo") }; let redo = Push("Redo", "Redo", "Redo"); redo.tap = { conUndo("redo") }
    let surround: Set<String> = ["SurroundTrimLevel", "SurroundSolo", "SurroundMute", "SurroundOutputEnabled", "StereoSubOutputEnabled", "BassMgrHPOn", "BassMgrLPOn", "BassMgrXOverFreq", "DigitalMirrorPreGainAndMute"], sm = ua.props(dev)["SurroundMonitorMode"]?["value"] as? String ?? "STEREO"
    var out = [conStrip("System", conRows("/") + [undo, redo]), conStrip("Hardware", conRows(dev, skip: ["Enable24dBMode"]))]
    for o in ua.kids("\(dev)/outputs") {
        let q = ua.props(o), n = (q["Name"]?["value"] as? String ?? "").cap, type = q["IOType"]?["value"] as? String ?? ""; let v = conRows(o, skip: (sm == "STEREO" ? surround : []).union(["IOType"] + (["Monitor", "Cue", "Headphone"].contains(type) ? ["Stereo"] : [])))
        if v.isEmpty || type.hasPrefix("Monitor R") && sm == "STEREO" || type == "Cue" && !flag(q["Active"]?["value"]) { continue }; out.append(conStrip(["Monitor", "Headphone"].contains(type) ? n : type == "Cue" ? (n.hasPrefix("Cue") ? n : "\(n) cue") : "\(n) output", v))
    }
    return out
}
func conUndo(_ t: String) { if let l = ua.props("/")["UndoRedo"]?["values"] as? [[String: Any]], let i = l.last(where: { $0["type"] as? String == t && flag($0["enabled"]) }) ?? nil { ua.set("/UndoRedo", "\(i["value"]!)") } else { NSSound.beep() } }
// Settings that are not on the channel strip
func openSetup(_ path: String, _ name: String) {
    let key = path + "#setup"; if let w = windows[key] { w.makeKeyAndOrderFront(nil); return }
    var v = conRows(path, skip: ["Mute", "Solo", "FaderLevel", "Pan", "RecordPreEffects"]); if let p = ua.kids("\(path)/preamps").first { v += conRows(p, skip: ["Gain", "48V", "LowCut", "Pad", "Phase"]) }
    for s in ua.kids("\(path)/sends") { let q = ua.props(s), id = q["ID"]?["value"] as? String ?? "", aux = id.hasPrefix("aux"); if q["Pan"]?["value"] == nil && aux { continue }; let b = conRows(s, skip: aux ? ["Gain", "Bypass"] : []); if !b.isEmpty { v.append(Box("\((q["Name"]?["value"] as? String ?? id).cap) send", b)) } }
    let st = NSStackView(views: v); st.orientation = .vertical; st.alignment = .leading; st.spacing = 6; st.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12); var all = v; for b in v { if let x = b as? Box { all += x.arrangedSubviews } }; for r in all where r is Slide { r.widthAnchor.constraint(equalToConstant: 320).isActive = true }
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 364, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.title = "\(name): setup"; w.contentView = st; w.center(); windows[key] = w; if testing { w.orderBack(nil) } else { w.makeKeyAndOrderFront(nil) }; if let f = v.first { w.makeFirstResponder(f) }
}

// ---- Channel strip ----
final class Strip: NSStackView {
    let path: String; let name: String; var peak = -144.0; let isAux: Bool; private var slotsAt = 0, phantom: Phantom?
    required init?(coder: NSCoder) { nil }
    init(_ p: String, _ q: [String: [String: Any]], aux: Bool) {
        path = p; isAux = aux; let raw = q[flag(q["Stereo"]?["value"]) ? "StereoName" : "Name"]?["value"] as? String ?? ""; name = raw.cap; super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 5; edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8); setHuggingPriority(.required, for: .vertical)
        setAccessibilityElement(true); setAccessibilityRole(.layoutItem); setAccessibilityLabel(name); setAccessibilityHelp("\(name) channel strip")
        let nm = NSTextField(labelWithString: name); nm.font = .boldSystemFont(ofSize: 13); nm.setAccessibilityLabel("name"); add(nm)
        let ph = phantoms(p, flag(q["Stereo"]?["value"])); if !ph.isEmpty { let k = Phantom(name, ph); phantom = k; k.said = { [weak self, name] in self?.setAccessibilityLabel("\(name), \($0)"); nm.stringValue = "\(name)   \($0)" }; k.draw(); add(k.sw) }
        let mute = Switch("mute", aux ? "Mute this AUX" : "Mute this channel"); boolSwitch(mute, "\(p)/Mute"); add(mute)
        if q["Solo"] != nil { let s = Switch("solo", "Solo"); boolSwitch(s, "\(p)/Solo"); add(s) }
        if q["RecordPreEffects"] != nil { add(recSwitch([p], "Whether recordings of this channel include the UAD effects")) }
        let f = Slide("volume fader", "Volume fader. 1 dB per step, 0.1 dB with Shift and the arrow keys."), top = num(q["FaderLevel"]?["max"]); dbSlide(f, "\(p)/FaderLevel", max: top == 0 ? 12 : top); add(f)
        let lv = NSTextField(string: ""); lv.setAccessibilityLabel("volume fader level"); lv.setAccessibilityHelp("Type a level in dB and press Return"); lv.target = self; lv.action = #selector(typed(_:)); ua.subscribe("\(p)/FaderLevel") { if lv.currentEditor() == nil { lv.stringValue = dbText(num($0)) } }; add(lv)
        let pk = Push("-∞ dB", "peak level meter", "Peak level. Press to start over."); pk.tap = { [weak self] in self?.peak = -144; pk.title = "-∞ dB"; pk.setAccessibilityValue("signal clipping off") }; pk.setAccessibilityValue("signal clipping off")
        ua.subscribe("\(p)/meters/0/MeterPeakLevel") { [weak self] in guard let s = self else { return }; let v = num($0); if v > s.peak { s.peak = v; pk.title = v <= -77 ? "-∞ dB" : String(format: "%.1f dB", v); pk.setAccessibilityLabel("peak level meter, \(pk.title)"); if v >= -0.1 { pk.setAccessibilityValue("signal clipping on") } } }; add(pk)
        if q["Pan"] != nil {
            let s = Slide("pan", "Pan, -64 to +63"); var x = 0.0; let show = { s.text = x == 0 ? "0" : String(format: "%+d", Int((x * (x < 0 ? 64 : 63)).rounded())); s.norm = (x + 1) / 2 }
            ua.subscribe("\(p)/Pan") { x = num($0); show() }; s.step = { d, fine in x = min(1, max(-1, ((x * 64).rounded() + Double(d) * (fine ? 1 : 4)) / 64)); ua.set("\(p)/Pan", String(format: "%.4f", x)); show() }; s.drag = { x = $0 * 2 - 1; ua.set("\(p)/Pan", String(format: "%.4f", x)); show() }; add(s)
        }
        if let pre = ua.kids("\(p)/preamps").first {
            let r = ua.props(pre); let g = Slide("input gain", "Microphone preamp gain"); let lo = num(r["Gain"]?["min"]), hi = num(r["Gain"]?["max"]); var x = lo
            let show = { g.text = String(format: "%.0f dB", x); g.norm = (x - lo) / max(1, hi - lo) }; ua.subscribe("\(pre)/Gain") { x = num($0); show() }
            g.step = { d, _ in x = min(hi, max(lo, x + Double(d))); ua.set("\(pre)/Gain", String(format: "%.0f", x)); show() }; g.drag = { x = (lo + $0 * (hi - lo)).rounded(); ua.set("\(pre)/Gain", String(format: "%.0f", x)); show() }
            var v: [NSView] = [g]
            for (k, t) in [("LowCut", "low cut"), ("Pad", "pad"), ("Phase", "phase invert")] where r[k] != nil { let s = Switch(t, t); boolSwitch(s, "\(pre)/\(k)"); v.append(s) }
            let b = Box("input", v); add(b); g.widthAnchor.constraint(equalToConstant: 186).isActive = true
        }
        for s in ua.kids("\(p)/sends") {
            let r = ua.props(s); guard let id = r["ID"]?["value"] as? String, id.hasPrefix("aux") else { continue }; let t = (r["Name"]?["value"] as? String ?? id).cap
            let b = Check("bypass"); ua.subscribe("\(s)/Bypass") { b.state = flag($0) ? .on : .off }; b.tap = { ua.set("\(s)/Bypass", $0 ? "true" : "false") }; add(Box(t, [b]))
            let k = Slide("send knob", "Amount sent to \(t)"); dbSlide(k, "\(s)/Gain", max: 12); add(k)
        }
        let more = Push("setup", "setup", "More settings for this channel: input type, stereo, output, cue sends"); more.tap = { [name] in openSetup(p, name) }; add(more)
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
            let n = (ua.props(s)["EffectName"]?["value"] as? String ?? ""), short = plugName(n); let ls = Push(n.isEmpty ? "+" : "list", n.isEmpty ? "audio plug-in" : "list", "Choose an effect"); ls.tap = { [weak self] in self?.choose(s, n, ls) }
            if n.isEmpty { if !blank { add(ls); blank = true }; continue }      // Only one empty slot is shown, like Logic
            let b = Check("bypass"); ua.subscribe("\(s)/Power") { b.state = flag($0) ? .off : .on }; b.tap = { ua.set("\(s)/Power", $0 ? "false" : "true") }
            let o = Push(short, "open", "Open the knobs of \(short)"); o.tap = { [name] in openPlugin(s, name, short) }; add(Box(short, [b, o, ls]))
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

// ---- Mixer settings: save everything, load it later ----
// The work is done by mix (Perl) inside the app; this part is only the menu and the questions
let mixDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Apollo Mixer"), mixLast = "Before last load"
func mixNames() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: mixDir.path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)).precomposedStringWithCanonicalMapping }.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
func runMix(_ a: [String], _ done: @escaping (String) -> Void) {
    let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/perl"); p.arguments = [(Bundle.main.resourcePath ?? "") + "/mix"] + a; p.standardOutput = o; p.standardError = FileHandle.nullDevice
    DispatchQueue.global().async { var t = "The settings program could not be started."; if (try? p.run()) != nil { let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); t = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? t }; DispatchQueue.main.async { done(t) } }
}
func askName() -> String? {
    let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); a.messageText = "What should these mixer settings be called?"; f.setAccessibilityLabel("Name"); a.accessoryView = f; a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel"); a.window.initialFirstResponder = f
    let ok = a.runModal() == .alertFirstButtonReturn, n = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines); return ok && !n.isEmpty ? n : nil
}
final class MixBar: NSStackView {
    let b = Push("Mixer settings", "Mixer settings", "Save the settings of the whole mixer, or load saved ones"), t = NSTextField(labelWithString: ""); var changed: () -> Void = {}
    convenience init(_ done: @escaping () -> Void) { self.init(views: []); changed = done; spacing = 8; addArrangedSubview(b); addArrangedSubview(t); b.tap = { [weak self] in guard let s = self else { return }; popUp(s.menu(), s.b) } }
    func say(_ x: String) { t.stringValue = x; announce(x) }
    func go(_ a: [String], _ wait: String) { b.isEnabled = false; say(wait); runMix(a) { [weak self] r in guard let s = self else { return }; s.b.isEnabled = true; s.say(r); if a[0] == "load" { s.changed() } } }
    func menu() -> NSMenu {
        let m = NSMenu(), names = mixNames()
        m.addItem(Pick("Save As…") { [weak self] in guard let n = askName(), !names.contains(n) || sure("“\(n)” already exists. Replace it?") else { return }; self?.go(["save", n], "Saving") })
        if !names.isEmpty { m.addItem(.separator()) }
        for n in names {
            let i = NSMenuItem(title: n, action: nil, keyEquivalent: ""), k = NSMenu(); i.submenu = k; m.addItem(i)
            k.addItem(Pick("Load") { [weak self] in if sure("Load “\(n)”? The current settings are saved first.") { let p = phantomIn(n); self?.go(["load", n] + (!p.isEmpty && sure("These settings switch on 48V for \(p.joined(separator: ", ")). Is a condenser microphone connected there now? If you are not sure, choose Cancel; everything else is still loaded.") ? ["48v"] : []), "Loading") } })
            if n != mixLast { k.addItem(Pick("Replace with current settings") { [weak self] in if sure("Replace “\(n)” with the current settings?") { self?.go(["save", n], "Saving") } }) }
            k.addItem(Pick("Delete") { [weak self] in if sure("Delete “\(n)”? This cannot be undone.") { self?.go(["delete", n], "Deleting") } })
        }
        return m
    }
}
// Channels whose 48V is on in the saved settings but off now
func phantomIn(_ n: String) -> [String] {
    guard let d = try? Data(contentsOf: mixDir.appendingPathComponent(n + ".json")), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let s = j["set"] as? [String: Any] else { return [] }
    return s.filter { $0.key.hasSuffix("|48V") && flag($0.value) }.map { String($0.key.dropLast(4)) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.filter { !flag(ua.props($0)["48V"]?["value"]) }.map { (ua.props($0.components(separatedBy: "/preamps")[0])["Name"]?["value"] as? String ?? $0).cap }
}

// ---- Main window ----
final class App: NSObject, NSApplicationDelegate {
    var win: NSWindow!; var links: [String: Bool] = [:]; let row = NSStackView(); var dev = ""; let modes = NSSegmentedControl(labels: ["Tracks", "All", "Console"], trackingMode: .selectOne, target: nil, action: nil)
    func applicationDidFinishLaunching(_ n: Notification) {
        guard let e = Engine() else { return fail("The UAD mixer is not running. Check that the Apollo has power and is connected.") }
        ua = e; ua.lost = { [weak self] in self?.fail("The connection to the Apollo was lost.") }
        guard let d = ua.kids("/devices").first(where: { flag(ua.props($0)["DeviceOnline"]?["value"]) }) else { return fail("Cannot find an Apollo.") }
        dev = d; loadCatalog()
        for p in ua.kids("\(d)/inputs") { ua.subscribe("\(p)/Stereo") { [weak self] v in guard let s = self else { return }; if let o = s.links[p], o != flag(v) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if s.modes.selectedSegment < 2 { s.fill() } } }; s.links[p] = flag(v) } }      // When channels are linked or unlinked in Console, follow here
         let title = ua.props(d)["DeviceName"]?["value"] as? String ?? "Apollo"
        row.orientation = .horizontal; row.alignment = .top; row.spacing = 1; row.setAccessibilityElement(true); row.setAccessibilityRole(.layoutArea); row.setAccessibilityLabel("Mixer"); row.translatesAutoresizingMaskIntoConstraints = false
        modes.selectedSegment = testing ? 0 : min(2, UserDefaults.standard.integer(forKey: "page")); modes.target = self; modes.action = #selector(fill); modes.setAccessibilityLabel("Channels to show")
        let sc = NSScrollView(); sc.hasHorizontalScroller = true; sc.hasVerticalScroller = true; let flip = Flip(); flip.translatesAutoresizingMaskIntoConstraints = false; flip.addSubview(row); sc.documentView = flip
        NSLayoutConstraint.activate([row.topAnchor.constraint(equalTo: flip.topAnchor), row.leadingAnchor.constraint(equalTo: flip.leadingAnchor), row.trailingAnchor.constraint(equalTo: flip.trailingAnchor), row.bottomAnchor.constraint(equalTo: flip.bottomAnchor)])
        let ins = ua.kids("\(dev)/inputs").filter { (ua.props($0)["Name"]?["value"] as? String ?? "").hasPrefix("ANALOG") }
        let rec = recSwitch(ins, "All analog inputs: on records with UAD effects, off records dry."); let mix = MixBar { [weak self] in self?.fill() }; let head = NSStackView(views: [rec, modes, mix]); head.spacing = 12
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
let bar = NSMenu(), a1 = NSMenuItem(), m1 = NSMenu(), a2 = NSMenuItem(), m2 = NSMenu(title: "Window"); bar.addItem(a1); bar.addItem(a2); a1.submenu = m1; a2.submenu = m2
m1.addItem(withTitle: "Quit Apollo Mixer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); m2.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"); app.mainMenu = bar; app.windowsMenu = m2; app.run()
