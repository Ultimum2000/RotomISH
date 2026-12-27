// SPDX-License-Identifier: GPL-2.0-only
import Carbon.HIToolbox
import Cocoa
import IOKit
import ScreenCaptureKit
import ServiceManagement

// Private system calls are looked up at run time. A missing one disables that feature only.
private func symbol<T>(_ name:String,_ type:T.Type,_ library:String?=nil)->T? {
    let handle=library.flatMap { dlopen($0,RTLD_LAZY) } ?? UnsafeMutableRawPointer(bitPattern:-2)
    return dlsym(handle,name).map { unsafeBitCast($0,to:type) }
}

enum Dock {
    private static let getPlace=symbol("CoreDockGetOrientationAndPinning",(@convention(c)(UnsafeMutablePointer<Int32>,UnsafeMutablePointer<Int32>)->Void).self)
    private static let setPlace=symbol("CoreDockSetOrientationAndPinning",(@convention(c)(Int32,Int32)->Void).self)
    private static let getHide=symbol("CoreDockGetAutoHideEnabled",(@convention(c)()->UInt8).self)
    private static let setHide=symbol("CoreDockSetAutoHideEnabled",(@convention(c)(UInt8)->Void).self)
    static var available:Bool { getPlace != nil && setPlace != nil && getHide != nil && setHide != nil }
    static var edge:Edge? {
        get {
            var edge:Int32=0, pin:Int32=0
            getPlace?(&edge,&pin)
            return Edge(rawValue:Int(edge))
        }
        set { if let e=newValue, e != edge { setPlace?(Int32(e.rawValue),0) } }     // 0 keeps the pinning
    }
    static var hides:Bool {
        get { (getHide?() ?? 0) != 0 }
        set { if newValue != hides { setHide?(newValue ? 1:0) } }
    }
}

enum StageManager {
    private static let domain="com.apple.WindowManager" as CFString
    // AutoHide true hides the recent-apps strip. nil means never set.
    static var hidesRecents:Bool? {
        get { CFPreferencesAppSynchronize(domain); return CFPreferencesCopyAppValue("AutoHide" as CFString,domain) as? Bool }
        set {
            CFPreferencesSetAppValue("AutoHide" as CFString,newValue as CFPropertyList?,domain)
            CFPreferencesAppSynchronize(domain)
        }
    }
}

enum Backlight {
    private static let path="/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    private static let get=symbol("DisplayServicesGetBrightness",(@convention(c)(UInt32,UnsafeMutablePointer<Float>)->Int32).self,path)
    private static let set=symbol("DisplayServicesSetBrightness",(@convention(c)(UInt32,Float)->Int32).self,path)
    static var level:Double? {
        guard let display=builtInDisplay() else {return nil}
        var value:Float=0
        guard let get=get, set != nil, get(display,&value)==0 else {return nil}
        return Double(value)
    }
    static func apply(_ level:Double) { if let d=builtInDisplay() { _ = set?(d,Float(level)) } }
}

func builtInDisplay()->CGDirectDisplayID? {
    var ids=[CGDirectDisplayID](repeating:0,count:8), count:UInt32=0
    guard CGGetActiveDisplayList(8,&ids,&count) == .success else {return nil}
    return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
}

enum Panel90 {
    static let transforms:[Int:UInt32]=[0:0x00,90:0x30,180:0x60,270:0x50]
    static var rotation:Int { builtInDisplay().map { Int(CGDisplayRotation($0).rounded()) } ?? 0 }
    // Same request System Settings makes. Proven on this panel on Dec 6.
    static func rotate(_ degrees:Int)->Bool {
        guard let transform=transforms[degrees] else {return false}
        var list:io_iterator_t=0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("IOFramebuffer"),&list)==KERN_SUCCESS else {return false}
        defer { IOObjectRelease(list) }
        while case let fb=IOIteratorNext(list), fb != 0 {
            defer { IOObjectRelease(fb) }
            var children:io_iterator_t=0, connected=false
            guard IORegistryEntryGetChildIterator(fb,kIOServicePlane,&children)==KERN_SUCCESS else {continue}
            while case let c=IOIteratorNext(children), c != 0 {
                if IOObjectConformsTo(c,"IODisplayConnect") != 0 { connected=true }
                IOObjectRelease(c)
            }
            IOObjectRelease(children)
            if connected { return IOServiceRequestProbe(fb,0x400|(transform<<16))==KERN_SUCCESS }
        }
        return false
    }
}

