// SPDX-License-Identifier: GPL-2.0-only
import Cocoa
import Carbon.HIToolbox
import IOKit.hid

// On-screen keyboard for tablet use. One file, so RotomISH can compile it in.
//
// It types with ordinary key events, so macOS does the rest: the Input menu picks the layout, and shortcuts,
// accents, dead keys, text replacement and other input methods work as they do with a real keyboard.
// It reads the touchscreen's own HID reports. VoodooI2C turns a touch into a click only 50 ms after the finger
// lifts, and drops the click when a second finger is down, so two-thumb typing would lose letters.
// Without those reports (no permission, no touchscreen) it falls back to normal clicks.

// MARK: Keys

enum KeyModifier:Int, CaseIterable {
    case shift,control,option,command
    var code:CGKeyCode { [56,59,58,55][rawValue] }
    var flag:CGEventFlags { [.maskShift,.maskControl,.maskAlternate,.maskCommand][rawValue] }
    var symbol:String { ["shift","control","option","command"][rawValue] }
}

enum KeyAction:Equatable {
    case character(CGKeyCode)               // label comes from the current macOS layout
    case special(CGKeyCode,String)          // key code, SF Symbol or plain text
    case modifier(KeyModifier)
    case caps,globe,lock,move,hide
    var code:CGKeyCode? {
        switch self { case .character(let c):return c; case .special(let c,_):return c; default:return nil }
    }
}

struct KeyCap:Equatable { let action:KeyAction; let rect:CGRect }

enum KeyLayout {
    static let units:CGFloat=15
    // Every row is 15 units wide.
    static func rows(globe:Bool,lock:Bool)->[[(KeyAction,CGFloat)]] {
        func plain(_ codes:[CGKeyCode])->[(KeyAction,CGFloat)] { codes.map { (.character($0),1) } }
        var bottom:[(KeyAction,CGFloat)]=[(.special(53,"esc"),1.1),(.modifier(.control),1.1),(.modifier(.option),1.1),(.modifier(.command),1.3)]
        let after:[(KeyAction,CGFloat)]=[(.special(123,"arrow.left"),0.9),(.special(126,"arrow.up"),0.9),(.special(125,"arrow.down"),0.9),(.special(124,"arrow.right"),0.9)]
            + (globe ? [(.globe,0.9)]:[]) + (lock ? [(.lock,0.9)]:[]) + [(.move,0.9),(.hide,1.1)]
        bottom.append((.special(49,""),units-(bottom+after).reduce(0) { $0+$1.1 }))
        return [
            plain([50,18,19,20,21,23,22,26,28,25,29,27,24])+[(.special(51,"delete.left"),2)],
            [(.special(48,"arrow.right.to.line"),1.5)]+plain([12,13,14,15,17,16,32,34,31,35,33,30])+[(.character(42),1.5)],
            [(.caps,1.75)]+plain([0,1,2,3,5,4,38,40,37,41,39])+[(.special(36,"return"),2.25)],
            [(.modifier(.shift),2.25)]+plain([6,7,8,9,11,45,46,43,47,44])+[(.modifier(.shift),2.75)],
            bottom+after]
    }
    static func caps(in area:CGRect,globe:Bool,lock:Bool)->[KeyCap] {
        let rows=rows(globe:globe,lock:lock), unit=area.width/units, height=area.height/CGFloat(rows.count)
        return rows.enumerated().flatMap { i,row->[KeyCap] in
            var x=area.minX
            return row.map { action,width in
                defer { x+=width*unit }
                return KeyCap(action:action,rect:CGRect(x:x,y:area.minY+CGFloat(i)*height,width:width*unit,height:height))
            }
        }
    }
    // Full width at the bottom or top of the usable screen: key-shaped keys, and never over 42% of the height.
    static let margin:CGFloat=8             // RotomISH's edge swipe owns the outer 6 points
    static func frame(in visible:CGRect,top:Bool)->CGRect {
        let row=min(visible.width/units*0.92,visible.height*0.42/5)
        let height=(row*5+margin*2).rounded()
        return CGRect(x:visible.minX,y:top ? visible.maxY-height:visible.minY,width:visible.width,height:height)
    }
}

// MARK: Modifiers

// Tap: applies to the next key. Double tap: stays on. Hold with another finger: works like a real one.
struct StickyModifiers {
    enum State { case off,held,once,locked }
    enum Change:Equatable { case down(KeyModifier),up(KeyModifier) }
    static let doubleTap=0.4
    private var states=[State](repeating:.off,count:KeyModifier.allCases.count)
    private var used=[Bool](repeating:false,count:KeyModifier.allCases.count)
    private var tapped=[Double](repeating:-10,count:KeyModifier.allCases.count)
    var caps=false

    subscript(_ m:KeyModifier)->State { states[m.rawValue] }
    var flags:CGEventFlags {
        KeyModifier.allCases.reduce(into:CGEventFlags()) { if self[$1] != .off { $0.insert($1.flag) } }
    }
    mutating func press(_ m:KeyModifier,at now:Double)->[Change] {
        let i=m.rawValue
        switch states[i] {
        case .off:
            states[i] = .held; used[i]=false
            return [.down(m)]
        case .once where now-tapped[i]<=Self.doubleTap:
            states[i] = .locked
            return []
        case .once,.locked:
            states[i] = .off
            return [.up(m)]
        case .held:return []
        }
    }
    mutating func release(_ m:KeyModifier,at now:Double)->[Change] {
        let i=m.rawValue
        guard states[i] == .held else {return []}
        if used[i] { states[i] = .off; return [.up(m)] }
        states[i] = .once; tapped[i]=now
        return []
    }
    // Call after a normal key went down. A one-shot modifier is spent at once, so the next key is plain
    // even if this one has not been let go yet.
    mutating func spend()->[Change] {
        KeyModifier.allCases.compactMap { m in
            if self[m] == .held { used[m.rawValue]=true }
            guard self[m] == .once else {return nil}
            states[m.rawValue] = .off
            return .up(m)
        }
    }
    mutating func clear()->[Change] {
        let on=KeyModifier.allCases.filter { self[$0] != .off }
        states=states.map { _ in .off }
        return on.map { .up($0) }
    }
}

// MARK: macOS keyboard layout

enum InputSource {
    private static func property(_ s:TISInputSource,_ key:CFString)->AnyObject? {
        TISGetInputSourceProperty(s,key).map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
    }
    static func enabled()->[TISInputSource] {
        let filter=[kTISPropertyInputSourceCategory as String:kTISCategoryKeyboardInputSource as Any,
                    kTISPropertyInputSourceIsSelectCapable as String:true] as CFDictionary
        return TISCreateInputSourceList(filter,false)?.takeRetainedValue() as? [TISInputSource] ?? []
    }
    static func next() {
        let all=enabled()
        guard all.count>1, let now=TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {return}
        let id=property(now,kTISPropertyInputSourceID) as? String
        let i=all.firstIndex { property($0,kTISPropertyInputSourceID) as? String==id } ?? -1
        TISSelectInputSource(all[(i+1)%all.count])
    }
    // What this key types right now, for the label.
    static func text(_ code:CGKeyCode,shift:Bool,option:Bool)->String {
        guard let source=TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let data=property(source,kTISPropertyUnicodeKeyLayoutData) as? Data else {return ""}
        var dead:UInt32=0, count=0, out=[UniChar](repeating:0,count:4)
        let state=UInt32(((shift ? shiftKey:0)|(option ? optionKey:0))>>8)
        let status=data.withUnsafeBytes {
            UCKeyTranslate($0.baseAddress!.assumingMemoryBound(to:UCKeyboardLayout.self),code,UInt16(kUCKeyActionDisplay),state,
                           UInt32(LMGetKbdType()),OptionBits(1<<kUCKeyTranslateNoDeadKeysBit),&dead,4,&count,&out)
        }
        return status==noErr ? String(utf16CodeUnits:out,count:count):""
    }
}

// MARK: Typing

final class KeySender {
    private let source=CGEventSource(stateID:.hidSystemState)
    private(set) var posted=0               // how many, never which
    static var allowed:Bool { AXIsProcessTrusted() }
    // Real arrow keys carry these two flags, and some apps check them.
    static func extra(_ code:CGKeyCode)->CGEventFlags { (123...126).contains(code) ? [.maskNumericPad,.maskSecondaryFn]:[] }
    func key(_ code:CGKeyCode,down:Bool,flags:CGEventFlags,again:Bool=false) {
        guard let e=CGEvent(keyboardEventSource:source,virtualKey:code,keyDown:down) else {return}
        e.flags=flags.union(Self.extra(code))
        if again { e.setIntegerValueField(.keyboardEventAutorepeat,value:1) }
        e.post(tap:.cgSessionEventTap)
        posted+=1
    }
}

// MARK: Touchscreen

// One touch reaches the keyboard twice: as a finger, and as a click about 50 ms after the finger lifts.
// The click is dropped only if that finger really pressed a key here. In every other case the click must type.
struct ClickGuard {
    static let window=0.4
    private var down:Set<Int>=[]
    private var lifted = -Double.infinity
    mutating func accepted(_ id:Int) { down.insert(id) }
    mutating func up(_ id:Int,at now:Double) { if down.remove(id) != nil { lifted=now } }
    // A held finger keeps reporting. Without fresh reports its lift was lost, and it must not block clicks for good.
    func drops(at now:Double,lastReport:Double)->Bool {
        now-lifted<Self.window || (!down.isEmpty && now-lastReport<Self.window)
    }
}

// Follows fingers in the touchscreen's reports. Open only while the keyboard is on screen.
final class TouchReader {
    enum Phase { case down,move,up }
    struct Slot { var tip=false, id=0, x=0.0, y=0.0 }
    private enum Part { case tip,id,x,y }

    // Turns whole frames of finger slots into down, move and up. No side effects, so it can be tested.
    struct Tracker {
        private(set) var active:[Int:CGPoint]=[:]
        mutating func frame(_ slots:[Slot])->[(Phase,Int,CGPoint)] {
            let now=Dictionary(slots.filter(\.tip).map { ($0.id,CGPoint(x:$0.x,y:$0.y)) },uniquingKeysWith:{ a,_ in a })
            var out=active.keys.filter { now[$0]==nil }.sorted().map { (Phase.up,$0,active[$0]!) }
            for (id,p) in now.sorted(by:{ $0.key<$1.key }) {
                if active[id]==nil { out.append((.down,id,p)) } else if active[id] != p { out.append((.move,id,p)) }
            }
            active=now
            return out
        }
    }

    var onTouch:((Phase,Int,CGPoint)->Void)?        // point is 0...1 on the unrotated panel, from its top left
    var asks=true                                   // may ask macOS for Input Monitoring, once per run
    private var asked=false
    private(set) var problem="not started"
    private(set) var lastSeen=0.0
    private(set) var reports=0
    var working:Bool { manager != nil && !slots.isEmpty }
    private(set) var refused=false                  // macOS said no, so a new permission can help
    private var manager:IOHIDManager?
    private var parts:[IOHIDElementCookie:(slot:Int,part:Part)]=[:]
    private var slots:[Slot]=[]
    private var hasIDs=false, hasClock=false
    private var tracker=Tracker()
    private var stamp:UInt64=0
    private var pending=false
    private var watchdog:Timer?

