// SPDX-License-Identifier: GPL-2.0-only
import CoreGraphics
import os

// The debug build writes what the app decides to the system log, for problem reports:
//   log show --last 15m --predicate 'subsystem == "org.g8hackintosh.RotomISH"'
// Never logged, in any build: keys, key codes, typed text, field contents, window titles, app names, sensor serial numbers.
// Touches on the keyboard are only counted, because even a rounded position there says which key it was.
// The release build does not contain these messages at all.
#if DEBUG
let buildVariant="debug"
private let appLog=Logger(subsystem:"org.g8hackintosh.RotomISH",category:"app")
func trace(_ text:@autoclosure()->String) { let line=text(); appLog.notice("\(line,privacy:.public)") }
#else
let buildVariant="release"
@inline(__always) func trace(_ text:@autoclosure()->String) {}
#endif
// Quarters of the screen, for touches that missed the keyboard.
func coarse(_ p:CGPoint)->String {
    func part(_ v:CGFloat)->Int { Int((min(1,max(0,v))*4).rounded())*25 }
    return "about \(part(p.x))% across, \(part(p.y))% down"
}
func box(_ r:CGRect)->String { r.isNull || r.isInfinite ? "none":"\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))" }