final class Settings {
    static let store=UserDefaults.standard
    static func register() {
        store.register(defaults:["autoRotate":true,"upsideDown":true,"autoBrightness":true,
                                 "blockKeyboard":true,"blockTrackpad":true,"tabletDock":true,"edgeSwipe":true,"slide":false,"keyboardAuto":true,"keyboardFit":true,"showLockIcon":true])
    }
    static func on(_ key:String)->Bool { store.bool(forKey:key) }
}

// Turns edge swipes into a pointer hover while the profile is on. With an older TabletSwitch driver that
// can't turn the built-in keyboard off, it also swallows typing from every hardware keyboard.
final class InputFilter {
    static let marker:Int64=0x526F746F6D
    var active=false { didSet { if !active { press=nil } } }
    var edges:[Edge]=[]
    var onEscape:(()->Void)?
    var skip:((CGPoint)->Bool)?     // our keyboard is here, so no swipe starts
    private var blocksKeys=false
    private var tap:CFMachPort?
    private var press:(event:CGEvent,edge:Edge,start:CGPoint,revealed:Bool)?
    var running:Bool { tap != nil }

    // Key events are only tapped for the fallback. Otherwise typing never passes through this app.
    func start(blockKeys:Bool)->Bool {
        if tap != nil, blockKeys==blocksKeys {return true}
        stop()
        blocksKeys=blockKeys
        guard AXIsProcessTrusted() else {return false}
        let types:[CGEventType]=(blockKeys ? [.keyDown,.keyUp,.flagsChanged]:[])+[.leftMouseDown,.leftMouseDragged,.leftMouseUp]
        let mask=types.reduce(CGEventMask(0)) { $0|(1<<CGEventMask($1.rawValue)) }
        tap=CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest:mask,callback:{ _,type,event,context in
            Unmanaged<InputFilter>.fromOpaque(context!).takeUnretainedValue().handle(type,event)
        },userInfo:Unmanaged.passUnretained(self).toOpaque())
        trace("event tap for \(blockKeys ? "keys and edge swipes":"edge swipes"): \(tap==nil ? "refused":"running")")
        guard let tap=tap else {return false}
        CFRunLoopAddSource(CFRunLoopGetMain(),CFMachPortCreateRunLoopSource(nil,tap,0),.commonModes)
        return true
    }
    // No tap at all outside tablet mode, so normal typing never passes through this app.
    func stop() {
        press=nil
        if let tap=tap { CGEvent.tapEnable(tap:tap,enable:false); CFMachPortInvalidate(tap) }
        tap=nil
    }
    private func handle(_ type:CGEventType,_ event:CGEvent)->Unmanaged<CGEvent>? {
        let pass=Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap=tap { CGEvent.tapEnable(tap:tap,enable:true) }
            return pass
        }
        if !active || event.getIntegerValueField(.eventSourceUserData)==Self.marker {return pass}
        switch type {
        case .keyDown,.keyUp,.flagsChanged:
            guard blocksKeys else {return pass}
            // The built-in PS/2 keyboard and external ones all report keyboard type 40 here,
            // so an event does not say which keyboard it came from.
            // The on-screen keyboard and other apps post with a process ID. Hardware has none.
            guard event.getIntegerValueField(.eventSourceUnixProcessID)==0 else {return pass}
            // Way out if this is ever wrong: Control+Option+Command+T.
            if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode)==17,
               event.flags.isSuperset(of:[.maskControl,.maskAlternate,.maskCommand]) {
                DispatchQueue.main.async { self.onEscape?() }
                return nil
            }
            return type == .flagsChanged ? pass:nil
        case .leftMouseDown:
            guard Settings.on("edgeSwipe"), let edge=touching(event.location), skip?(event.location) != true, let copy=event.copy() else {return pass}
            press=(copy,edge,event.location,false)
            return nil
        case .leftMouseDragged:
            guard let p=press else {return pass}
            let travel=inward(p.start,event.location,p.edge)
            if travel>40, !p.revealed { press?.revealed=true; reveal(p.edge,p.start) }
            return nil
        case .leftMouseUp:
            guard let p=press else {return pass}
            press=nil
            if !p.revealed {                                        // it was only a tap: give it back
                post(p.event)
                if let up=event.copy() { up.location=p.start; post(up) }
            }
            return nil
        default:return pass
        }
    }
    private func post(_ event:CGEvent) {
        event.setIntegerValueField(.eventSourceUserData,value:Self.marker)
        event.post(tap:.cgSessionEventTap)
    }
    private func touching(_ p:CGPoint)->Edge? {
        guard let id=builtInDisplay() else {return nil}
        let b=CGDisplayBounds(id), m:CGFloat=6
        guard b.insetBy(dx:-1,dy:-1).contains(p) else {return nil}
        return edges.first { e in
            switch e {
            case .left:return p.x<b.minX+m
            case .right:return p.x>b.maxX-m
            case .bottom:return p.y>b.maxY-m
            case .top:return false          // leave the menu bar alone
            }
        }
    }
    private func inward(_ a:CGPoint,_ b:CGPoint,_ e:Edge)->CGFloat {
        switch e { case .left:return b.x-a.x; case .right:return a.x-b.x; case .bottom:return a.y-b.y; case .top:return b.y-a.y }
    }
    // Pointer pushed against the edge, no click. That is what makes a hidden Dock or strip appear.
    private func reveal(_ e:Edge,_ start:CGPoint) {
        guard let id=builtInDisplay() else {return}
        let b=CGDisplayBounds(id)
        var p=start, dx:Int64=0, dy:Int64=0
        switch e {
        case .left:p.x=b.minX; dx = -8
        case .right:p.x=b.maxX-1; dx=8
        case .bottom:p.y=b.maxY-1; dy=8
        case .top:return
        }
        for step in 0..<12 {
            DispatchQueue.main.asyncAfter(deadline:.now()+Double(step)*0.03) {
                guard let move=CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:p,mouseButton:.left) else {return}
                move.setIntegerValueField(.mouseEventDeltaX,value:dx)
                move.setIntegerValueField(.mouseEventDeltaY,value:dy)
                self.post(move)
            }
        }
    }
}