    func start() {
        guard manager==nil else {return}
        let m=IOHIDManagerCreate(kCFAllocatorDefault,IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m,[kIOHIDPrimaryUsagePageKey:kHIDPage_Digitizer,kIOHIDPrimaryUsageKey:kHIDUsage_Dig_TouchScreen] as CFDictionary)
        let me=Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(m,{ context,_,_,value in
            Unmanaged<TouchReader>.fromOpaque(context!).takeUnretainedValue().receive(value)
        },me)
        IOHIDManagerScheduleWithRunLoop(m,CFRunLoopGetMain(),CFRunLoopMode.commonModes.rawValue)
        let result=IOHIDManagerOpen(m,IOOptionBits(kIOHIDOptionsTypeNone))
        refused=result==kIOReturnNotPermitted
        guard result==kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(m,CFRunLoopGetMain(),CFRunLoopMode.commonModes.rawValue)
            problem=result==kIOReturnNotPermitted ? "needs Input Monitoring":String(format:"open failed 0x%08x",UInt32(bitPattern:result))
            trace("touchscreen not opened: \(problem)")
            if result==kIOReturnNotPermitted, asks, !asked { asked=true; _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
            return
        }
        manager=m
        let devices=IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice> ?? []
        for d in devices where slots.isEmpty { learn(d) }
        problem=slots.isEmpty ? "no touchscreen found":""
        trace("touchscreen reports on, \(devices.count) devices, \(elementReport())")
    }
    func stop() {
        guard let m=manager else {return}
        IOHIDManagerUnscheduleFromRunLoop(m,CFRunLoopGetMain(),CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(m,IOOptionBits(kIOHIDOptionsTypeNone))
        manager=nil
        liftAll()
        parts=[:]; slots=[]; stamp=0
        problem="stopped"
    }
    private func learn(_ device:IOHIDDevice) {
        let elements=IOHIDDeviceCopyMatchingElements(device,nil,IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] ?? []
        for tip in elements where Self.usage(tip)==(kHIDPage_Digitizer,kHIDUsage_Dig_TipSwitch) {
            // Only fingers. A pen collection has a tip switch too.
            guard let finger=IOHIDElementGetParent(tip), Self.usage(finger)==(kHIDPage_Digitizer,kHIDUsage_Dig_Finger) else {continue}
            var found:[(IOHIDElementCookie,Part)]=[(IOHIDElementGetCookie(tip),.tip)]
            for e in IOHIDElementGetChildren(finger) as? [IOHIDElement] ?? [] {
                switch Self.usage(e) {
                case (kHIDPage_GenericDesktop,kHIDUsage_GD_X):found.append((IOHIDElementGetCookie(e),.x))
                case (kHIDPage_GenericDesktop,kHIDUsage_GD_Y):found.append((IOHIDElementGetCookie(e),.y))
                case (kHIDPage_Digitizer,kHIDUsage_Dig_ContactIdentifier):found.append((IOHIDElementGetCookie(e),.id)); hasIDs=true
                default:break
                }
            }
            for (cookie,part) in found { parts[cookie]=(slots.count,part) }
            slots.append(Slot(id:slots.count))
        }
        hasClock=elements.contains { Self.usage($0)==(kHIDPage_Digitizer,kHIDUsage_Dig_RelativeScanTime) }
    }
    private static func usage(_ e:IOHIDElement)->(Int,Int) { (Int(IOHIDElementGetUsagePage(e)),Int(IOHIDElementGetUsage(e))) }

    private func receive(_ value:IOHIDValue) {
        // All values of one report share a time stamp. A new one means the previous report is complete.
        let t=IOHIDValueGetTimeStamp(value)
        if t != stamp { if pending { flush() }; stamp=t }
        lastSeen=ProcessInfo.processInfo.systemUptime
        let element=IOHIDValueGetElement(value)
        if let (slot,part)=parts[IOHIDElementGetCookie(element)] {
            let raw=IOHIDValueGetIntegerValue(value)
            let low=IOHIDElementGetLogicalMin(element), high=IOHIDElementGetLogicalMax(element)
            let part01=high>low ? Double(raw-low)/Double(high-low):0
            switch part {
            case .tip:slots[slot].tip=raw != 0
            case .id:slots[slot].id=raw
            case .x:slots[slot].x=part01
            case .y:slots[slot].y=part01
            }
        }
        guard !pending else {return}
        pending=true
        DispatchQueue.main.async { [weak self] in self?.flush() }
    }
    private func flush() {
        guard pending else {return}
        pending=false
        reports+=1
        for (phase,id,p) in tracker.frame(slots) { onTouch?(phase,id,p) }
        watch()
    }
    // The scan clock ticks in every report, so silence means the lift was lost. Never leave a key stuck down.
    private func watch() {
        guard hasClock, !tracker.active.isEmpty else { watchdog?.invalidate(); watchdog=nil; return }
        guard watchdog==nil else {return}
        let t=Timer(timeInterval:0.05,repeats:true) { [weak self] _ in
            guard let self=self, ProcessInfo.processInfo.systemUptime-self.lastSeen>0.15 else {return}
            self.liftAll()
        }
        RunLoop.main.add(t,forMode:.common)
        watchdog=t
    }
    private func liftAll() {
        pending=false
        for i in slots.indices { slots[i].tip=false }
        for (phase,id,p) in tracker.frame([]) { onTouch?(phase,id,p) }
        watchdog?.invalidate(); watchdog=nil
    }
    // Same turn the VoodooI2C driver makes (swap, then invert), so a finger lands where the pointer does.
    static func turn(_ p:CGPoint,_ rotation:Int)->CGPoint {
        switch rotation {
        case 90:return CGPoint(x:1-p.y,y:p.x)
        case 180:return CGPoint(x:1-p.x,y:1-p.y)
        case 270:return CGPoint(x:p.y,y:1-p.x)
        default:return p
        }
    }
    func elementReport()->String { "\(slots.count) finger slots, contact IDs \(hasIDs), scan clock \(hasClock)\(problem.isEmpty ? "":", "+problem)" }
}

// MARK: Following the text field

// Watches which control has the focus in the front app, through Accessibility.
final class FocusWatcher {
    struct Focus { let editable:Bool; let caret:CGRect? }       // caret in top-left screen coordinates
    var onChange:((Focus)->Void)?
    var fields=true                                             // false: only the window matters
    private var observer:AXObserver?
    private var token:NSObjectProtocol?
    private var app:AXUIElement?
    static let roles:Set<String>=[kAXTextFieldRole,kAXTextAreaRole,kAXComboBoxRole]

    func start() {
        guard token==nil else {return}
        token=NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main) { [weak self] n in
            self?.follow(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
        follow(NSWorkspace.shared.frontmostApplication)
    }
    func stop() {
        if let t=token { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        token=nil
        unfollow()
    }
    private func unfollow() {
        if let o=observer { CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(o),.commonModes) }
        observer=nil; app=nil
    }
    private func follow(_ running:NSRunningApplication?) {
        unfollow()
        guard let pid=running?.processIdentifier, pid != getpid(), AXIsProcessTrusted() else {return}
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.25)            // a hung app must not hang the keyboard
        // Electron apps describe their text fields only when asked. Others ignore this.
        if fields { AXUIElementSetAttributeValue(app,"AXManualAccessibility" as CFString,kCFBooleanTrue) }
        var made:AXObserver?
        guard AXObserverCreate(pid,{ _,_,_,context in
            Unmanaged<FocusWatcher>.fromOpaque(context!).takeUnretainedValue().report()
        },&made) == .success, let o=made else {return}
        for name in [kAXFocusedUIElementChangedNotification,kAXFocusedWindowChangedNotification] {
            AXObserverAddNotification(o,app,name as CFString,Unmanaged.passUnretained(self).toOpaque())
        }
        CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(o),.commonModes)
        observer=o; self.app=app
        report()
    }
    private func value(_ e:AXUIElement,_ key:String)->CFTypeRef? {
        var v:CFTypeRef?
        return AXUIElementCopyAttributeValue(e,key as CFString,&v) == .success ? v:nil
    }
    func current()->Focus {
        guard let app=app, let v=value(app,kAXFocusedUIElementAttribute), CFGetTypeID(v)==AXUIElementGetTypeID() else {return Focus(editable:false,caret:nil)}
        let e=v as! AXUIElement
        guard let role=value(e,kAXRoleAttribute) as? String else {return Focus(editable:false,caret:nil)}
        // The role is one of Apple's fixed words. An app may invent its own, and that one is not logged.
        trace("focus on \(Self.roles.contains(role) ? "text field, \(role)":"something else")")
        guard Self.roles.contains(role) else {return Focus(editable:false,caret:nil)}
        return Focus(editable:true,caret:caret(e))
    }
    func window()->AccessibilityWindow? {
        guard let app=app, let v=value(app,kAXFocusedWindowAttribute), CFGetTypeID(v)==AXUIElementGetTypeID() else {return nil}
        return AccessibilityWindow(v as! AXUIElement)
    }
    private func report() { onChange?(current()) }
    // The caret if the app says where it is, or else the whole field when it is small.
    private func caret(_ e:AXUIElement)->CGRect? {
        if let range=value(e,kAXSelectedTextRangeAttribute) {
            var v:CFTypeRef?, r=CGRect.zero
            if AXUIElementCopyParameterizedAttributeValue(e,kAXBoundsForRangeParameterizedAttribute as CFString,range,&v) == .success,
               let v=v, CFGetTypeID(v)==AXValueGetTypeID(), AXValueGetValue(v as! AXValue,.cgRect,&r), r.height>0 {return r}
        }
        guard let p=value(e,kAXPositionAttribute), CFGetTypeID(p)==AXValueGetTypeID(),
              let s=value(e,kAXSizeAttribute), CFGetTypeID(s)==AXValueGetTypeID() else {return nil}
        var origin=CGPoint.zero, size=CGSize.zero
        guard AXValueGetValue(p as! AXValue,.cgPoint,&origin), AXValueGetValue(s as! AXValue,.cgSize,&size), size.height<200 else {return nil}
        return CGRect(origin:origin,size:size)
    }
}

// MARK: Making room

// Accessibility counts from the top left of the first screen, Cocoa from its bottom left. The same sum converts both ways.
// Everything in this section is top-left.
struct Room:Equatable { let screen:CGRect, usable:CGRect, board:CGRect }       // board is the keyboard

