// SPDX-License-Identifier: GPL-2.0-only
import Cocoa
import SwiftUI
import IOKit

typealias Fields = [String:Any]
func registry(_ name:String) -> Fields {
    let service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching(name))
    guard service != 0 else { return [:] }
    defer { IOObjectRelease(service) }
    var info:Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service,&info,kCFAllocatorDefault,0)==KERN_SUCCESS else { return [:] }
    return info?.takeRetainedValue() as? Fields ?? [:]
}

// The driver runs these only while asked, and drops back by itself 15 seconds after the last request.
@discardableResult func requestAllSensors(_ on:Bool)->kern_return_t {
    let service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("RotomISH"))
    guard service != 0 else {return KERN_FAILURE}
    defer { IOObjectRelease(service) }
    return IORegistryEntrySetCFProperties(service,["AllSensors":on] as CFDictionary)
}

struct Snapshot {
    static let extras=["Hinge","Gyroscope","Compass","Gravity","Inclinometer","DeviceOrientation","CompassOrientation","RelativeOrientation"]
    let hub:Fields, hinge:Fields, sensor:Fields
    init(_ hub:Fields=registry("RotomISH"), _ hinge:Fields=registry("TabletSwitch"), _ sensor:Fields=registry(LightService.name)) {
        self.hub=hub; self.hinge=hinge; self.sensor=sensor
    }
    // RotomLight is in the registry, so macOS has a light sensor and runs the brightness itself.
    var systemLight:Bool { !sensor.isEmpty }
    var mode:String {
        guard hinge["StateValid"] as? Bool == true, let tablet=hinge["TabletMode"] as? Bool else {return "Unknown"}
        return tablet ? "Tablet":"Laptop"
    }
    var symbol:String { mode=="Tablet" ? "ipad.landscape" : mode=="Laptop" ? "laptopcomputer":"questionmark.circle" }
    func number(_ k:String)->Int { (hub[k] as? NSNumber)?.intValue ?? 0 }
    var axes:String {
        guard number("AccelSamples")>0, let data=hub["AccelXYZ"] as? Data, data.count==12 else {return "No readings"}
        return data.withUnsafeBytes { raw in
            [0,4,8].map {String(format:"%.3f",Double(raw.loadUnaligned(fromByteOffset:$0,as:Int32.self))/1_000_000)}.joined(separator:"   ")
        }
    }
    var light:String { number("LightSamples")>0 ? String(format:"%.3f lx",Double(number("LightRaw"))/1000) : "No readings" }
    // Little-endian Int32s, scaled. nil until the driver has counted a sample.
    func values(_ name:String,_ count:Int,_ scale:Double)->[Double]? {
        guard number(name+"Samples")>0, let data=hub[name] as? Data, data.count==4*count else {return nil}
        return data.withUnsafeBytes { raw in
            (0..<count).map { Double(Int32(littleEndian:raw.loadUnaligned(fromByteOffset:4*$0,as:Int32.self)))*scale }
        }
    }
    private func text(_ v:[Double]?,_ format:String,_ unit:String="")->String {
        v.map { $0.map { String(format:format,$0) }.joined(separator:"  ")+unit } ?? "No readings"
    }
    // Whole degrees: lid angle (0 closed, 180 flat, 360 tablet), then screen and keyboard tilt. Display only.
    private func degrees(_ i:Int)->String { text(values("Hinge",3,1).map { [$0[i]] },"%.0f°") }
    var hingeAngle:String { degrees(0) }
    // Field x y z, then heading. The sensor hub sends both uncalibrated, in Ubuntu too.
    private var compass:[Double]? { values("Compass",4,1) }
    // The three orientations are quaternions.
    var others:[(title:String,value:String)] {
        [("Screen tilt",degrees(1)),
         ("Keyboard tilt",degrees(2)),
         ("Gyroscope",text(values("Gyroscope",3,1e-5),"%.2f"," °/s")),
         ("Compass (uncalibrated)",text(compass.map { [$0[3]/100_000] },"%.1f°")),
         ("Field (uncalibrated)",text(compass.map { $0.prefix(3).map { $0/1000 } },"%.1f"," mG")),
         ("Gravity",text(values("Gravity",3,1e-6),"%.3f"," g")),
         ("Inclinometer",text(values("Inclinometer",3,1e-5),"%.1f°")),
         ("Device orientation",text(values("DeviceOrientation",4,1e-4),"%.4f")),
         ("Compass orientation",text(values("CompassOrientation",4,1e-4),"%.4f")),
         ("Relative orientation",text(values("RelativeOrientation",4,1e-4),"%.4f"))]
    }
    var readings:[String] {
        ["XYZ (g) = "+axes,"Ambient = "+light,"Hinge = "+hingeAngle]+others.map { $0.title+" = "+$0.value }
    }
    var summary:String {
        var lines=["RotomISH • "+mode]
        for key in ["TabletMode","StateValid","ECVBPS","Events","Reads","Transitions","ReadStatus","TrackpadEnabled","TrackpadsFound","KeyboardEnabled","KeyboardsFound"] {
            if let v=hinge[key] { lines.append("\(key) = \(v)") }
        }
        for key in ["InitStatus","Attempts","DescriptorStatus","DescriptorCount","StreamStatus","ConfiguredMask","RejectedMask","AccelGet","AccelPowerSet","AccelSet","AccelVerify","LightGet","LightPowerSet","LightSet","LightVerify","AccelSamples","LightSamples","StreamDrops",
                    "InputTraffic","InputBatches","AccelInput","LightInput","InputLastRun",
                    "InputLastBatch","InputLastOther","InputLastUnexpected",
                    "ExtraSensors","ExtraTimeouts","ExtraStray","LightReady"]+Self.extras.map({ $0+"Samples" }) {
            if let v=hub[key] { lines.append("\(key) = \(v)") }
        }
        for key in ["LightEvents","LightLux","LightError"] { if let v=sensor[key] { lines.append("\(key) = \(v)") } }
        lines.append("Brightness by = "+(systemLight ? "macOS":"RotomISH app"))
        return (lines+readings).joined(separator:"\n")
    }
}
final class Model:ObservableObject {
    @Published var sample=Snapshot()
    @Published var label=UserDefaults.standard.bool(forKey:"showMode") {
        didSet { UserDefaults.standard.set(label,forKey:"showMode"); updateIcon?() }
    }
    static let counters=["AccelSamples","LightSamples","HingeSamples"]
    @Published var live=[false,false,false]
    var last=[Date](repeating:.distantPast,count:3)
    // The other sensors run only while someone is looking: panel open and group expanded.
    @Published var missing:Permission?              // a permission the on-screen keyboard still needs
    @Published var expanded=false { didSet { askForSensors() } }
    var open=false { didSet { askForSensors() } }
    private var asked=false
    func askForSensors() {
        let want=open && expanded
        if want || asked { requestAllSensors(want) }
        asked=want
    }
    var updateIcon:(()->Void)?
    var closePanel:(()->Void)?
    let tablet=TabletController()
    func refresh() {
        askForSensors()
        let fresh=Snapshot()
        for (i,k) in Self.counters.enumerated() {
            if fresh.number(k)>sample.number(k) { last[i]=Date() }
            if fresh.number(k)<sample.number(k) || fresh.number("Attempts") != sample.number("Attempts") { last[i] = .distantPast }
            live[i]=fresh.number(k)>0 && Date().timeIntervalSince(last[i])<2
        }
        sample=fresh
        missing=Permission.missing
        updateIcon?()
    }
}