// The driver's HID light sensor. While it exists macOS adjusts the brightness, and this app must not.
enum LightService {
    static let name="RotomLight"
    static var present:Bool {
        let service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching(name))
        guard service != 0 else {return false}
        IOObjectRelease(service)
        return true
    }
    static func appAdjusts(setting:Bool,system:Bool)->Bool { setting && !system }
}

final class TabletController {
    var decider=RotationDecider()
    var profile=ProfileSwitch()
    var curve=BrightnessCurve()
    let input=InputFilter()
    let keyboard=KeyboardController(rotationLocked:{ RotationLock.on },toggleRotationLock:{ RotationLock.toggle() })
    private(set) var tablet=false
    private(set) var notes=Notes()
    private var timer:Timer?
    private var busy=false
    private var motion=MotionGate()
    private var lastLight=0
    private var written:Double?
    private var cover:NSWindow?
    var changed:(()->Void)?

    func start() {
        profile.choice = .init(rawValue:Settings.store.integer(forKey:"profileChoice")) ?? .automatic
        input.onEscape={ [weak self] in self?.choose(.off) }
        input.skip={ [weak self] p in self?.keyboard.covers(p) ?? false }
        // If an earlier run ended while folded, put things back first.
        restoreDesktop()
        keyboard.start()
        let center=NSWorkspace.shared.notificationCenter
        center.addObserver(forName:NSWorkspace.screensDidSleepNotification,object:nil,queue:.main) { [weak self] _ in self?.pause() }
        center.addObserver(forName:NSWorkspace.screensDidWakeNotification,object:nil,queue:.main) { [weak self] _ in self?.resume() }
        resume()
    }
    func pause() { timer?.invalidate(); timer=nil }
    func resume() {
        decider.reset(); motion.restart(); curve.restart(); written=nil
        guard timer==nil else {return}
        timer=Timer.scheduledTimer(withTimeInterval:0.25,repeats:true) { [weak self] _ in self?.tick() }
        timer?.tolerance=0.05
    }
    func choose(_ c:ProfileSwitch.Choice) {
        profile.choice=c
        Settings.store.set(c.rawValue,forKey:"profileChoice")
        tick()
    }
    private func value(_ service:io_service_t,_ key:String)->Any? {
        IORegistryEntryCreateCFProperty(service,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue()
    }
    private func tick() {
        updateProfile()
        let hub=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("RotomISH"))
        guard hub != 0 else { motion.restart(); return }
        defer { IOObjectRelease(hub) }
        if motion.update((value(hub,"AccelSamples") as? NSNumber)?.intValue ?? 0) {
            if !Settings.on("autoRotate") {
                decider.reset()
            } else if !busy, let data=value(hub,"AccelXYZ") as? Data, data.count==12 {
                let v=data.withUnsafeBytes { raw in [0,4,8].map { Double(raw.loadUnaligned(fromByteOffset:$0,as:Int32.self))/1_000_000 } }
                if let next=decider.feed(v[0],v[1],v[2],at:ProcessInfo.processInfo.systemUptime,current:Panel90.rotation,
                                         allowUpsideDown:Settings.on("upsideDown")) { rotate(next) }
            }
        }
        let light=(value(hub,"LightSamples") as? NSNumber)?.intValue ?? 0
        if light != lastLight, light>0 {
            lastLight=light
            if !LightService.appAdjusts(setting:Settings.on("autoBrightness"),system:LightService.present) {
                written=nil     // relearn if this app ever takes over again
            } else if let raw=(value(hub,"LightRaw") as? NSNumber)?.doubleValue { adjust(raw/1000) }
        }
    }