enum Fit {
    static func flip(_ r:CGRect,_ firstScreenHeight:CGFloat)->CGRect {
        CGRect(x:r.minX,y:firstScreenHeight-r.maxY,width:r.width,height:r.height)
    }
    static func near(_ a:CGRect,_ b:CGRect)->Bool {
        abs(a.minX-b.minX)<=2 && abs(a.minY-b.minY)<=2 && abs(a.width-b.width)<=2 && abs(a.height-b.height)<=2
    }
    static func covered(_ w:CGRect,_ room:Room)->Bool {
        let i=w.intersection(room.board)
        return !i.isNull && i.width>2 && i.height>2
    }
    static func free(_ room:Room)->CGRect {
        let u=room.usable, top=room.board.midY<u.midY
        let from=top ? max(u.minY,room.board.maxY):u.minY, to=top ? u.maxY:min(u.maxY,room.board.minY)
        return CGRect(x:u.minX,y:from,width:u.width,height:max(0,to-from))
    }
    // Where the window should go, or nil if it is clear already. Moved if that is enough, else made shorter.
    static func target(_ w:CGRect,_ room:Room)->CGRect? {
        guard covered(w,room) else {return nil}
        let f=free(room), height=min(w.height,f.height)
        return CGRect(x:w.minX,y:min(max(w.minY,f.minY),f.maxY-height),width:w.width,height:height)
    }
    // For a window that would not get short enough: as far from the keyboard as it can go without leaving the screen.
    static func away(_ w:CGRect,_ room:Room)->CGPoint {
        let u=room.usable, top=room.board.midY<u.midY
        return CGPoint(x:w.minX,y:top ? max(u.minY,u.maxY-w.height):u.minY)
    }
    static func clamp(_ w:CGRect,_ u:CGRect)->CGRect {
        let width=min(w.width,u.width), height=min(w.height,u.height)
        return CGRect(x:min(max(w.minX,u.minX),u.maxX-width),y:min(max(w.minY,u.minY),u.maxY-height),width:width,height:height)
    }
    // Where a window goes back to, or nil if the user moved it. macOS moves windows itself when the screen turns,
    // so after a turn the position proves nothing.
    static func back(now:CGRect,left:CGRect,leftOn:CGRect,original:CGRect,home:CGRect,screen:CGRect,usable:CGRect)->CGRect? {
        if leftOn==screen, !near(now,left) {return nil}
        return home==screen ? original:clamp(original,usable)
    }
    // Two apps sharing a full screen: neither is as wide as the screen.
    static func split(_ w:CGRect,_ screen:CGRect)->Bool { w.width<screen.width-2 }
}

// One full screen window that has to leave full screen to make room, and go back later.
struct FullScreenTrip {
    static let limit=2.0, pause=1.5
    enum State:Equatable { case leaving(Double),out,stuck(Double),waiting(Double),returning(Double),over }
    enum Look { case full,windowed(still:Bool),busy,gone }
    enum Event { case look(Look),opened,closed(urgent:Bool),field }
    enum Action:Equatable { case none,fit,refused,goBack,returned,forget }
    private(set) var state:State
    private var closedAt:Double?, urgent=false          // the keyboard closed while the window was still leaving
    private var failed=false, reopened=false            // while returning
    init(at now:Double) { state = .leaving(now) }
    var moving:Bool { switch state { case .leaving,.returning:return true; default:return false } }
    func needsLook(at now:Double)->Bool {
        switch state { case .leaving,.waiting,.returning:return true; case .stuck(let t):return now-t<10; case .out,.over:return false }
    }

    mutating func handle(_ event:Event,at now:Double)->Action {
        if case .look(.gone)=event { state = .over; return .forget }
        switch (state,event) {
        case (.leaving(let t),.look(let look)):
            var ready=false
            if case .windowed(let still)=look { ready=still || now-t>Self.limit }
            if ready { return landed(at:now) }
            guard now-t>Self.limit else {return .none}
            state=closedAt==nil ? .stuck(now):.waiting(now)     // it may still get out late
            return closedAt==nil ? .refused:.none
        case (.stuck,.look(.windowed(still:true))):return landed(at:now)
        case (.leaving,.closed(let hurry)):closedAt=now; urgent=urgent || hurry; return .none
        case (.leaving,.opened):closedAt=nil; urgent=false; return .none
        case (.out,.closed(let hurry)),(.stuck,.closed(let hurry)):
            state=hurry ? .returning(now):.waiting(now)
            return hurry ? .goBack:.none
        case (.waiting,.closed(urgent:true)):state = .returning(now); return .goBack
        case (.waiting,.opened):state = .out; return .none
        case (.waiting,.field):state = .waiting(now); return .none
        case (.waiting,.look(.full)):state = .over; return .forget          // it never left, or someone put it back
        case (.waiting(let t),.look(.windowed)):
            guard now-t>=Self.pause else {return .none}
            state = .returning(now)
            return .goBack
        case (.returning(let t),.look(let look)):
            if case .full=look { state = .over; return .returned }
            guard now-t>Self.limit else {return .none}
            if reopened { reopened=false; state = .out; return .fit }
            if failed { state = .over; return .refused }
            failed=true                                 // macOS refuses while the screen is locked, so there is a second try
            state = .waiting(now)
            return .none
        case (.returning,.opened):reopened=true; return .none
        case (.returning,.closed):reopened=false; return .none
        default:return .none
        }
    }
    private mutating func landed(at now:Double)->Action {
        guard let t=closedAt else { state = .out; return .fit }
        closedAt=nil
        if urgent { state = .returning(now); return .goBack }
        state = .waiting(t)
        return .none
    }
}

// A window as the fitter sees it, so the tests can use a made-up one.
protocol FitWindow:AnyObject {
    func same(_ other:FitWindow)->Bool
    func frame()->FitLook
    func full()->Bool?                  // nil: the app did not answer
    func setFull(_ on:Bool)
    func place(_ r:CGRect)              // position, size, position
    func move(_ p:CGPoint)
    var movable:Bool { get }
}
enum FitLook { case at(CGRect),busy,gone }

final class AccessibilityWindow:FitWindow {
    static let fullScreen="AXFullScreen"
    private let e:AXUIElement
    init(_ e:AXUIElement) { self.e=e; AXUIElementSetMessagingTimeout(e,0.25) }
    func same(_ other:FitWindow)->Bool { (other as? AccessibilityWindow).map { CFEqual($0.e,e) } ?? false }
    private func read(_ key:String)->(CFTypeRef?,AXError) {
        var v:CFTypeRef?
        let r=AXUIElementCopyAttributeValue(e,key as CFString,&v)
        return (r == .success ? v:nil,r)
    }
    func frame()->FitLook {
        var p=CGPoint.zero, s=CGSize.zero
        let (a,first)=read(kAXPositionAttribute)
        guard first == .success else {return lost(first)}
        let (b,second)=read(kAXSizeAttribute)
        guard second == .success else {return lost(second)}
        guard let a=a, let b=b, CFGetTypeID(a)==AXValueGetTypeID(), CFGetTypeID(b)==AXValueGetTypeID(),
              AXValueGetValue(a as! AXValue,.cgPoint,&p), AXValueGetValue(b as! AXValue,.cgSize,&s) else {return .gone}
        return .at(CGRect(origin:p,size:s))
    }
    private func lost(_ r:AXError)->FitLook {
        var pid:pid_t=0
        guard r == .cannotComplete, AXUIElementGetPid(e,&pid) == .success, kill(pid,0)==0 || errno != ESRCH else {return .gone}
        return .busy
    }
    func full()->Bool? {
        let (v,r)=read(Self.fullScreen)
        return r == .cannotComplete ? nil:(v as? Bool ?? false)
    }
    func setFull(_ on:Bool) { AXUIElementSetAttributeValue(e,Self.fullScreen as CFString,on as CFBoolean) }
    private func set(_ p:CGPoint)->Bool {
        var p=p
        guard let v=AXValueCreate(.cgPoint,&p) else {return false}
        return AXUIElementSetAttributeValue(e,kAXPositionAttribute as CFString,v) != .cannotComplete
    }
    // Never while it is full screen, see leave(). A hung app costs one time-out, not three.
    func place(_ r:CGRect) {
        var s=r.size
        guard full()==false, set(r.origin), let v=AXValueCreate(.cgSize,&s),
              AXUIElementSetAttributeValue(e,kAXSizeAttribute as CFString,v) != .cannotComplete else {return}
        _ = set(r.origin)
    }
    func move(_ p:CGPoint) { if full()==false { _ = set(p) } }
    // Real windows only: no sheets, no minimized ones, nothing that is fixed in place.
    var movable:Bool {
        guard read(kAXRoleAttribute).0 as? String==kAXWindowRole, read(kAXMinimizedAttribute).0 as? Bool != true else {return false}
        var ok:DarwinBoolean=false
        return AXUIElementIsAttributeSettable(e,kAXPositionAttribute as CFString,&ok) == .success && ok.boolValue
    }
}