struct Panel:View {
    @ObservedObject var model:Model
    @AppStorage("autoRotate") var rotate=true
    @AppStorage("showLockIcon") var lockIcon=true
    @State var copied=false
    @Environment(\.colorScheme) var scheme
    var s:Snapshot {model.sample}
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Image(systemName:"bolt.fill").font(.title2).foregroundStyle(.orange)
                Text("RotomISH").font(.title3.bold())
                Spacer()
                Text(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack(spacing:10) {
                Card(symbol:s.symbol,title:s.mode+" mode",
                     detail:s.hinge.isEmpty ? "Switch unavailable" : "\(s.hinge["Transitions"] as? Int ?? 0) posture changes",fill:nil)
                    .accessibilityElement(children:.combine)
                Button { RotationLock.toggle() } label: {
                    Card(symbol:RotationLock.symbol(!rotate),title:RotationLock.text(!rotate),
                         detail:rotate ? "Tap to lock":"Tap to unlock",fill:rotate ? nil:Color(red:0.80,green:0.33,blue:0))
                }
                .buttonStyle(.plain)
                .help((rotate ? "Lock rotation":"Unlock rotation")+" • ⌃⌥⌘R")
                .accessibilityLabel("Rotation lock").accessibilityValue(rotate ? "Off":"On")
            }.fixedSize(horizontal:false,vertical:true)
            HStack {
                Text("Sensor hub").font(.headline)
                Spacer()
                Text(s.hub["InitStatus"] as? String ?? "Unavailable")
                    .foregroundStyle(s.hub["InitStatus"] as? String=="Bus ready" ? Color.green:Color.secondary)
            }
            Text(s.hub["StreamStatus"] as? String ?? "Waiting for driver").foregroundStyle(.secondary)
            reading("move.3d","Acceleration · XYZ",s.axes,0)
            reading("sun.max","Ambient light",s.light,1)
            reading("angle","Lid angle",s.hingeAngle,2)
            DisclosureGroup("All sensors",isExpanded:$model.expanded) {
                VStack(alignment:.leading,spacing:4) {
                    ForEach(s.others,id:\.title) { row in
                        HStack(spacing:6) {
                            Text(row.title).font(.caption).foregroundStyle(.secondary).fixedSize()
                            Spacer(minLength:0)
                            Text(row.value).font(.system(.caption,design:.monospaced)).lineLimit(1).minimumScaleFactor(0.75)
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,4)
            }
            Divider()
            Controls(tablet:model.tablet,notes:model.tablet.notes.lines,systemLight:s.systemLight)
            Divider()
            VStack(alignment:.leading,spacing:6) {
                Toggle("Show mode in menu bar",isOn:$model.label)
                Toggle("Show rotation lock in menu bar",isOn:$lockIcon)
            }.toggleStyle(.checkbox)
            // The permission button shares the keyboard's row, because the panel has no height to spare.
            HStack {
                Button {
                    model.closePanel?()
                    model.tablet.keyboard.toggle()
                } label: {
                    Label(model.missing==nil ? "Show or hide keyboard":"Keyboard",systemImage:"keyboard").frame(maxWidth:.infinity,minHeight:28)
                }
                .help("Show or hide the on-screen keyboard")
                if let p=model.missing {
                    Button {
                        model.closePanel?()
                        p.ask()
                    } label: {
                        Label(p.button,systemImage:"hand.raised.fill")
                            .foregroundStyle(scheme == .dark ? Color.orange:Color(red:0.70,green:0.27,blue:0))     // plain orange is too pale on light grey
                            .frame(maxWidth:.infinity,minHeight:28)
                    }
                    .help(p.help)
                }
            }
            HStack {
                Button(copied ? "Copied":"Copy diagnostics") {
                    let pb=NSPasteboard.general
                    pb.clearContents()
                    copied=pb.setString(s.summary+"\n"+model.tablet.keyboard.status,forType:.string)
                    DispatchQueue.main.asyncAfter(deadline:.now()+2) { copied=false }
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }.controlSize(.large)
        }.padding(.horizontal,18).padding(.vertical,16).frame(width:350)
    }
    func reading(_ icon:String,_ title:String,_ value:String,_ index:Int)->some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Label(title,systemImage:icon)
                Spacer()
                let count=s.number(Model.counters[index])
                Text(model.live[index] ? "Live" : count>0 ? "Last sample":"Idle")
                    .foregroundStyle(model.live[index] ? Color.green:Color.secondary)
            }
            Text(value+(index==0 && s.number("AccelSamples")>0 ? " g":""))
                .font(.system(.body,design:.monospaced)).lineLimit(1).minimumScaleFactor(0.75)
        }
    }
}

