// SPDX-License-Identifier: GPL-2.0-only
import Foundation

// Up to 0.3.2 the app had another bundle identifier, and with it another settings file.
// The first launch under the new identifier takes over the user's choices. The old file is only read.
enum OldSettings {
    static let domain="com.g8.RotomISH.Companion"
    static let done="oldSettingsChecked", loginNote="oldLoginItem"
    static let switches=["autoRotate","upsideDown","autoBrightness","blockKeyboard","blockTrackpad","tabletDock","edgeSwipe","slide",
                         "keyboardAuto","keyboardFit","keyboardTop","showLockIcon","showMode"]
    // Left behind on purpose: savedDesktop and dockMoved describe the desktop at one moment, not a choice, and
    // loginItemOffered would keep the new identifier from ever adding its own login item.
    static func choices(_ old:[String:Any],taken:Set<String>)->[String:Any] {
        var new:[String:Any]=[:]
        for key in switches where !taken.contains(key) { if let on=old[key] as? Bool { new[key]=on } }
        if !taken.contains("profileChoice"), let c=old["profileChoice"] as? Int, ProfileSwitch.Choice(rawValue:c) != nil { new["profileChoice"]=c }
        return new
    }
    // What the first launch changes in our own settings, or nil if it ran before.
    static func changes(old:[String:Any]?,mine:[String:Any])->(copied:[String],set:[String:Any])? {
        guard mine[done] as? Bool != true else {return nil}
        var new=choices(old ?? [:],taken:Set(mine.keys))
        let copied=new.keys.sorted()
        // install-app.sh notes whether the old app opened at login. Switched off there, it stays off here.
        if mine[loginNote] as? Bool==false { new["loginItemOffered"]=true }
        new[done]=true
        return (copied,new)
    }
    static func bringOnce() {
        guard let id=Bundle.main.bundleIdentifier, id != domain else {return}
        let store=UserDefaults.standard
        guard let (copied,new)=changes(old:store.persistentDomain(forName:domain),mine:store.persistentDomain(forName:id) ?? [:]) else {return}
        for (key,value) in new { store.set(value,forKey:key) }
        store.removeObject(forKey:loginNote)
        trace("first launch, settings copied: \(copied.isEmpty ? "none":copied.joined(separator:" "))")
    }
}

func migrationSelfTest() {
    let old:[String:Any]=["autoRotate":false,"slide":true,"keyboardTop":true,"showMode":"wrong type","profileChoice":2,"loginItemOffered":true,
                          "savedDesktop":["dockHides":true],"dockMoved":true,"NSStatusItem VisibleCC RotationLock":false,"unknown":1]
    let first=OldSettings.changes(old:old,mine:[:])!
    precondition(first.copied==["autoRotate","keyboardTop","profileChoice","slide"])
    precondition(first.set["autoRotate"] as? Bool==false && first.set["slide"] as? Bool==true && first.set["keyboardTop"] as? Bool==true && first.set["profileChoice"] as? Int==2)
    precondition(Set(first.set.keys)==Set(first.copied+[OldSettings.done]))                   // so no savedDesktop, dockMoved, loginItemOffered, unknown or wrong type
    precondition(OldSettings.changes(old:old,mine:first.set)==nil)                             // only once
    precondition(OldSettings.changes(old:old,mine:["autoRotate":true])!.set["autoRotate"]==nil)     // never over a newer choice
    precondition(Set(OldSettings.changes(old:nil,mine:[:])!.set.keys)==[OldSettings.done])     // a new user
    precondition(OldSettings.changes(old:old,mine:[OldSettings.loginNote:false])!.set["loginItemOffered"] as? Bool==true)
    precondition(OldSettings.changes(old:old,mine:[OldSettings.loginNote:true])!.set["loginItemOffered"]==nil)
    precondition(OldSettings.choices(["profileChoice":9],taken:[]).isEmpty)
    print("Settings copy PASS")
}