    // Brightness: follow the light, and take any manual change as the new preference.
    private func adjust(_ lux:Double) {
        guard let now=Backlight.level else {return}
        let goal=curve.target(lux)
        guard let last=written else { curve.learn(actual:now); written=now; return }
        if abs(now-last)>0.03 { curve.learn(actual:now); written=now; return }
        let gap=goal-now
        guard abs(gap)>0.03 else {return}
        let next=now+max(-0.04,min(0.04,gap))
        Backlight.apply(next)
        written=Backlight.level ?? next
    }

    private func updateProfile() {
        let sw=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("TabletSwitch"))
        defer { if sw != 0 { IOObjectRelease(sw) } }
        var folded:Bool?
        if sw != 0, value(sw,"StateValid") as? Bool==true { folded=value(sw,"TabletMode") as? Bool }
        let next=profile.active(tablet:folded)
        if next != tablet { tablet=next; trace("tablet behaviour \(next ? "on":"off"), switch says \(folded.map { $0 ? "folded":"laptop" } ?? "nothing"), setting \(profile.choice)"); next ? enter():leave() }
        // Driver state is re-checked, so a toggle or a sleep can't leave it out of step.
        if sw != 0 {
            let want = !(tablet && folded==true && Settings.on("blockTrackpad"))
            let have = value(sw,"TrackpadEnabled") as? Bool ?? true
            if want != have { IORegistryEntrySetCFProperties(sw,["TrackpadEnabled":want] as CFDictionary); trace("trackpad asked to turn \(want ? "on":"off")") }
        }
        // Only the built-in keyboard is turned off, in its own driver. An older driver has no such property.
        let keyboard=sw != 0 ? value(sw,"KeyboardEnabled") as? Bool:nil
        if let have=keyboard {
            let want = !(tablet && folded==true && Settings.on("blockKeyboard"))
            if want != have { IORegistryEntrySetCFProperties(sw,["KeyboardEnabled":want] as CFDictionary); trace("built-in keyboard asked to turn \(want ? "on":"off")") }
        }
        let blockKeys=keyboard==nil && Settings.on("blockKeyboard")
        let filter=tablet && (blockKeys || Settings.on("edgeSwipe"))
        if filter {
            let ok=input.start(blockKeys:blockKeys)
            input.active=ok
            let rotation=Panel90.rotation
            input.edges=[Dock.edge ?? dockEdge(rotation),stripEdge(rotation)]
            say(ok ? "":"Allow RotomISH under Privacy & Security > Accessibility")
        } else if input.running || input.active { input.active=false; input.stop(); say("") }
    }
    private func say(_ text:String) { if text != notes.access { notes.access=text; changed?() } }
    func rotationNote(_ text:String) { if text != notes.rotation { notes.rotation=text; changed?() } }

    private func enter() {
        keyboard.tablet=true
        guard Settings.on("tabletDock") else { changed?(); return }
        Settings.store.set(["dockHides":Dock.hides,"recents":StageManager.hidesRecents.map { $0 ? 1:0 } ?? -1],forKey:"savedDesktop")
        Dock.hides=false
        StageManager.hidesRecents=false
        changed?()
    }
    private func leave() { keyboard.tablet=false; restoreDesktop(); changed?() }
    private func restoreDesktop() {
        guard let saved=Settings.store.dictionary(forKey:"savedDesktop") else {return}
        if let hides=saved["dockHides"] as? Bool { Dock.hides=hides }
        if let recents=saved["recents"] as? Int { StageManager.hidesRecents=recents<0 ? nil:recents==1 }
        Settings.store.removeObject(forKey:"savedDesktop")
    }

    // One deliberate transition around rotation and the Dock move.
    func rotate(_ degrees:Int) {
        guard !busy, let display=builtInDisplay() else {return}
        busy=true
        let from=Panel90.rotation
        trace("rotating \(from) to \(degrees)")
        if Settings.on("slide"), CGPreflightScreenCaptureAccess() {
            let size=CGDisplayBounds(display).size
            Task { @MainActor in
                let picture=await Self.snapshot(display)
                self.turn(from,degrees) {
                    if let picture=picture { self.slide(picture,size,from:from,to:degrees) }
                }
            }
        } else { turn(from,degrees) {} }
    }
    private func turn(_ from:Int,_ to:Int,then:@escaping()->Void) {
        DispatchQueue.global(qos:.userInitiated).async {
            var token:CGDisplayFadeReservationToken=0
            let faded=CGAcquireDisplayFadeReservation(8,&token) == .success
            if faded { CGDisplayFade(token,0.15,0,1,0,0,0,1) }
            let ok=Panel90.rotate(to)
            let limit=Date().addingTimeInterval(2.5)
            while ok, Panel90.rotation != to, Date()<limit { usleep(50_000) }
            let landed=Panel90.rotation==to
            DispatchQueue.main.sync {
                if landed { self.placeDock(to); then() }
            }
            usleep(150_000)
            if faded { CGDisplayFade(token,0.25,1,0,0,0,0,1); CGReleaseDisplayFadeReservation(token) }
            DispatchQueue.main.async {
                NSLog("RotomISH rotation %d to %d %@",from,to,landed ? "done":"failed")
                self.busy=false
                self.changed?()
            }
            if !landed { DispatchQueue.main.async { Settings.store.set(false,forKey:"autoRotate"); self.rotationNote("Rotation failed, so auto-rotate was turned off") } }
        }
    }
    // Only move a Dock that lives at the bottom normally. Any other layout is left alone.
    private func placeDock(_ rotation:Int) {
        if rotation==0 {
            if Settings.store.bool(forKey:"dockMoved") { Dock.edge = .bottom; Settings.store.set(false,forKey:"dockMoved") }
        } else if Settings.store.bool(forKey:"dockMoved") || Dock.edge == .bottom {
            Dock.edge=dockEdge(rotation)
            Settings.store.set(true,forKey:"dockMoved")
        }
    }
    private static func snapshot(_ display:CGDirectDisplayID) async -> CGImage? {
        guard let content=try? await SCShareableContent.current,
              let target=content.displays.first(where:{ $0.displayID==display }) else {return nil}
        let c=SCStreamConfiguration()
        c.width=target.width; c.height=target.height; c.showsCursor=false
        return try? await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:target,excludingWindows:[]),configuration:c)
    }
    private func slide(_ picture:CGImage,_ old:CGSize,from:Int,to:Int) {
        guard let screen=NSScreen.screens.first(where:{ ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value==builtInDisplay() }) else {return}
        let w=NSWindow(contentRect:screen.frame,styleMask:.borderless,backing:.buffered,defer:false)
        w.level = .screenSaver; w.isOpaque=false; w.backgroundColor = .clear; w.ignoresMouseEvents=true; w.isReleasedWhenClosed=false
        let view=NSView(frame:NSRect(origin:.zero,size:screen.frame.size)); view.wantsLayer=true
        w.contentView=view
        let layer=CALayer()
        layer.contents=picture
        layer.bounds=CGRect(origin:.zero,size:old)
        layer.position=CGPoint(x:screen.frame.width/2,y:screen.frame.height/2)
        view.layer?.addSublayer(layer)
        // The old picture starts where it physically was, then turns upright and clears.
        var delta=(to-from+360)%360; if delta>180 { delta-=360 }
        let turn=CABasicAnimation(keyPath:"transform.rotation.z")
        turn.fromValue = -Double(delta)*Double.pi/180; turn.toValue=0
        let clear=CABasicAnimation(keyPath:"opacity"); clear.fromValue=1; clear.toValue=0
        let group=CAAnimationGroup()
        group.animations=[turn,clear]; group.duration=0.45; group.beginTime=CACurrentMediaTime()+0.2
        group.fillMode = .both; group.isRemovedOnCompletion=false
        group.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
        layer.add(group,forKey:"slide")
        w.orderFrontRegardless(); cover=w
        DispatchQueue.main.asyncAfter(deadline:.now()+0.8) { w.orderOut(nil); if self.cover===w { self.cover=nil } }
    }

    func stop() {
        pause()
        keyboard.stop()
        input.active=false; input.stop()
        restoreDesktop()
        let sw=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("TabletSwitch"))
        if sw != 0 { IORegistryEntrySetCFProperties(sw,["TrackpadEnabled":true,"KeyboardEnabled":true] as CFDictionary); IOObjectRelease(sw) }
        if Panel90.rotation != 0 { _ = Panel90.rotate(0); placeDock(0) }
    }
}