// One half of the panel's top row. A fill means "on", with white text over it.
struct Card:View {
    let symbol:String, title:String, detail:String, fill:Color?
    var body:some View {
        VStack(spacing:3) {
            Image(systemName:symbol).font(.system(size:28,weight:.medium)).frame(height:32)
            Text(title).font(.headline).lineLimit(1)
            Text(detail).font(.caption).lineLimit(1).foregroundStyle(fill==nil ? Color.secondary:Color.white)
        }
        .foregroundStyle(fill==nil ? Color.primary:Color.white)
        .padding(.horizontal,8).padding(.vertical,7)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(fill ?? Color.accentColor.opacity(0.11),in:RoundedRectangle(cornerRadius:14))
        .contentShape(RoundedRectangle(cornerRadius:14))
    }
}

struct Controls:View {
    let tablet:TabletController
    let notes:[String]
    let systemLight:Bool
    @AppStorage("autoRotate") var rotate=true
    @AppStorage("upsideDown") var upside=true
    @AppStorage("autoBrightness") var brightness=true
    @AppStorage("blockKeyboard") var keyboard=true
    @AppStorage("blockTrackpad") var trackpad=true
    @AppStorage("tabletDock") var dock=true
    @AppStorage("edgeSwipe") var swipe=true
    @AppStorage("slide") var slide=false
    @AppStorage("keyboardAuto") var autoKeyboard=true
    @AppStorage("keyboardFit") var fitWindows=true
    @AppStorage("profileChoice") var choice=0
    @State var login=LoginItem.on
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text("Sensors").font(.headline)
            HStack {
                Toggle("Allow upside down (tent)",isOn:$upside)
                Spacer()
                Toggle("Slide animation",isOn:$slide)
            }.disabled(!rotate)
            if systemLight {
                HStack {
                    Text("Auto-brightness: macOS handles it")
                    Spacer()
                    Button("Displays…") {
                        if let url=URL(string:"x-apple.systempreferences:com.apple.Displays-Settings.extension") { NSWorkspace.shared.open(url) }
                    }.controlSize(.small)
                }
            } else {
                Toggle("Auto-brightness",isOn:$brightness)
            }
            HStack {
                Text("Tablet behaviour").font(.headline)
                Spacer()
                Picker("",selection:$choice) { Text("Auto").tag(0); Text("On").tag(1); Text("Off").tag(2) }
                    .pickerStyle(.segmented).labelsHidden().frame(width:150)
            }.padding(.top,4)
            Toggle("Built-in keyboard off",isOn:$keyboard)
            Toggle("Trackpad off when folded",isOn:$trackpad)
            Toggle("Keep Dock and recent apps visible",isOn:$dock)
            Toggle("Edge swipe shows hidden Dock",isOn:$swipe)
            Toggle("Keyboard opens at text fields",isOn:$autoKeyboard)
            Toggle("Make room for the keyboard",isOn:$fitWindows)
            Toggle("Open at login",isOn:$login).padding(.top,4)
            ForEach(notes,id:\.self) { Text($0).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true) }
        }
        .toggleStyle(.checkbox)
        .onChange(of:choice) { _,new in tablet.choose(.init(rawValue:new) ?? .automatic) }
        .onChange(of:login) { _,new in LoginItem.on=new; login=LoginItem.on }
        .onChange(of:slide) { _,new in if new, !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() } }
        .onChange(of:keyboard) { _,new in if new, keyboardNeedsAccess { askForAccess() } }
        .onChange(of:autoKeyboard) { _,new in if new { askForAccess() } }
        .onChange(of:fitWindows) { _,new in if new { askForAccess() } }
    }
}
// The driver turns the built-in keyboard off without any permission. Only the older-driver fallback needs it.
var keyboardNeedsAccess:Bool { registry("TabletSwitch")["KeyboardEnabled"]==nil }
// Shows the system prompt once. Edge swipe, the on-screen keyboard and the keyboard fallback wait for it.
func askForAccess() {
    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary)
}

