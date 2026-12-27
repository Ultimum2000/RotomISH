// SPDX-License-Identifier: GPL-2.0-only
import Cocoa
import IOKit.hid

// "RotomISH --status" is a second process, so it asks the running app for its counters. Counts and states only.
enum LiveStatus {
    static var channel="org.g8hackintosh.RotomISH.status"         // the self-test uses its own
    private static var ask:Notification.Name { .init(channel+".ask") }
    private static var answer:Notification.Name { .init(channel+".answer") }
    private static var observer:NSObjectProtocol?
    static func serve(_ text:@escaping()->String) {
        observer=DistributedNotificationCenter.default().addObserver(forName:ask,object:nil,queue:.main) { n in
            guard let token=n.object as? String, UUID(uuidString:token) != nil else {return}
            DistributedNotificationCenter.default().postNotificationName(answer,object:token,userInfo:["text":text()],deliverImmediately:true)
        }
    }
    static func fetch(timeout:TimeInterval=1.5)->String? {
        let token=UUID().uuidString, center=DistributedNotificationCenter.default()
        var text:String?
        let o=center.addObserver(forName:answer,object:token,queue:.main) { text=$0.userInfo?["text"] as? String }
        defer { center.removeObserver(o) }
        center.postNotificationName(ask,object:token,userInfo:nil,deliverImmediately:true)
        let end=Date().addingTimeInterval(timeout)
        while text==nil, Date()<end { RunLoop.main.run(mode:.default,before:Date().addingTimeInterval(0.05)) }
        return text
    }
}
func versionLine()->String {
    let info=Bundle.main.infoDictionary ?? [:]
    return "RotomISH app \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?")), \(buildVariant) build"
}
// What the touchscreen says about itself, without opening it. No serial number, no product name.
func touchscreenReport()->String {
    let m=IOHIDManagerCreate(kCFAllocatorDefault,IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatching(m,[kIOHIDPrimaryUsagePageKey:kHIDPage_Digitizer,kIOHIDPrimaryUsageKey:kHIDUsage_Dig_TouchScreen] as CFDictionary)
    let devices=IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice> ?? []
    if devices.isEmpty {return "Touchscreen: none found"}
    return devices.map { d in
        func number(_ key:String)->Int { (IOHIDDeviceGetProperty(d,key as CFString) as? NSNumber)?.intValue ?? 0 }
        let all=IOHIDDeviceCopyMatchingElements(d,nil,IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] ?? []
        func count(_ page:Int,_ usage:Int)->Int { all.filter { Int(IOHIDElementGetUsagePage($0))==page && Int(IOHIDElementGetUsage($0))==usage }.count }
        return String(format:"Touchscreen: %04x:%04x over %@, ",number(kIOHIDVendorIDKey),number(kIOHIDProductIDKey),IOHIDDeviceGetProperty(d,kIOHIDTransportKey as CFString) as? String ?? "?")
            + (all.isEmpty ? "its layout is not readable from here, see the running app's \"touch\" line":"\(all.count) elements, \(count(kHIDPage_Digitizer,kHIDUsage_Dig_Finger)) fingers, \(count(kHIDPage_Digitizer,kHIDUsage_Dig_TipSwitch)) tip switches, "
            + "\(count(kHIDPage_Digitizer,kHIDUsage_Dig_ContactIdentifier)) contact IDs, scan clock \(count(kHIDPage_Digitizer,kHIDUsage_Dig_RelativeScanTime)>0)")
    }.sorted().joined(separator:"\n")
}
func statusSelfTest() {
    let usual=LiveStatus.channel
    LiveStatus.channel="org.g8hackintosh.RotomISH.selftest.\(getpid())"
    precondition(LiveStatus.fetch(timeout:0.3)==nil)
    LiveStatus.serve { "counters" }
    precondition(LiveStatus.fetch()=="counters")
    LiveStatus.channel=usual
    print("Live status PASS")
}