// Locked means auto-rotate is off, so the button, the shortcut and the panel share one setting.
enum RotationLock {
    static var on:Bool { !Settings.on("autoRotate") }
    static func toggle() { Settings.store.set(on,forKey:"autoRotate") }
    static func symbol(_ locked:Bool)->String { locked ? "lock.fill":"lock.open.rotation" }
    static func text(_ locked:Bool)->String { locked ? "Rotation locked":"Auto-rotate on" }
    static let color=NSColor(srgbRed:0.95,green:0.45,blue:0,alpha:1)      // reads on light and dark menu bars
    // Locked is a solid orange lock. Unlocked is a template, so the menu bar picks black or white.
    static func menuImage(_ locked:Bool)->NSImage? {
        var size=NSImage.SymbolConfiguration(pointSize:15,weight:.medium)
        if locked { size=size.applying(.init(paletteColors:[color])) }
        let image=NSImage(systemSymbolName:symbol(locked),accessibilityDescription:text(locked))?.withSymbolConfiguration(size)
        image?.isTemplate = !locked
        return image
    }
    // The main icon carries the lock only when the lock has no icon of its own.
    static func besideMain(locked:Bool,iconShown:Bool)->Bool { locked && !iconShown }
    static func mainImage(_ name:String,_ description:String,lock:Bool)->NSImage? {
        guard let main=NSImage(systemSymbolName:name,accessibilityDescription:description) else {return nil}
        guard lock, let small=NSImage(systemSymbolName:"lock.fill",accessibilityDescription:nil)?
            .withSymbolConfiguration(.init(pointSize:10,weight:.bold)) else {return main}
        let a=main.size, b=small.size, height=max(a.height,b.height)
        let image=NSImage(size:NSSize(width:a.width+3+b.width,height:height),flipped:false) { _ in
            main.draw(in:NSRect(x:0,y:(height-a.height)/2,width:a.width,height:a.height))
            small.draw(in:NSRect(x:a.width+3,y:(height-b.height)/2,width:b.width,height:b.height))
            return true
        }
        image.isTemplate=true
        image.accessibilityDescription=description
        return image
    }