// Moves windows out of the keyboard's way and puts them back afterwards. Each window is fitted once for each place
// the keyboard takes, so the user can still drag it where they like.
final class WindowFitter {
    private final class Entry {
        let window:FitWindow
        var original:CGRect, home:CGRect        // before we touched it, and the screen it was on
        var left:CGRect, leftOn:CGRect          // where we left it
        var board:CGRect                        // the keyboard it was fitted to
        var changed=false
        var asked=CGFloat.infinity              // the height we last asked for
        var landed=false                        // out of full screen, with its own frame known
        var done=false
        var trip:FullScreenTrip?
        var settle:Double?, refit:Double?, putBack:Double?, quiet=0.0, tries=0
        var seen:CGRect?
        init(_ w:FitWindow,_ f:CGRect,_ room:Room) { window=w; original=f; left=f; home=room.screen; leftOn=room.screen; board=room.board }
    }
    static let settling=0.3, calm=1.0
    var room:()->Room?={ nil }                  // now, and nil without a screen
    var settled:(()->Void)?                     // a window got its final frame
    var calmed:(()->Void)?                      // a full screen change and its focus events are over
    var clock:()->Double={ ProcessInfo.processInfo.systemUptime }
    var locked:()->Bool={ (CGSessionCopyCurrentDictionary() as? [String:Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false || CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    var ticks=true                              // the tests call pump() themselves
    private(set) var fitted=0, restored=0, refused=0, exits=0, returns=0
    private var entries:[Entry]=[]              // the one focused last comes last
    private var open=false
    private var calmAt:Double?
    private var timer:Timer?
    var counts:String { "fitted \(fitted), restored \(restored), refused \(refused), full screen exits \(exits), returns \(returns)" }
    // Changing Space moves the focus around. Nothing should react to that.
    var inMotion:Bool { calmAt != nil || moving }
    private var moving:Bool { entries.contains { $0.trip?.moving==true } }

    func opened() {
        open=true
        let now=clock()
        for e in entries { e.putBack=nil; e.tries=0; if e.trip != nil { send(e,.opened,now) } }
        schedule()
    }
    // True if the window's frame is still being worked on.
    func focus(_ window:FitWindow)->Bool {
        guard open, let room=room() else {return false}
        if let i=entries.firstIndex(where:{ $0.window.same(window) }) {
            let e=entries.remove(at:i)
            entries.append(e)
            if e.trip?.moving != true, e.board != room.board { fit(e,room) }
            return e.settle != nil || e.refit != nil || e.trip?.moving==true
        }
        if inMotion {return true}                   // calmed() asks again
        guard case .at(let f)=window.frame(), room.screen.contains(CGPoint(x:f.midX,y:f.midY)), let full=window.full() else {return false}
        if full {
            if Fit.split(f,room.screen) {return false}
        } else if !window.movable {return false}
        let e=Entry(window,f,room)
        entries.append(e)
        if full { leave(e) } else { fit(e,room) }
        return e.settle != nil || e.trip != nil
    }
    // The delay lets macOS finish its own window moves after the screen turned.
    func boardMoved(after delay:Double) {
        guard open else {return}
        for e in entries where e.trip?.moving != true { e.refit=clock()+delay }
        schedule()
    }
    // The screen woke or was unlocked: windows that could not return to full screen get their pause again, then return.
    func unlocked() { fieldFocused(); schedule() }
    func fieldFocused() { for e in entries where e.trip != nil { send(e,.field,clock()) } }
    // Urgent: the display sleeps or the app quits, so nothing waits.
    func closed(urgent:Bool) {
        open=false
        let now=clock()
        for e in entries {
            // Not settled yet, so the app may have adjusted the frame since. That was not the user.
            if e.settle != nil, case .at(let f)=e.window.frame() { e.left=f }
            e.settle=nil; e.refit=nil
            if e.trip != nil { send(e,.closed(urgent:urgent),now) } else { putBack(e,now) }
        }
        tidy()
        schedule()
    }
    // Only when quitting: a window that is just leaving full screen gets a moment to finish.
    func finish() {
        let end=clock()+1.2
        while clock()<end, entries.contains(where:{ $0.putBack != nil || Self.leaving($0) }) { usleep(50_000); pump() }
        timer?.invalidate(); timer=nil
    }
    private static func leaving(_ e:Entry)->Bool { if case .leaving?=e.trip?.state {return true}; return false }

    // MARK: one window

    // Never resize a window that is still full screen. macOS 26 offers it, but in our own test window setting the size
    // through its accessibility interface raised an exception inside AppKit and crashed the app.
    private func leave(_ e:Entry) {
        e.trip=FullScreenTrip(at:clock())
        exits+=1
        trace("window leaves full screen")
        e.window.setFull(false)
        schedule()
    }
    private func fit(_ e:Entry,_ room:Room) {
        e.refit=nil
        guard case .at(let now)=e.window.frame() else {
            if e.tries<3 { e.tries+=1; e.refit=clock()+1; schedule() }
            return
        }
        e.tries=0
        let moved=e.leftOn==room.screen && !Fit.near(now,e.left)        // by the user, so this is its place now
        if moved || !e.changed { e.original=now; e.home=room.screen; e.changed=false }
        e.board=room.board; e.leftOn=room.screen
        let base=e.home==room.screen ? e.original:Fit.clamp(e.original,room.usable)
        let goal=Fit.target(base,room) ?? base
        trace("window at \(box(now)), keyboard \(box(room.board)), wanted \(box(goal))")
        guard !Fit.near(goal,now) else { e.left=now; return }
        e.window.place(goal)
        e.changed=true; e.left=goal; e.asked=goal.height
        if case .at(let f)=e.window.frame() { e.left=f }
        e.settle=clock()+Self.settling
        schedule()
    }
    // Some apps answer first and resize later, so the result counts only after a moment.
    private func settle(_ e:Entry,_ room:Room) {
        guard case .at(var f)=e.window.frame() else { e.settle=nil; refused+=1; settled?(); return }
        e.settle=nil
        // Taller than asked, it lies under the keyboard or hangs off the screen.
        let hangs=f.height>e.asked+2 && f.maxY>room.usable.maxY+2
        if Fit.covered(f,room) || hangs {
            e.window.move(Fit.away(f,room))
            if case .at(let g)=e.window.frame() { f=g }
        }
        e.left=f
        if Fit.covered(f,room) { refused+=1 } else { fitted+=1 }
        trace("window settled at \(box(f)), still covered \(Fit.covered(f,room))")
        settled?()
    }
    private func putBack(_ e:Entry,_ now:Double) {
        e.putBack=nil
        guard e.changed, let room=room() else {return}
        switch e.window.frame() {
        case .gone:return
        case .busy:if e.tries<3 { e.tries+=1; e.putBack=now+1 }
        case .at(let f):
            guard let goal=home(e,f,room) else {return}
            if !Fit.near(f,goal) { e.window.place(goal) }
            restored+=1
            trace("window put back from \(box(f)) to \(box(goal))")
        }
    }
    private func home(_ e:Entry,_ now:CGRect,_ room:Room)->CGRect? {
        Fit.back(now:now,left:e.left,leftOn:e.leftOn,original:e.original,home:e.home,screen:room.screen,usable:room.usable)
    }
    private func send(_ e:Entry,_ event:FullScreenTrip.Event,_ now:Double) {
        guard let action=e.trip?.handle(event,at:now) else {return}
        if action != .none { trace("full screen step: \(action)") }
        switch action {
        case .none:break
        case .fit:
            // It has a new frame outside full screen. That is the one to come back to.
            guard let room=room(), case .at(let f)=e.window.frame() else { settled?(); break }
            e.original=f; e.left=f; e.home=room.screen; e.leftOn=room.screen; e.landed=true
            fit(e,room)
            if e.settle==nil { settled?() }
        case .refused:refused+=1; settled?()
        case .goBack:
            guard let room=room(), case .at(let f)=e.window.frame() else { e.done=true; break }
            if e.landed {
                guard let goal=home(e,f,room) else { e.done=true; break }       // the user moved it: let it be
                if !Fit.near(f,goal) { e.window.place(goal); restored+=1 }
                e.left=goal; e.leftOn=room.screen; e.board = .null       // fits again if the keyboard opens before it returned
            }
            e.window.setFull(true)
        case .returned:returns+=1; e.done=true
        case .forget:e.done=true
        }
        // Forgotten, so that a keyboard opened meanwhile starts afresh with this window.
        if e.done || e.trip?.state == .over { e.done=true; e.trip=nil }
    }

    // MARK: time

    func pump() {
        let now=clock(), wasMoving=moving
        for e in entries {
            guard now>=e.quiet else {continue}
            if let t=e.putBack, now>=t { putBack(e,now) }
            if let t=e.refit, now>=t, let room=room() { fit(e,room) }
            if let t=e.settle, now>=t, let room=room() { settle(e,room) }
            guard let trip=e.trip, trip.needsLook(at:now) else {continue}
            // One Space change at a time. macOS drops a second one.
            if case .waiting=trip.state, moving || calmAt != nil || locked() {continue}
            send(e,.look(look(e,now)),now)
        }
        if moving { calmAt=nil } else if wasMoving { calmAt=now+Self.calm }
        tidy()
        if let t=calmAt, now>=t { calmAt=nil; calmed?() }
        schedule()
    }
    private func look(_ e:Entry,_ now:Double)->FullScreenTrip.Look {
        guard let full=e.window.full() else { e.quiet=now+0.5; return .busy }       // don't let a hung app slow the keys down
        switch e.window.frame() {
        case .gone:return .gone
        case .busy:e.quiet=now+0.5; return .busy
        case .at(let f):
            defer { e.seen=f }
            return full ? .full:.windowed(still:e.seen==f)
        }
    }
    private func tidy() {
        entries.removeAll { $0.done || (!open && $0.trip==nil && $0.putBack==nil) }
    }
    private func schedule() {
        let now=clock()
        let busy=calmAt != nil || entries.contains { e in
            if e.settle != nil || e.refit != nil || e.putBack != nil {return true}
            guard let trip=e.trip, trip.needsLook(at:now) else {return false}
            if case .waiting=trip.state {return !locked()}          // unlocked() goes on with these
            return true
        }
        if !busy || !ticks { timer?.invalidate(); timer=nil; return }
        guard timer==nil else {return}
        let t=Timer(timeInterval:0.1,repeats:true) { [weak self] _ in self?.pump() }
        RunLoop.main.add(t,forMode:.common)
        timer=t
    }
}

// MARK: Drawing

final class KeyboardView:NSView {
    var caps:[KeyCap]=[]
    var down:Set<Int>=[]
    var modifiers=StickyModifiers()
    var blocked=false { didSet { if blocked != oldValue { needsDisplay=true } } }      // macOS does not let us type
    var onMouse:((TouchReader.Phase,CGPoint)->Void)?
    var hasGlobe=false, hasLock=false, locked=false, top=false
    private var labels:[Int:String]=[:]

    override init(frame:NSRect) { super.init(frame:frame); rebuild() }       // AppKit does not call setFrameSize here
    required init?(coder:NSCoder) { fatalError("not used") }
    override var isFlipped:Bool { true }
    override var isOpaque:Bool { true }
    override func acceptsFirstMouse(for event:NSEvent?)->Bool { true }
    override func mouseDown(with e:NSEvent) { onMouse?(.down,convert(e.locationInWindow,from:nil)) }
    override func mouseUp(with e:NSEvent) { onMouse?(.up,convert(e.locationInWindow,from:nil)) }
    override func rightMouseDown(with e:NSEvent) {}         // the touch driver sends one for a long press
    override func setFrameSize(_ size:NSSize) { super.setFrameSize(size); rebuild() }
    override func viewDidChangeEffectiveAppearance() { needsDisplay=true }

    func rebuild() {
        caps=KeyLayout.caps(in:bounds.insetBy(dx:KeyLayout.margin,dy:KeyLayout.margin),globe:hasGlobe,lock:hasLock)
        relabel()
    }
    func relabel() {
        let shift=modifiers[.shift] != .off, option=modifiers[.option] != .off
        labels=[:]
        for (i,cap) in caps.enumerated() {
            guard case .character(let code)=cap.action else {continue}
            var text=InputSource.text(code,shift:shift,option:option)
            if modifiers.caps, KeyboardController.isLetter(text) { text=text.uppercased() }
            labels[i]=text
        }
        needsDisplay=true
    }
    // No dead gaps: the space between two keys belongs to one of them.
    func index(at p:CGPoint)->Int? {
        guard bounds.contains(p) else {return nil}
        let area=bounds.insetBy(dx:KeyLayout.margin,dy:KeyLayout.margin)
        let q=CGPoint(x:min(area.maxX-0.5,max(area.minX,p.x)),y:min(area.maxY-0.5,max(area.minY,p.y)))
        return caps.firstIndex { $0.rect.contains(q) }
    }
    func set(_ i:Int,down on:Bool) {
        if on { down.insert(i) } else { down.remove(i) }
        if caps.indices.contains(i) { setNeedsDisplay(caps[i].rect) }
    }
    // Flat colours, no blur: it stays on screen for long stretches, and this GPU has enough to do.
    override func draw(_ dirty:NSRect) {
        let dark=effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        NSColor(white:dark ? 0.10:0.80,alpha:1).setFill()
        dirty.fill()
        for (i,cap) in caps.enumerated() where cap.rect.intersects(dirty) { draw(i,cap,dark) }
        if blocked { drawWarning() }
    }
    // Covers the whole number row, so it can't be missed.
    private func drawWarning() {
        guard let row=caps.first?.rect else {return}
        let bar=CGRect(x:bounds.minX,y:bounds.minY,width:bounds.width,height:row.maxY)
        NSColor(srgbRed:0.80,green:0.33,blue:0,alpha:1).setFill()
        bar.fill()
        for (text,weight,share,middle) in [("Typing is blocked. Tap any key to open Accessibility settings and allow RotomISH.",NSFont.Weight.bold,0.34,0.33),
                                           ("Already on there? Remove RotomISH with the minus button, then add it again.",.regular,0.27,0.72)] {
            func line(_ size:CGFloat)->NSAttributedString {
                NSAttributedString(string:text,attributes:[.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:NSColor.white])
            }
            let full=min(24,bar.height*share), fit=min(1,(bar.width-32)/line(full).size().width)
            let label=line(full*fit), s=label.size()
            label.draw(at:CGPoint(x:bar.midX-s.width/2,y:bar.minY+bar.height*middle-s.height/2))
        }
    }
    private func draw(_ i:Int,_ cap:KeyCap,_ dark:Bool) {
        var plain=false, on=false, latched=false, name=""
        switch cap.action {
        case .character:plain=true; name=labels[i] ?? ""
        case .special(let code,let symbol):plain=code==49; name=code==49 ? "":symbol
        case .modifier(let m):
            on=modifiers[m] != .off; latched=modifiers[m] == .locked
            name=m.symbol+(m == .shift && on ? ".fill":"")
        case .caps:on=modifiers.caps; name=on ? "capslock.fill":"capslock"
        case .globe:name="globe"
        case .lock:on=locked; name=locked ? "lock.fill":"lock.open.rotation"
        case .move:name=top ? "arrow.down.to.line":"arrow.up.to.line"
        case .hide:name="keyboard.chevron.compact.down"
        }
        let gap=min(4,cap.rect.height*0.06), box=cap.rect.insetBy(dx:gap,dy:gap)
        let fill:NSColor = down.contains(i) ? NSColor(white:dark ? 0.50:0.62,alpha:1)
            : on ? .controlAccentColor : NSColor(white:dark ? (plain ? 0.27:0.18):(plain ? 1:0.69),alpha:1)
        fill.setFill()
        NSBezierPath(roundedRect:box,xRadius:8,yRadius:8).fill()
        let ink:NSColor = on ? .white : dark ? .white:.black
        if latched {                        // a bar marks a modifier that stays on
            ink.setFill()
            NSBezierPath(roundedRect:CGRect(x:box.midX-10,y:box.maxY-8,width:20,height:3),xRadius:1.5,yRadius:1.5).fill()
        }
        let size=min(26,cap.rect.height*0.40)
        if !plain, let image=NSImage(systemSymbolName:name,accessibilityDescription:nil)?
            .withSymbolConfiguration(.init(pointSize:size*(cap.action == .lock ? 1.1:0.8),weight:.regular).applying(.init(paletteColors:[ink]))) {
            let s=image.size
            image.draw(in:CGRect(x:box.midX-s.width/2,y:box.midY-s.height/2,width:s.width,height:s.height),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
            return
        }
        let text=NSAttributedString(string:name,attributes:[.font:NSFont.systemFont(ofSize:plain ? size:size*0.62),.foregroundColor:ink])
        let s=text.size()
        text.draw(in:CGRect(x:max(box.minX+4,box.midX-s.width/2),y:box.midY-s.height/2,width:min(s.width+1,box.width-8),height:s.height))
    }
}

// Never takes the focus away from the app being typed into.
final class KeyboardPanel:NSPanel {
    override var canBecomeKey:Bool { false }
    override var canBecomeMain:Bool { false }
}

// MARK: Controller

final class KeyboardController:NSObject {
    private let rotationLocked:(()->Bool)?
    private let toggleRotationLock:(()->Void)?
    private let view=KeyboardView()
    private let sender=KeySender()
    private let touch=TouchReader()
    private let focus=FocusWatcher()
    private let fitter=WindowFitter()
    private var caretDue=false              // opened for a text field, and its caret was not checked yet
    private var panel:KeyboardPanel?
    private var item:NSStatusItem?
    private var pressed:[Int:(cap:Int,flags:CGEventFlags)]=[:]      // by finger; the mouse is finger -1
    private var repeater:Timer?
    private var repeating:Int?
    private var automatic=false             // it opened by itself, so it may close by itself
    private var closing:DispatchWorkItem?
    private var observers:[(NotificationCenter,NSObjectProtocol)]=[]
    private var running=false
    private var clicks=ClickGuard()
    private var fingersUsed=0, fingersRejected=0, lastReject="", clicksUsed=0, clicksDropped=0, blockedPresses=0
    private var access:Timer?               // runs only while the keyboard is open and typing is blocked
    private var topSetting=false            // the saved choice; view.top can differ to keep a text field in view
    private static let sourceChanged=Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

    // Pass both closures to get a rotation lock key.
    init(rotationLocked:(()->Bool)?=nil,toggleRotationLock:(()->Void)?=nil) {
        self.rotationLocked=rotationLocked
        self.toggleRotationLock=toggleRotationLock
        super.init()
    }
    static func isLetter(_ s:String)->Bool { s.count==1 && s.lowercased() != s.uppercased() }

    // Tablet mode adds a menu bar button and lets the keyboard follow text fields.
    var tablet=false { didSet { if tablet != oldValue { modeChanged() } } }
    var visible:Bool { panel?.isVisible ?? false }
    // Is this point, in top-left screen coordinates, on the keyboard?
    func covers(_ p:CGPoint)->Bool {
        guard let panel=panel, panel.isVisible, let primary=NSScreen.screens.first else {return false}
        return panel.frame.contains(CGPoint(x:p.x,y:primary.frame.maxY-p.y))
    }
    // For the app's diagnostics. Counts only, never which keys.
    var status:String {
        let monitoring:String
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted:monitoring="allowed"
        case kIOHIDAccessTypeDenied:monitoring="denied"
        default:monitoring="not asked yet"
        }
        return head+"\nKeyboard access: Accessibility \(KeySender.allowed ? "allowed":"blocked"), Input Monitoring \(monitoring)"
            + "\nKeyboard counts: touch reports \(touch.reports), finger presses \(fingersUsed), rejected \(fingersRejected)\(lastReject.isEmpty ? "":" (last: \(lastReject))")"
            + ", clicks used \(clicksUsed), dropped as repeats \(clicksDropped), presses while blocked \(blockedPresses), key events sent \(sender.posted)"
            + "\nKeyboard room: \(UserDefaults.standard.bool(forKey:"keyboardFit") ? "on":"off"), windows \(fitter.counts)"
    }
    private var head:String {
        "Keyboard: \(visible ? "shown":"hidden"), typing \(KeySender.allowed ? "allowed":"needs Accessibility"), touch \(touch.working ? "direct (\(touch.elementReport()))":"by clicks (\(touch.problem))")"
    }

    func start() {
        guard !running else {return}
        running=true
        UserDefaults.standard.register(defaults:["keyboardAuto":true,"keyboardTop":false,"keyboardFit":true])
        view.hasLock=rotationLocked != nil && toggleRotationLock != nil
        view.onMouse={ [weak self] phase,p in self?.mouse(phase,p) }
        touch.onTouch={ [weak self] phase,id,p in self?.finger(phase,id,p) }
        focus.onChange={ [weak self] f in self?.focused(f) }
        fitter.room={ [weak self] in self?.place(); return self?.room }
        fitter.settled={ [weak self] in self?.checkCaret() }
        fitter.calmed={ [weak self] in self?.calmed() }
        listen(.default,NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.letGo(); self?.place(after:0.4) }
        listen(.default,UserDefaults.didChangeNotification) { [weak self] in self?.settingsChanged() }
        listen(DistributedNotificationCenter.default(),Self.sourceChanged) { [weak self] in self?.sourcesChanged() }
        listen(NSWorkspace.shared.notificationCenter,NSWorkspace.screensDidSleepNotification) { [weak self] in self?.hide(urgent:true) }
        listen(DistributedNotificationCenter.default(),Notification.Name("com.apple.screenIsUnlocked")) { [weak self] in self?.fitter.unlocked() }
        listen(NSWorkspace.shared.notificationCenter,NSWorkspace.screensDidWakeNotification) { [weak self] in self?.fitter.unlocked() }
        modeChanged()
    }
    func stop() {
        guard running else {return}
        hide(urgent:true)
        fitter.finish()
        focus.stop()
        for (center,o) in observers { center.removeObserver(o) }
        observers=[]
        if let i=item { NSStatusBar.system.removeStatusItem(i) }
        item=nil
        running=false
    }
    @objc func toggle() { visible ? hide():show() }

    func show() {
        automatic=false
        open()
    }
    func hide() { hide(urgent:false) }
    private func hide(urgent:Bool) {
        if visible { trace("keyboard hides, urgent \(urgent), so far: finger presses \(fingersUsed), rejected \(fingersRejected), clicks used \(clicksUsed), dropped \(clicksDropped)") }
        closing?.cancel(); closing=nil
        caretDue=false
        letGo()
        touch.stop()
        access?.invalidate(); access=nil
        panel?.orderOut(nil)
        if !tablet { focus.stop() }
        fitter.closed(urgent:urgent)
    }

    private func listen(_ center:NotificationCenter,_ name:Notification.Name,_ action:@escaping()->Void) {
        observers.append((center,center.addObserver(forName:name,object:nil,queue:.main) { _ in action() }))
    }
    private func modeChanged() {
        guard running else {return}
        if tablet {
            if item==nil {
                let i=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
                i.button?.image=NSImage(systemSymbolName:"keyboard",accessibilityDescription:"On-screen keyboard")
                i.button?.target=self
                i.button?.action=#selector(toggle)
                item=i
            }
            focus.stop()                    // it may run for the windows only
            focus.fields=true
            focus.start()
        } else {
            if let i=item { NSStatusBar.system.removeStatusItem(i) }
            item=nil
            hide()
        }
    }
    private func settingsChanged() {
        let locked=rotationLocked?() ?? false, top=UserDefaults.standard.bool(forKey:"keyboardTop")
        if locked != view.locked { view.locked=locked; view.needsDisplay=true }
        if top != topSetting { topSetting=top; if top != view.top { view.top=top; place() } }
    }
    private func sourcesChanged() {
        if visible { letGo() }              // a rebuild can renumber the keys while one is held
        view.hasGlobe=InputSource.enabled().count>1
        view.rebuild()
    }

    // MARK: window

    private func open(forField:Bool=false) {
        closing?.cancel(); closing=nil
        if panel==nil {
            let p=KeyboardPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            p.level = .statusBar                    // above the Dock, below menus and the accent picker
            p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.stationary,.ignoresCycle]
            p.isReleasedWhenClosed=false
            p.hidesOnDeactivate=false
            p.animationBehavior = .none
            p.contentView=view
            panel=p
        }
        topSetting=UserDefaults.standard.bool(forKey:"keyboardTop")
        view.top=topSetting
        view.locked=rotationLocked?() ?? false
        checkAccess()
        sourcesChanged()
        place()
        heardBefore=Permission.heard
        touch.start()
        panel?.orderFrontRegardless()
        checkAccess()                       // again, now that the touchscreen has answered
        trace("keyboard shows \(forField ? "for a text field":"on request") at the \(view.top ? "top":"bottom"), frame \(box(panel?.frame ?? .null))")
        caretDue=forField
        fitter.opened()
        focus.fields=tablet
        focus.start()                       // in laptop mode it runs only while the keyboard is up
        makeRoom()
    }
    private var heardBefore=false
    // macOS does not announce a new permission, so ask once a second until it is there. No restart needed.
    private func checkAccess() {
        let allowed=KeySender.allowed, was=view.blocked
        view.blocked = !allowed
        if was==allowed { trace("typing \(allowed ? "allowed":"needs Accessibility")") }
        if allowed, was, tablet || visible { focus.stop(); focus.start() } // following text fields needs the same permission
        // Input Monitoring may work at once too. Try the touchscreen one time when macOS says yes.
        let heard=Permission.heard
        if visible, touch.refused, heard, !heardBefore { touch.start() }
        heardBefore=heard
        if allowed, !(visible && touch.refused && !heard) {
            access?.invalidate(); access=nil
        } else if access==nil {
            let t=Timer(timeInterval:1,repeats:true) { [weak self] _ in self?.checkAccess() }
            RunLoop.main.add(t,forMode:.common)
            access=t
        }
    }
    private func openAccessSettings() {
        blockedPresses+=1
        checkAccess()
        if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }
    private var screen:NSScreen? {
        NSScreen.screens.first {
            guard let id=($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {return false}
            return CGDisplayIsBuiltin(id) != 0
        } ?? NSScreen.main
    }
    private func place(after delay:Double=0) {
        guard let p=panel, let s=screen else {return}
        let frame=KeyLayout.frame(in:s.visibleFrame,top:view.top), moved=frame != p.frame
        p.setFrame(frame,display:true)
        if moved, visible { fitter.boardMoved(after:delay) }
    }
    private var room:Room? {
        guard let p=panel, let s=screen, let first=NSScreen.screens.first else {return nil}
        func top(_ r:CGRect)->CGRect { Fit.flip(r,first.frame.maxY) }
        return Room(screen:top(s.frame),usable:top(s.visibleFrame),board:top(p.frame))
    }
    // Clear the front window out of the way, then see whether the caret still needs the keyboard elsewhere.
    private func makeRoom() {
        guard visible else {return}
        if UserDefaults.standard.bool(forKey:"keyboardFit"), let w=focus.window(), fitter.focus(w) {return}
        checkCaret()
    }
    private func checkCaret() {
        guard caretDue, visible else {return}
        caretDue=false
        guard let caret=focus.current().caret, let room=room else {return}
        let spot=CGRect(x:caret.minX,y:caret.minY,width:max(1,caret.width),height:caret.height)
        if room.board.intersects(spot) { letGo(); view.top.toggle(); place() }
    }

    // MARK: following text fields

    private func focused(_ f:FocusWatcher.Focus) {
        // A window entering or leaving full screen passes the focus around. calmed() looks again afterwards.
        if fitter.inMotion {return}
        if f.editable { fitter.fieldFocused() }
        if tablet, UserDefaults.standard.bool(forKey:"keyboardAuto") {
            closing?.cancel(); closing=nil
            if f.editable {
                if !visible { automatic=true; open(forField:true); return }
            } else { closeSoon() }
        }
        makeRoom()
    }
    private func closeSoon() {
        guard visible, automatic else {return}
        // Focus often passes through nothing on its way to the next field.
        let work=DispatchWorkItem { [weak self] in
            guard let self=self, !self.fitter.inMotion, !self.focus.current().editable else {return}
            self.hide()
        }
        closing=work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6,execute:work)
    }
    private func calmed() {
        guard visible else {return}
        if tablet, UserDefaults.standard.bool(forKey:"keyboardAuto"), !focus.current().editable { closing?.cancel(); closeSoon() }
        makeRoom()
    }

    // MARK: fingers

    private func finger(_ phase:TouchReader.Phase,_ id:Int,_ raw:CGPoint) {
        if phase == .up { clicks.up(id,at:ProcessInfo.processInfo.systemUptime); release(id); return }
        guard let p=panel, let s=screen, p.isVisible else {return}
        guard phase == .down,
              let display=(s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {return}
        let q=TouchReader.turn(raw,Int(CGDisplayRotation(display).rounded()))
        let spot=CGPoint(x:s.frame.minX+q.x*s.frame.width,y:s.frame.maxY-q.y*s.frame.height)
        // A menu or a dialog can lie over the keyboard. That touch is not ours. If this is ever wrong, the click still types.
        guard p.frame.contains(spot) else { trace("touch beside the keyboard, \(coarse(q))"); reject("outside the keyboard"); return }
        guard NSWindow.windowNumber(at:spot,belowWindowWithWindowNumber:0)==p.windowNumber else { trace("touch on a window over the keyboard"); reject("another window on top"); return }
        fingersUsed+=1
        clicks.accepted(id)
        press(id,view.convert(p.convertPoint(fromScreen:spot),from:nil))
    }
    private func reject(_ why:String) { fingersRejected+=1; lastReject=why }
    private func mouse(_ phase:TouchReader.Phase,_ p:CGPoint) {
        if phase == .up { release(-1); return }
        if clicks.drops(at:ProcessInfo.processInfo.systemUptime,lastReport:touch.lastSeen) { clicksDropped+=1; return }
        clicksUsed+=1
        press(-1,p)
    }

    private func press(_ id:Int,_ p:CGPoint) {
        guard let i=view.index(at:p) else {return}
        release(id)
        let now=ProcessInfo.processInfo.systemUptime
        pressed[id]=(i,[])
        view.set(i,down:true)
        switch view.caps[i].action {
        case .character,.special,.modifier,.caps:if !KeySender.allowed { openAccessSettings(); return }
        case .globe,.lock,.move,.hide:break
        }
        if view.blocked { checkAccess() }
        switch view.caps[i].action {
        case .modifier(let m):apply(view.modifiers.press(m,at:now)); view.relabel()
        case .caps:view.modifiers.caps.toggle(); view.relabel()
        case .character(let code),.special(let code,_):
            var flags=view.modifiers.flags
            if view.modifiers.caps, flags.isDisjoint(with:[.maskCommand,.maskControl]),
               case .character=view.caps[i].action, Self.isLetter(InputSource.text(code,shift:false,option:false)) { flags.insert(.maskShift) }
            pressed[id]=(i,flags)
            sender.key(code,down:true,flags:flags)
            let spent=view.modifiers.spend()
            if !spent.isEmpty { apply(spent); view.relabel() }
            startRepeat(id)
        case .globe,.lock,.move,.hide:break         // these act when the finger lifts
        }
    }
    private func release(_ id:Int,cancelled:Bool=false) {
        guard let (i,flags)=pressed.removeValue(forKey:id) else {return}
        if repeating==id { stopRepeat() }
        view.set(i,down:false)
        guard view.caps.indices.contains(i) else {return}
        switch view.caps[i].action {
        case .modifier(let m):apply(view.modifiers.release(m,at:ProcessInfo.processInfo.systemUptime)); view.relabel()
        case .character(let code),.special(let code,_):if KeySender.allowed { sender.key(code,down:false,flags:flags) }
        case .globe:if !cancelled { InputSource.next() }
        case .lock:if !cancelled { toggleRotationLock?(); settingsChanged() }
        case .move:if !cancelled { view.top.toggle(); UserDefaults.standard.set(view.top,forKey:"keyboardTop"); letGo(); place() }
        case .hide:if !cancelled { hide() }
        case .caps:break
        }
    }
    private func apply(_ changes:[StickyModifiers.Change]) {
        guard KeySender.allowed else {return}
        for c in changes {
            switch c {
            case .down(let m):sender.key(m.code,down:true,flags:view.modifiers.flags.union(m.flag))
            case .up(let m):sender.key(m.code,down:false,flags:view.modifiers.flags)
            }
        }
    }
    // Everything up, so no key or modifier can stay stuck in the app being typed into.
    private func letGo() {
        for id in Array(pressed.keys) { release(id,cancelled:true) }
        stopRepeat()
        apply(view.modifiers.clear())
        view.modifiers.caps=false
        view.relabel()
    }

    // Holding a key repeats at the speed set in System Settings. For letters macOS turns that into its accent picker.
    private func startRepeat(_ id:Int) {
        stopRepeat()
        repeating=id
        repeatAfter(NSEvent.keyRepeatDelay)
    }
    private func repeatAfter(_ delay:TimeInterval) {
        let t=Timer(timeInterval:delay,repeats:false) { [weak self] _ in
            guard let self=self, let id=self.repeating, let (i,flags)=self.pressed[id], let code=self.view.caps[i].action.code else {return}
            self.sender.key(code,down:true,flags:flags,again:true)
            self.repeatAfter(NSEvent.keyRepeatInterval)
        }
        RunLoop.main.add(t,forMode:.common)
        repeater=t
    }
    private func stopRepeat() { repeater?.invalidate(); repeater=nil; repeating=nil }
}

// MARK: Tests

// A made-up window. Its full screen changes take `delay` seconds of test time.
private final class PretendWindow:FitWindow {
    enum Mood { case normal,hung,closed }
    var now:()->Double
    var box:CGRect, windowed:CGRect, minimum:CGFloat=100, mood=Mood.normal, placed=0, fullAsked:[Bool]=[]
    var delay=0.6, refusesToLeave=false, refusesToEnter=false, placedInFull=false, movable=true
    private var state=false, change:(at:Double,to:Bool)?
    init(_ f:CGRect,full:CGRect?=nil,_ now:@escaping()->Double) { box=full ?? f; windowed=f; state=full != nil; screen=full ?? .zero; self.now=now }
    private let screen:CGRect
    private func update() {
        guard let c=change, now()>=c.at else {return}
        change=nil; state=c.to
        if c.to { windowed=box; box=screen } else { box=windowed }
    }
    func same(_ other:FitWindow)->Bool { other === self }
    func frame()->FitLook { update(); return mood == .hung ? .busy : mood == .closed ? .gone:.at(box) }
    func full()->Bool? { update(); return mood == .hung ? nil:state }
    func setFull(_ on:Bool) { fullAsked.append(on); if on ? !refusesToEnter : !refusesToLeave { change=(now()+delay,on) } }
    func place(_ r:CGRect) {
        update(); placed+=1
        if state { placedInFull=true }
        if mood != .normal || state {return}
        box=CGRect(x:r.minX,y:r.minY,width:r.width,height:max(minimum,r.height))
    }
    func move(_ p:CGPoint) { if mood == .normal, !state { box.origin=p } }
}

func fitSelfTest() {
    // Coordinates: 100 points up from the bottom of a 900 point screen, and there and back again.
    let c=CGRect(x:10,y:100,width:300,height:200)
    precondition(Fit.flip(c,900)==CGRect(x:10,y:600,width:300,height:200) && Fit.flip(Fit.flip(c,900),900)==c)

    let screen=CGRect(x:0,y:0,width:1440,height:900), usable=CGRect(x:0,y:25,width:1440,height:800)
    let low=Room(screen:screen,usable:usable,board:CGRect(x:0,y:475,width:1440,height:350))
    let high=Room(screen:screen,usable:usable,board:CGRect(x:0,y:25,width:1440,height:350))
    precondition(Fit.free(low)==CGRect(x:0,y:25,width:1440,height:450) && Fit.free(high)==CGRect(x:0,y:375,width:1440,height:450))
    // The layout's own frame, turned to these coordinates, leaves the same free area.
    let real=Fit.flip(KeyLayout.frame(in:Fit.flip(usable,900),top:false),900)
    precondition(abs(real.maxY-usable.maxY)<1 && Fit.flip(KeyLayout.frame(in:Fit.flip(usable,900),top:true),900).minY==usable.minY)
    func w(_ y:CGFloat,_ h:CGFloat)->CGRect { CGRect(x:200,y:y,width:600,height:h) }
    precondition(Fit.target(w(50,400),low)==nil && Fit.target(w(400,300),high)==nil)                          // clear already
    precondition(Fit.target(w(400,300),low)==w(175,300) && Fit.target(w(100,300),high)==w(375,300))         // moving is enough
    precondition(Fit.target(w(100,700),low)==w(25,450) && Fit.target(w(30,700),high)==w(375,450))           // has to shrink
    precondition(Fit.away(w(25,600),low)==CGPoint(x:200,y:25) && Fit.away(w(375,600),high)==CGPoint(x:200,y:225))     // would not shrink enough
    precondition(Fit.away(w(375,900),high).y==25)
    precondition(Fit.split(CGRect(x:0,y:0,width:715,height:900),screen) && !Fit.split(screen,screen))
    func back(_ now:CGRect,_ on:CGRect=screen)->CGRect? {
        Fit.back(now:now,left:w(25,450),leftOn:screen,original:w(100,700),home:screen,screen:on,usable:on==screen ? usable:CGRect(x:0,y:25,width:900,height:600))
    }
    precondition(back(w(26,451))==w(100,700) && back(w(40,450))==nil && back(w(25,500))==nil)
    precondition(back(w(300,200),CGRect(x:0,y:0,width:900,height:1440))==CGRect(x:200,y:25,width:600,height:600))        // turned: clamped

    // One full screen window, step by step.
    typealias T=FullScreenTrip
    func still(_ b:Bool)->T.Event { .look(.windowed(still:b)) }
    var t=T(at:0)
    precondition(t.moving && t.handle(.look(.full),at:0.1) == .none && t.handle(still(false),at:0.5) == .none && t.handle(still(true),at:0.6) == .fit)
    precondition(t.handle(.closed(urgent:false),at:5) == .none && t.handle(still(true),at:6) == .none)
    precondition(t.handle(.opened,at:6.2) == .none && t.state == .out)                                       // next field: stays out
    _ = t.handle(.closed(urgent:false),at:7); _ = t.handle(.field,at:8)
    precondition(t.handle(still(true),at:9) == .none && t.handle(still(true),at:9.5) == .goBack && t.moving)
    precondition(t.handle(.look(.full),at:10) == .returned && t.state == .over)
    t=T(at:0); precondition(t.handle(.look(.full),at:2.1) == .refused && !t.moving)                             // time-out
    precondition(t.handle(still(true),at:3) == .fit && t.state == .out)                                     // late after all
    t=T(at:0); _ = t.handle(.look(.full),at:2.1); _ = t.handle(.closed(urgent:false),at:3)
    precondition(t.handle(.look(.full),at:3.1) == .forget)                                                  // it never left
    t=T(at:0); _ = t.handle(.closed(urgent:false),at:0.3)                                                    // closed during the change
    precondition(t.handle(still(true),at:0.7) == .none && t.state == .waiting(0.3) && t.handle(still(true),at:1.8) == .goBack)
    t=T(at:0); _ = t.handle(.closed(urgent:false),at:0.3); _ = t.handle(.opened,at:0.5)
    precondition(t.handle(still(true),at:0.7) == .fit)                                                      // and opened again
    t=T(at:0); _ = t.handle(.closed(urgent:true),at:0.3); precondition(t.handle(still(true),at:0.7) == .goBack)
    t=T(at:0); precondition(t.handle(.look(.gone),at:0.3) == .forget && t.state == .over)                       // window closed during it
    t=T(at:0); _ = t.handle(still(true),at:0.5); precondition(t.handle(.closed(urgent:true),at:1) == .goBack)
    precondition(t.handle(still(true),at:3.1) == .none && t.state == .waiting(3.1) && t.handle(still(true),at:4.7) == .goBack)          // a second try
    precondition(t.handle(still(true),at:6.8) == .refused && t.state == .over)
    t=T(at:0); _ = t.handle(still(true),at:0.5); _ = t.handle(.closed(urgent:true),at:1); _ = t.handle(.opened,at:2)
    precondition(t.handle(still(true),at:3.1) == .fit && t.state == .out)                                    // opened while it failed to return

    // The whole thing, on made-up windows.
    var now=100.0, room=low, calmed=0, locked=false
    func make()->WindowFitter {
        let f=WindowFitter()
        f.ticks=false; f.clock={ now }; f.room={ room }; f.calmed={ calmed+=1 }; f.locked={ locked }
        room=low; f.opened()
        return f
    }
    func run(_ f:WindowFitter,_ seconds:Double) { for _ in 0..<Int((seconds*10).rounded()) { now+=0.1; f.pump() } }
    var f=make()
    let a=PretendWindow(w(100,700)) { now }, b=PretendWindow(w(400,300)) { now }, clear=PretendWindow(w(50,300)) { now }
    precondition(f.focus(a) && f.focus(b) && !f.focus(clear))
    run(f,1); precondition(a.box==w(25,450) && b.box==w(175,300) && clear.placed==0 && f.fitted==2)
    b.box=w(500,300); precondition(!f.focus(b)); run(f,1); precondition(b.box==w(500,300))                        // the user's drag stands
    f.closed(urgent:false); precondition(a.box==w(100,700) && b.box==w(500,300) && f.restored==1)

    f=make(); a.box=w(100,700)                                                                              // keyboard moved to the top
    _ = f.focus(a); run(f,1); room=high; f.boardMoved(after:0); run(f,1); precondition(a.box==w(375,450))
    f.closed(urgent:false); precondition(a.box==w(100,700))
    f=make(); a.minimum=600; _ = f.focus(a); run(f,1); precondition(a.box==w(25,600) && f.refused==1 && f.fitted==0)
    room=high; f.boardMoved(after:0); run(f,1); precondition(a.box==w(225,600))
    f.closed(urgent:false); precondition(a.box==w(100,700)); a.minimum=100
    f=make(); _ = f.focus(a); run(f,1)                                                                      // turned, and macOS moved it
    room=Room(screen:CGRect(x:0,y:0,width:900,height:1440),usable:CGRect(x:0,y:25,width:900,height:1340),board:CGRect(x:0,y:1000,width:900,height:365))
    a.box=w(300,450); f.boardMoved(after:0.4); run(f,1); precondition(a.box==w(100,700))                         // it fits here as it was
    f.closed(urgent:false); precondition(a.box==w(100,700))
    f=make(); _ = f.focus(a); run(f,1); a.mood = .hung; f.closed(urgent:false); a.mood = .normal; run(f,1.2); precondition(a.box==w(100,700))   // back later
    f=make(); a.mood = .hung; let before=a.placed; precondition(!f.focus(a) && a.placed==before); a.mood = .normal
    let fixed=PretendWindow(w(100,700)) { now }; fixed.movable=false; precondition(!f.focus(fixed) && fixed.placed==0)
    let half=PretendWindow(.zero,full:CGRect(x:0,y:0,width:715,height:900)) { now }; precondition(!f.focus(half) && half.placed==0 && half.fullAsked.isEmpty)
    let away=PretendWindow(CGRect(x:3000,y:400,width:300,height:400)) { now }; precondition(!f.focus(away) && away.placed==0)

    func big()->PretendWindow { PretendWindow(w(100,700),full:screen) { now } }
    f=make(); var g=big(); calmed=0                                                                             // leaves, fits, returns
    precondition(f.focus(g) && f.inMotion && f.focus(g) && f.focus(b)); run(f,1.2)
    precondition(g.box==w(25,450) && g.fullAsked==[false] && f.exits==1 && f.fitted==1); run(f,1); precondition(calmed==1 && !f.inMotion && !g.placedInFull)
    f.closed(urgent:false); run(f,1); f.opened(); precondition(!f.focus(g)); run(f,3); precondition(g.box==w(25,450) && g.fullAsked==[false])  // next field
    f.closed(urgent:false); run(f,1.4); precondition(g.fullAsked==[false]); run(f,1.5)
    precondition(g.fullAsked==[false,true] && g.box==screen && g.windowed==w(100,700) && f.returns==1)
    f=make(); g=big(); _ = f.focus(g); run(f,2); g.box=w(60,300); f.closed(urgent:false); run(f,4); precondition(g.fullAsked==[false])      // user moved it
    f=make(); g=big(); _ = f.focus(g); run(f,0.3); f.closed(urgent:false); run(f,4); precondition(g.fullAsked==[false,true] && g.box==screen)
    f=make(); g=big(); _ = f.focus(g); run(f,0.3); g.mood = .closed; run(f,3); precondition(!f.inMotion && g.fullAsked==[false])
    f=make(); g=big(); g.refusesToLeave=true; _ = f.focus(g); run(f,4); precondition(f.refused==1 && !f.focus(g) && !f.inMotion)
    f.closed(urgent:false); run(f,4); precondition(g.fullAsked==[false] && g.box==screen)
    f=make(); g=big(); _ = f.focus(g); run(f,2); f.closed(urgent:true); precondition(g.fullAsked==[false,true])                         // sleep or quit
    f=make(); g=big(); _ = f.focus(g); run(f,2); g.refusesToEnter=true; locked=true; f.closed(urgent:true); run(f,30)                   // asleep and locked
    precondition(g.fullAsked==[false,true] && g.box==w(100,700)); locked=false; g.refusesToEnter=false; f.unlocked(); run(f,3)
    precondition(g.fullAsked==[false,true,true] && g.box==screen && f.returns==1 && f.refused==0)
    f=make(); g=big(); _ = f.focus(g); run(f,2); f.closed(urgent:false); run(f,1.7); precondition(f.inMotion)                          // opened while returning
    f.opened(); precondition(f.focus(g)); calmed=0; run(f,2); precondition(calmed==1 && f.returns==1)
    precondition(f.focus(g)); run(f,2); precondition(g.fullAsked==[false,true,false] && g.box==w(25,450))
    let h=big(); f=make(); g=big(); _ = f.focus(g); run(f,2); _ = f.focus(h); run(f,2); f.closed(urgent:false); run(f,1.7)              // two of them: one at a time
    precondition(g.fullAsked==[false,true] && h.fullAsked==[false]); run(f,4); precondition(h.fullAsked==[false,true] && h.box==screen && g.box==screen)
    print("Window fitting PASS")
}

// The same code on a real window of our own. With Accessibility permission the window belongs to a second process and
// everything goes through Accessibility, as in daily use. Without it the window is in this process and AppKit is called
// directly, which still shows what macOS does with frames and full screen. Shows no keyboard, touches no other window.
private final class OwnWindow:FitWindow {
    let w:NSWindow, height=NSScreen.screens.first?.frame.maxY ?? 0
    init(_ w:NSWindow) { self.w=w }
    func same(_ other:FitWindow)->Bool { other === self }
    func frame()->FitLook { w.isVisible ? .at(Fit.flip(w.frame,height)):.gone }
    func full()->Bool? { w.styleMask.contains(.fullScreen) }
    func setFull(_ on:Bool) { if on != full() { w.toggleFullScreen(nil) } }
    func place(_ r:CGRect) {
        move(r.origin)
        let f=w.frame, size=CGSize(width:max(r.width,w.minSize.width),height:max(r.height,w.minSize.height))
        w.setFrame(CGRect(x:f.minX,y:f.maxY-size.height,width:size.width,height:size.height),display:true)
        move(r.origin)
    }
    func move(_ p:CGPoint) { w.setFrameTopLeftPoint(CGPoint(x:p.x,y:height-p.y)) }
    var movable:Bool { true }
}
private var builtInScreen:NSScreen? {
    NSScreen.screens.first { CGDisplayIsBuiltin(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0) != 0 }
}
func fitTestWindow(minimum:CGFloat)->NSWindow? {
    guard let v=builtInScreen?.visibleFrame else {return nil}
    let w=NSWindow(contentRect:CGRect(x:v.midX-210,y:v.minY+20,width:420,height:v.height-120),styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false)
    w.title="RotomISH test"; w.isReleasedWhenClosed=false; w.collectionBehavior=[.fullScreenPrimary]; w.minSize=CGSize(width:200,height:minimum)
    w.orderFrontRegardless()
    return w
}
func fitCheck(full:Bool)->Never {
    func wait(_ s:Double) { RunLoop.main.run(until:Date().addingTimeInterval(s)) }
    guard let screen=builtInScreen, let first=NSScreen.screens.first else { print("No built-in display"); exit(3) }
    if (CGSessionCopyCurrentDictionary() as? [String:Any])?["CGSSessionScreenIsLocked"] as? Bool==true, full { print("The screen is locked, so macOS refuses full screen"); exit(3) }
    let trusted=AXIsProcessTrusted()
    print(trusted ? "Through Accessibility, window in a second process":"No Accessibility permission here, so this checks AppKit only, not Accessibility")
    var children:[Process]=[], failed=false, top=false
    func done(_ code:Int32)->Never { children.forEach { $0.terminate() }; exit(code) }
    func open(_ minimum:CGFloat)->FitWindow {
        guard trusted else { let w=fitTestWindow(minimum:minimum)!; wait(0.4); return OwnWindow(w) }
        let p=Process()
        p.executableURL=Bundle.main.executableURL; p.arguments=["--fit-window","\(Int(minimum))"]
        do { try p.run() } catch { print("Could not start the test window"); done(3) }
        children.append(p); wait(1.5)
        var list:CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(p.processIdentifier),kAXWindowsAttribute as CFString,&list)
        guard let e=(list as? [AXUIElement])?.first else { print("Accessibility shows no test window"); done(3) }
        return AccessibilityWindow(e)
    }
    func t(_ r:CGRect)->CGRect { Fit.flip(r,first.frame.maxY) }
    func room()->Room { Room(screen:t(screen.frame),usable:t(screen.visibleFrame),board:t(KeyLayout.frame(in:screen.visibleFrame,top:top))) }
    func box(_ w:FitWindow)->CGRect { if case .at(let f)=w.frame() {return f}; return .null }
    func clear(_ w:FitWindow)->Bool { !box(w).isNull && !Fit.covered(box(w),room()) }
    func check(_ name:String,_ ok:Bool,_ w:FitWindow) { print(ok ? "ok    ":"FAIL  ",name,box(w)); if !ok { failed=true } }
    let fitter=WindowFitter()
    fitter.room=room
    let w=open(100), start=box(w)
    check("starts under the keyboard",!clear(w),w)
    if !full {
        fitter.opened(); _ = fitter.focus(w); wait(0.6); check("fitted, bottom keyboard",clear(w) && box(w).width==start.width,w)
        top=true; fitter.boardMoved(after:0); wait(0.8); check("fitted, top keyboard",clear(w),w)
        fitter.closed(urgent:false); wait(0.3); check("restored",Fit.near(box(w),start),w)
        top=false; fitter.opened(); _ = fitter.focus(w); wait(0.6)
        w.move(CGPoint(x:start.minX+40,y:start.minY)); wait(0.2)
        let dragged=box(w)
        fitter.closed(urgent:false); wait(0.3); check("a moved window is left alone",box(w)==dragged && dragged.minX>start.minX+30,w)
        let stiff=open(screen.visibleFrame.height-150), tall=box(stiff), before=fitter.refused
        fitter.opened(); _ = fitter.focus(stiff); wait(0.6); check("minimum size refused",fitter.refused==before+1 && !clear(stiff),stiff)
        fitter.closed(urgent:false); wait(0.3); check("restored after a refusal",Fit.near(box(stiff),tall),stiff)
    } else {
        w.setFull(true); wait(2.5); check("full screen",w.full()==true,w)
        fitter.opened(); _ = fitter.focus(w)
        let began=Date()
        while fitter.inMotion, Date().timeIntervalSince(began)<5 { wait(0.05) }
        print(String(format:"info   calm after %.1f s",Date().timeIntervalSince(began)))
        wait(0.6); check("clear of the keyboard",clear(w),w)
        fitter.closed(urgent:false); wait(1); check("not back yet",w.full()==false,w)
        fitter.opened(); _ = fitter.focus(w); wait(2); check("stays out for the next field",w.full()==false && clear(w),w)
        fitter.closed(urgent:false); wait(4); check("full screen again",w.full()==true && Fit.near(box(w),t(screen.frame)),w)
        w.setFull(false); wait(2); check("its own frame survived",Fit.near(box(w),start),w)
    }
    print("Windows",fitter.counts)
    done(failed ? 1:0)
}

func keyboardSelfTest() {
    for globe in [false,true] { for lock in [false,true] {
        for row in KeyLayout.rows(globe:globe,lock:lock) { precondition(abs(row.reduce(0) { $0+$1.1 }-15)<0.001) }
    } }
    for visible in [CGRect(x:0,y:70,width:1440,height:805),CGRect(x:70,y:0,width:830,height:1415)] {
        let f=KeyLayout.frame(in:visible,top:false), t=KeyLayout.frame(in:visible,top:true)
        precondition(visible.contains(f) && visible.contains(t) && f.height<=visible.height*0.42+17 && !f.intersects(t))
    }
    let view=KeyboardView(frame:CGRect(x:0,y:0,width:1440,height:350))
    precondition(view.caps.count==14+14+13+12+11)
    for (i,cap) in view.caps.enumerated() { precondition(view.index(at:CGPoint(x:cap.rect.midX,y:cap.rect.midY))==i) }
    precondition(view.index(at:CGPoint(x:1,y:1))==0 && view.index(at:CGPoint(x:-5,y:10))==nil)

    var m=StickyModifiers()
    precondition(m.press(.shift,at:0)==[.down(.shift)] && m.release(.shift,at:0.1)==[] && m[.shift] == .once)
    precondition(m.flags == .maskShift && m.spend()==[.up(.shift)] && m.flags==[])
    _ = m.press(.command,at:1); _ = m.release(.command,at:1.1)
    precondition(m.press(.command,at:1.3)==[] && m[.command] == .locked && m.spend()==[] && m.flags == .maskCommand)
    precondition(m.release(.command,at:1.4)==[] && m.press(.command,at:2)==[.up(.command)])
    _ = m.press(.shift,at:3)
    precondition(m.spend()==[] && m.spend()==[] && m.release(.shift,at:4)==[.up(.shift)] && m.flags==[])      // held like a real one
    _ = m.press(.option,at:5); _ = m.release(.option,at:5.1)
    precondition(m.press(.option,at:9)==[.up(.option)] && m[.option] == .off)                                 // a slow second tap turns it off
    _ = m.press(.control,at:10); precondition(m.clear()==[.up(.control)] && m.flags==[])

    // A click is dropped only after a finger press the keyboard really took.
    var g=ClickGuard()
    precondition(!g.drops(at:10,lastReport:10))                                     // reports alone, no press taken: the click types
    g.up(1,at:10); precondition(!g.drops(at:10.05,lastReport:10))                   // a rejected finger lifting: the click types
    g.accepted(1); precondition(g.drops(at:11,lastReport:11))                       // held
    g.up(1,at:12); precondition(g.drops(at:12.05,lastReport:12) && !g.drops(at:12.5,lastReport:12.5))    // long hold, then its click
    g.accepted(2); precondition(!g.drops(at:14,lastReport:13))                      // the lift was lost: clicks work again

    // Two overlapping thumbs: both keys arrive, each on touch-down.
    typealias S=TouchReader.Slot
    var t=TouchReader.Tracker()
    let a=S(tip:true,id:7,x:0.2,y:0.8), b=S(tip:true,id:8,x:0.7,y:0.8), none=S(tip:false,id:7,x:0.2,y:0.8)
    precondition(t.frame([a]).map(\.0)==[.down] && t.frame([a,b]).map(\.1)==[8])
    let lift=t.frame([none,b]); precondition(lift.count==1 && lift[0].0 == .up && lift[0].1==7)
    precondition(t.frame([none,b]).isEmpty && t.frame([]).map(\.1)==[8] && t.active.isEmpty)

    // Against the VoodooI2C driver: IOFramebuffer transform 0x30, 0x60, 0x50 = swap 1, invert x 2, invert y 4.
    let p=CGPoint(x:0.2,y:0.7)
    for (degrees,bits) in [(0,0),(90,3),(180,6),(270,5)] {
        var x=p.x, y=p.y
        if bits&1 != 0 { swap(&x,&y) }
        if bits&2 != 0 { x=1-x }
        if bits&4 != 0 { y=1-y }
        let q=TouchReader.turn(p,degrees)
        precondition(abs(q.x-x)<1e-9 && abs(q.y-y)<1e-9)
    }
    precondition(KeyboardController.isLetter("a") && KeyboardController.isLetter("é") && !KeyboardController.isLetter("1") && !KeyboardController.isLetter(""))
    print("Keyboard logic PASS")
}
