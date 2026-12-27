// SPDX-License-Identifier: GPL-2.0-only
import Cocoa
import IOKit.hid

// The two permissions the on-screen keyboard needs. macOS lets no app switch these on for itself, so the most
// a button can do is put RotomISH in the list, open the right page and show the app for dragging in.
enum Permission:String {
    case accessibility="Accessibility", input="Input Monitoring"

    static var heard:Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)==kIOHIDAccessTypeGranted }
    static var missing:Permission? { first(typing:AXIsProcessTrusted(),touch:heard) }
    // One at a time. Accessibility comes first, because typing does not work at all without it.
    static func first(typing:Bool,touch:Bool)->Permission? { typing ? (touch ? nil:.input):.accessibility }

    var button:String { self == .accessibility ? "Allow typing…":"Allow touch…" }
    var help:String {
        "Opens \(rawValue) in System Settings and shows RotomISH in Finder. Turn RotomISH on there. "
            + "If it is not in the list, drag it in from Finder. Reopen RotomISH if macOS asks."
    }
    var page:URL {
        URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_"+(self == .accessibility ? "Accessibility":"ListenEvent"))!
    }
    func ask() {
        trace("permission button: \(rawValue)")
        // Asking is what puts the app in the list. macOS shows its own question only the first time.
        if self == .accessibility { askForAccess() } else { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
        // The app is in the home folder's Applications, where the + button of that page does not look.
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        NSWorkspace.shared.open(page)
    }
}
func permissionSelfTest() {
    precondition(Permission.first(typing:false,touch:false) == .accessibility && Permission.first(typing:false,touch:true) == .accessibility)
    precondition(Permission.first(typing:true,touch:false) == .input && Permission.first(typing:true,touch:true)==nil)
    precondition(Permission.accessibility.page.absoluteString.hasSuffix("?Privacy_Accessibility") && Permission.input.page.absoluteString.hasSuffix("?Privacy_ListenEvent"))
    print("Permissions PASS")
}