    // Control+Option+Command+R from any app. A system hot key, so it needs no permission.
    static func registerShortcut()->Bool {
        var kind=EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        guard InstallEventHandler(GetApplicationEventTarget(),{ _,_,_ in RotationLock.toggle(); return noErr },1,&kind,nil,nil)==noErr else {return false}
        var key:EventHotKeyRef?
        return RegisterEventHotKey(UInt32(kVK_ANSI_R),UInt32(controlKey|optionKey|cmdKey),
                                   EventHotKeyID(signature:0x526F746F,id:1),GetApplicationEventTarget(),0,&key)==noErr
    }
}

enum LoginItem {
    static var on:Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { NSLog("RotomISH login item: %@",error.localizedDescription) } }
    }
    // On by default. Asked for once, so switching it off later sticks.
    static func enableOnce() {
        guard Bundle.main.bundlePath.contains("/Applications/"), !Settings.store.bool(forKey:"loginItemOffered") else {return}
        on=true
        Settings.store.set(on,forKey:"loginItemOffered")
    }
}
func featureReport()->String {
    ["Dock control: \(Dock.available ? "yes, at \(Dock.edge.map { "\($0)" } ?? "?"), auto-hide \(Dock.hides)":"no")",
     "Brightness: \(Backlight.level.map { String(format:"%.2f",$0) } ?? "unavailable")",
     "Stage Manager hides recents: \(StageManager.hidesRecents.map(String.init) ?? "not set")",
     "Rotation: \(Panel90.rotation)",
     "Rotation lock: \(RotationLock.on ? "on":"off")",
     "Accessibility: \(AXIsProcessTrusted())",
     "Opens at login: \(LoginItem.on)"].joined(separator:"\n")
}