final class Delegate:NSObject,NSApplicationDelegate,NSPopoverDelegate {
    let model=Model()
    let panel=NSPopover()
    var item:NSStatusItem!
    var lock:NSStatusItem!          // one tap, so it works by touch while the keyboard is off
    var lockShown:Bool?             // what was last asked for: isVisible saves a setting, which calls showLock again
    var timer:Timer?
    var port:IONotificationPortRef?
    var interest:io_object_t=0
    func applicationDidFinishLaunching(_ note:Notification) {
        item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item.button?.target=self
        item.button?.action=#selector(togglePanel)
        lock=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        lock.autosaveName="RotationLock"
        lock.button?.target=self
        lock.button?.action=#selector(toggleLock)
        NotificationCenter.default.addObserver(forName:UserDefaults.didChangeNotification,object:nil,queue:.main) { [weak self] _ in self?.showLock() }
        showLock()
        if !RotationLock.registerShortcut() { NSLog("RotomISH: the rotation lock shortcut is taken") }
        model.updateIcon={ [weak self] in self?.icon() }
        model.closePanel={ [weak self] in self?.panel.performClose(nil) }
        icon()
        panel.behavior = .transient
        panel.delegate=self
        let host=NSHostingController(rootView:Panel(model:model))
        host.sizingOptions = .preferredContentSize      // the popover follows the group as it opens
        panel.contentViewController=host
        subscribe()
        model.tablet.changed={ [weak self] in self?.model.refresh() }
        model.tablet.start()
        LoginItem.enableOnce()
        LiveStatus.serve { [weak self] in
            guard let self=self else {return ""}
            return versionLine()+"\nTablet behaviour: \(self.model.tablet.tablet ? "on":"off")\nOpens at login: \(LoginItem.on)\n"+self.model.tablet.keyboard.status
        }
        trace("\(versionLine()) started, opens at login \(LoginItem.on)")
        if Settings.on("edgeSwipe") || Settings.on("keyboardAuto") || (Settings.on("blockKeyboard") && keyboardNeedsAccess) { askForAccess() }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(woke),name:NSWorkspace.didWakeNotification,object:nil)
    }
    func applicationWillTerminate(_ note:Notification) { trace("quitting"); model.open=false; model.tablet.stop() }
    func subscribe() {
        if interest != 0 {IOObjectRelease(interest); interest=0}
        if port==nil {port=IONotificationPortCreate(kIOMainPortDefault)}
        guard let port=port else {return}
        IONotificationPortSetDispatchQueue(port,DispatchQueue.main)
        let service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("TabletSwitch"))
        guard service != 0 else {return}
        defer {IOObjectRelease(service)}
        IOServiceAddInterestNotification(port,service,kIOGeneralInterest,{ context,_,_,_ in
            if let context=context { Unmanaged<Delegate>.fromOpaque(context).takeUnretainedValue().model.refresh() }
        },Unmanaged.passUnretained(self).toOpaque(),&interest)
    }
    @objc func woke(_ note:Notification) {
        DispatchQueue.main.asyncAfter(deadline:.now()+4) {self.subscribe(); self.model.refresh()}
    }
    func icon() {
        let button=item.button
        let mode=model.sample.mode
        let beside=RotationLock.besideMain(locked:RotationLock.on,iconShown:Settings.on("showLockIcon"))
        button?.image=RotationLock.mainImage(model.sample.symbol,"RotomISH "+mode+(beside ? ", rotation locked":""),lock:beside)
        button?.title=model.label ? " "+mode:""
        button?.toolTip="RotomISH • "+mode+(beside ? " • Rotation locked":"")
    }
    @objc func toggleLock() { RotationLock.toggle() }
    func showLock() {
        let locked=RotationLock.on, shown=Settings.on("showLockIcon")
        if shown != lockShown { lockShown=shown; lock.isVisible=shown }
        lock.button?.image=RotationLock.menuImage(locked)
        lock.button?.toolTip=RotationLock.text(locked)+" • ⌃⌥⌘R"
        lock.button?.setAccessibilityLabel(RotationLock.text(locked))
        icon()
        if !locked { model.tablet.rotationNote("") }
    }
    @objc func togglePanel() {
        guard let button=item.button else {return}
        if panel.isShown {panel.performClose(nil);return}
        if interest==0 {subscribe()}
        model.open=true
        model.refresh()
        panel.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        timer?.invalidate()
        timer=Timer.scheduledTimer(withTimeInterval:0.5,repeats:true) { [weak self] _ in self?.model.refresh() }
    }
    func popoverDidClose(_ notification:Notification) { timer?.invalidate();timer=nil;model.open=false }
}
Settings.register()
if CommandLine.arguments.contains("--version") { print(versionLine()); exit(0) }
if CommandLine.arguments.contains("--status") {
    print(versionLine()); print(Snapshot().summary); print(featureReport()); print(touchscreenReport())
    // Permissions belong to whoever started this process, so only the running app can tell its own.
    print("--- From the running app\n"+(LiveStatus.fetch() ?? "No answer: it is not running, or it is older than 0.4.0"))
    exit(0)
}
if let at=CommandLine.arguments.firstIndex(of:"--sensors") {
    guard at+1<CommandLine.arguments.count, let seconds=Int(CommandLine.arguments[at+1]), (1...3600).contains(seconds) else {
        print("Use --sensors <seconds>, 1 to 3600"); exit(2)
    }
    for i in 1...seconds {
        let result=requestAllSensors(true)
        guard result==KERN_SUCCESS else {
            print(String(format:"The driver refused the request (0x%08x). It needs the RotomISH build with all sensors.",UInt32(bitPattern:result))); exit(1)
        }
        sleep(1)
        let s=Snapshot()
        print("--- \(i) s  "+(s.hub["ExtraSensors"] as? String ?? "")+"\n"+s.readings.joined(separator:"\n"))
        fflush(stdout)
    }
    let result=requestAllSensors(false)
    print(result==KERN_SUCCESS ? "Sensors asked to stop":"Stop request failed. They stop by themselves in 15 seconds")
    exit(result==KERN_SUCCESS ? 0:1)
}
// Shows a setting to this process only. Nothing is saved, so a test can't change the real one.
func pretend(_ values:[String:Any]) { UserDefaults.standard.setVolatileDomain(values,forName:UserDefaults.argumentDomain) }
func lockSelfTest() {
    for locked in [true,false] {
        pretend(["autoRotate":!locked])
        precondition(RotationLock.on==locked)
        let image=RotationLock.menuImage(locked)!
        precondition(image.isTemplate != locked && image.accessibilityDescription==RotationLock.text(locked))
        precondition(image.size.width<=22 && image.size.height<=22)
        for name in ["laptopcomputer","ipad.landscape","questionmark.circle"] {
            let plain=RotationLock.mainImage(name,"x",lock:false)!, marked=RotationLock.mainImage(name,"x",lock:true)!
            precondition(plain.isTemplate && marked.isTemplate && marked.size.width>plain.size.width+5 && marked.size.height<=22)
        }
    }
    pretend([:])
    precondition(RotationLock.symbol(true)=="lock.fill" && RotationLock.symbol(false)=="lock.open.rotation")
    precondition(RotationLock.text(true) != RotationLock.text(false))
    precondition(RotationLock.besideMain(locked:true,iconShown:false) && !RotationLock.besideMain(locked:true,iconShown:true))
    precondition(!RotationLock.besideMain(locked:false,iconShown:false) && !RotationLock.besideMain(locked:false,iconShown:true))
    let defaults=UserDefaults.standard.volatileDomain(forName:UserDefaults.registrationDomain)
    precondition(defaults["showLockIcon"] as? Bool==true && defaults["autoRotate"] as? Bool==true)
    print("Rotation lock PASS")
}
// Draws the panel and the menu-bar icons to PNG files without showing anything.
func renderAll(_ folder:String,_ full:Snapshot) {
    func bitmap(_ size:NSSize,_ scale:CGFloat)->NSBitmapImageRep {
        let r=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width*scale),pixelsHigh:Int(size.height*scale),bitsPerSample:8,samplesPerPixel:4,
                               hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        r.size=size
        return r
    }
    func save(_ r:NSBitmapImageRep,_ name:String) {
        try! r.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:folder).appendingPathComponent(name))
        print(name,r.size)
    }
    let model=Model()
    model.sample=full
    func savePanel(_ dark:Bool,_ name:String) {
        let host=NSHostingView(rootView:Panel(model:model).background(Color(nsColor:.windowBackgroundColor)))
        let window=NSWindow(contentRect:NSRect(origin:.zero,size:host.fittingSize),styleMask:.borderless,backing:.buffered,defer:false)
        window.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
        window.contentView=host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until:Date().addingTimeInterval(0.3))
        let r=bitmap(host.bounds.size,2)
        host.cacheDisplay(in:host.bounds,to:r)
        save(r,name)
    }
    for dark in [false,true] { for locked in [false,true] { for open in [false,true] {
        pretend(["autoRotate":!locked])
        model.expanded=open
        savePanel(dark,"panel-\(locked ? "locked":"unlocked")-\(dark ? "dark":"light")\(open ? "-all-sensors":"").png")
    } } }
    model.expanded=false
    for dark in [false,true] { for (p,name) in [(Permission.accessibility,"typing"),(.input,"touch")] {
        model.missing=p
        savePanel(dark,"panel-allow-\(name)-\(dark ? "dark":"light").png")
    } }
    pretend([:])
    // Rows: light and dark bar. Columns: lock off, lock on, main icon plain, main icon with the lock sign.
    let icons=[RotationLock.menuImage(false),RotationLock.menuImage(true),
               RotationLock.mainImage("laptopcomputer","",lock:false),RotationLock.mainImage("laptopcomputer","",lock:true),
               RotationLock.mainImage("ipad.landscape","",lock:true)].compactMap { $0 }
    let cell=NSSize(width:48,height:24), r=bitmap(NSSize(width:cell.width*CGFloat(icons.count),height:cell.height*2),8)
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:r)
    for (row,dark) in [false,true].enumerated() {
        NSColor(white:dark ? 0.13:0.93,alpha:1).setFill()
        NSRect(x:0,y:CGFloat(row)*cell.height,width:r.size.width,height:cell.height).fill()
        for (i,icon) in icons.enumerated() {
            let size=icon.size
            let shown=icon.isTemplate ? NSImage(size:size,flipped:false) { box in      // what the menu bar does with a template
                icon.draw(in:box); (dark ? NSColor.white:NSColor.black).set(); box.fill(using:.sourceIn); return true
            }:icon
            shown.draw(in:NSRect(x:cell.width*CGFloat(i)+(cell.width-size.width)/2,y:CGFloat(row)*cell.height+(cell.height-size.height)/2,width:size.width,height:size.height))
        }
    }
    save(r,"menu-bar-icons-8x.png")
    for (name,width,height) in [("landscape",1440.0,350.0),("portrait",830.0,420.0)] { for blocked in [false,true] {
        let view=KeyboardView(frame:NSRect(x:0,y:0,width:width,height:height))
        view.appearance=NSAppearance(named:.darkAqua)
        view.hasLock=true; view.blocked=blocked; view.rebuild()
        let r=bitmap(view.bounds.size,1)
        view.cacheDisplay(in:view.bounds,to:r)
        save(r,"keyboard-\(name)\(blocked ? "-blocked":"").png")
    } }
}
let app=NSApplication.shared
// --fit-check [full]: opens small windows of its own and runs the fitting on them. With full, the screen changes for a few seconds.
if CommandLine.arguments.contains("--fit-check") {
    app.setActivationPolicy(.accessory)
    // Not on the main queue: full screen changes need that queue free.
    RunLoop.main.perform { fitCheck(full:CommandLine.arguments.contains("full")) }
    app.run()
}
if let at=CommandLine.arguments.firstIndex(of:"--fit-window"), at+1<CommandLine.arguments.count, let least=Double(CommandLine.arguments[at+1]) {
    app.setActivationPolicy(.accessory)
    let window=fitTestWindow(minimum:least)
    DispatchQueue.main.asyncAfter(deadline:.now()+60) { exit(window==nil ? 1:0) }      // never outlives a crashed check for long
    app.run()
}
if CommandLine.arguments.contains("--self-test") {
    postureSelfTest()
    migrationSelfTest()
    statusSelfTest()
    permissionSelfTest()
    precondition(coarse(CGPoint(x:0.9,y:0.3))=="about 100% across, 25% down" && coarse(CGPoint(x:-1,y:2))=="about 0% across, 100% down")
    print(versionLine())
    keyboardSelfTest()
    fitSelfTest()
    pretend(["keyboardFit":true]) // Independent of the current user’s saved choice.
    precondition(Settings.on("keyboardFit") && KeyboardController().status.contains("Keyboard room: on, windows fitted 0, restored 0, refused 0, full screen exits 0, returns 0"))
    lockSelfTest()
    let empty=Snapshot([:],[:],[:])
    precondition(empty.mode=="Unknown" && empty.axes=="No readings" && empty.light=="No readings")
    let data=[Int32(-1000000),0,500000].withUnsafeBytes { Data($0) }
    let fixture=Snapshot(["AccelSamples":1,"AccelXYZ":data,"LightSamples":1,"LightRaw":12345],
                         ["StateValid":true,"TabletMode":true],[:])
    precondition(fixture.mode=="Tablet" && fixture.axes=="-1.000   0.000   0.500" && fixture.light=="12.345 lx")
    let diagnostics=Snapshot(["AccelPowerSet":"status=0","LightPowerSet":"status=0",
                              "AccelInput":"single=2861 accepted=0 status255=2861",
                              "LightInput":"single=1003 accepted=0 status255=1003",
                              "InputTraffic":"runMessages=3864","InputBatches":"batches=0",
                              "InputLastRun":"status=255","InputLastBatch":"status=256",
                              "InputLastOther":"status=256","InputLastUnexpected":"status=256"],[:])
    for (key,value) in diagnostics.hub {
        precondition(diagnostics.summary.contains("\(key) = \(value)"))
    }
    precondition(!empty.summary.contains("InputTraffic"))
    func raw(_ v:[Int32])->Data { v.withUnsafeBytes { Data($0) } }
    var fields:Fields=["AccelSamples":1,"AccelXYZ":data,"LightSamples":1,"LightRaw":12345,
                       "ExtraSensors":"Hinge=on","ExtraTimeouts":0,"ExtraStray":0,
                       "Hinge":raw([121,118,357]),"Gyroscope":raw([-123_000,0,20_000_000]),
                       "Compass":raw([-123_400,456_700,-50_000,35_950_000]),"Gravity":raw([-1_000_000,0,500_000]),
                       "Inclinometer":raw([-17_950_000,9_000_000,0]),"DeviceOrientation":raw([-7071,0,0,7071]),
                       "CompassOrientation":raw([0,0,0,10_000]),"RelativeOrientation":raw([-10_000,0,0,0])]
    for name in Snapshot.extras { fields[name+"Samples"]=1 }
    let full=Snapshot(fields,["StateValid":true,"TabletMode":true],[:])
    precondition(full.hingeAngle=="121°")
    precondition(full.others.map(\.value)==["118°","357°","-1.23  0.00  200.00 °/s","359.5°","-123.4  456.7  -50.0 mG","-1.000  0.000  0.500 g",
        "-179.5°  90.0°  0.0°","-0.7071  0.0000  0.0000  0.7071","0.0000  0.0000  0.0000  1.0000","-1.0000  0.0000  0.0000  0.0000"])
    precondition(full.summary.contains("Hinge = 121°") && full.summary.contains("Keyboard tilt = 357°") && full.summary.contains("RelativeOrientationSamples = 1"))
    precondition(empty.hingeAngle=="No readings" && empty.others.allSatisfy { $0.value=="No readings" })
    for name in Snapshot.extras { fields[name+"Samples"]=0 }
    precondition(Snapshot(fields,[:]).others.allSatisfy { $0.value=="No readings" })
    // With RotomLight macOS owns the brightness, whatever the app's own setting is. Without it nothing changed.
    let system=Snapshot(["LightReady":true,"LightSamples":9,"LightRaw":12345],[:],["LightEvents":7,"LightLux":12])
    precondition(system.systemLight && !fixture.systemLight && !empty.systemLight)
    for line in ["LightReady = true","LightEvents = 7","LightLux = 12","Brightness by = macOS"] { precondition(system.summary.contains(line)) }
    precondition(fixture.summary.contains("Brightness by = RotomISH app") && !fixture.summary.contains("LightEvents"))
    for on in [true,false] {
        precondition(!LightService.appAdjusts(setting:on,system:true) && LightService.appAdjusts(setting:on,system:false)==on)
    }
    let model=Model()
    var heights:[CGFloat]=[]
    for expanded in [false,true] {
        model.sample=full; model.expanded=expanded
        let size=NSHostingView(rootView:Panel(model:model)).fittingSize
        precondition(size.width==350 && size.height<1000)
        print("All readings,",expanded ? "expanded":"collapsed",size)
        heights.append(size.height)
    }
    precondition(heights[1]>heights[0]+100)     // the group really opened
    if let at=CommandLine.arguments.firstIndex(of:"--render"), at+1<CommandLine.arguments.count { renderAll(CommandLine.arguments[at+1],full) }
    // Tallest case: macOS handles the brightness, which adds a button row, and the rotation is locked.
    model.sample=Snapshot(fields,["StateValid":true,"TabletMode":true],["LightEvents":7]); model.expanded=true
    var tallest:[CGFloat]=[]
    for locked in [false,true] { for missing in [nil,Permission.accessibility,.input] {
        pretend(["autoRotate":!locked])
        model.missing=missing
        let size=NSHostingView(rootView:Panel(model:model)).fittingSize
        precondition(size.width==350 && size.height<1000)
        print("Tallest,",locked ? "locked,":"unlocked,",missing?.rawValue ?? "all allowed",size)
        tallest.append(size.height)
    } }
    precondition(Set(tallest).count==1)         // the permission button adds no height
    model.missing=nil
    pretend([:])
    model.expanded=false
    for snapshot in [empty,fixture,system,Snapshot()] {
        model.sample=snapshot
        let view=NSHostingView(rootView:Panel(model:model))
        let size=view.fittingSize
        precondition(size.width==350 && size.height>200 && size.height<1000)
        print(snapshot.mode,size)
    }
    exit(0)
}
OldSettings.bringOnce()
let delegate=Delegate()
app.setActivationPolicy(.accessory)
app.delegate=delegate
app.run()
