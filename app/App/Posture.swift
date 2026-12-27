// SPDX-License-Identifier: GPL-2.0-only
import Foundation

// Pure decisions, no side effects. Axis signs come from the Dec 6 Ubuntu posture walk:
// the vector points toward the ground, in g. Laptop y -0.87, tent y +0.95,
// turned counter-clockwise x -0.60, turned clockwise x +0.77, flat on the desk z -1.01.
struct RotationDecider {
    static let flatLimit=0.35          // below this the screen is too flat to have an "up"
    static let holdTime=0.5            // seconds a new direction must stay stable
    static let capture=35.0            // degrees around a direction that count as that direction
    private var candidate:Int?
    private var since=0.0

    static func direction(_ x:Double,_ y:Double,_ z:Double)->Int? {
        let total=(x*x+y*y+z*z).squareRoot()
        guard total>0.75, total<1.25, (x*x+y*y).squareRoot()>=flatLimit else {return nil}
        let angle=atan2(x,-y)*180/Double.pi
        for target in [0,90,180,270] {
            var gap=abs(angle-Double(target)).truncatingRemainder(dividingBy:360)
            if gap>180 { gap=360-gap }
            if gap<=capture { return target }
        }
        return nil
    }
    // Returns a rotation only when the screen should change.
    mutating func feed(_ x:Double,_ y:Double,_ z:Double,at now:Double,current:Int,allowUpsideDown:Bool=true)->Int? {
        guard let d=Self.direction(x,y,z), d != current, allowUpsideDown || d != 180 else {
            candidate=nil
            return nil
        }
        if candidate != d { candidate=d; since=now; return nil }
        guard now-since>=Self.holdTime else {return nil}
        candidate=nil
        return d
    }
    mutating func reset() { candidate=nil }
}

// The accelerometer only reports when it moves, so a still laptop sends nothing new and the last
// reading stays true. After sleep the old reading waits for a fresh one.
struct MotionGate {
    private var last:Int?
    private(set) var valid=false
    mutating func update(_ count:Int)->Bool {
        if count<=0 { valid=false } else if count != last { valid=true }
        last=count
        return valid
    }
    mutating func restart() { valid=false }
}

enum Edge:Int { case top=1,bottom,left,right }   // CoreDock's numbering

// The Dock stays on the panel's hinge-side long edge. A Dock cannot sit at the top, so
// upside down (tent) it uses the bottom of the picture.
func dockEdge(_ rotation:Int)->Edge { rotation==90 ? .left : rotation==270 ? .right : .bottom }
func stripEdge(_ rotation:Int)->Edge { rotation==90 ? .right : .left }

struct BrightnessCurve {
    var offset=0.0                      // learned from manual changes
    private(set) var smooth:Double?
    static func base(_ lux:Double)->Double { min(1,max(0.08,0.12+0.22*log10(1+max(0,lux)))) }
    mutating func target(_ lux:Double)->Double {
        let level=log10(1+max(0,lux))
        smooth=smooth.map { $0+0.25*(level-$0) } ?? level
        return min(1,max(0.05,Self.base(pow(10,smooth!)-1)+offset))
    }
    mutating func learn(actual:Double) {
        guard let s=smooth else {return}
        offset=min(0.6,max(-0.6,actual-Self.base(pow(10,s)-1)))
    }
    mutating func restart() { smooth=nil }
}

// The tablet switch only reports. It drives the profile once it has said "laptop" at least
// once since launch, so a stuck reading at boot can't take the keyboard away.
struct ProfileSwitch {
    enum Choice:Int { case automatic,on,off }
    var choice=Choice.automatic
    private(set) var trusted=false
    mutating func active(tablet:Bool?)->Bool {
        if tablet==false { trusted=true }
        switch choice {
        case .on:return true
        case .off:return false
        case .automatic:return trusted && tablet==true
        }
    }
}

// Two separate messages, so granting or losing Accessibility can't wipe a rotation failure.
struct Notes {
    var access="", rotation=""
    var lines:[String] { [rotation,access].filter { !$0.isEmpty } }
}

func postureSelfTest() {
    let walk:[(Double,Double,Double,Int?)]=[
        (-0.01,-0.86,-0.48,0),(-0.01,0.02,-1.01,nil),(-0.02,0.95,-0.40,180),(-0.01,-0.89,-0.43,0),
        (-0.01,-0.40,-0.92,0),(-0.60,0.08,-0.82,270),(0.77,0.07,-0.61,90),(-0.21,-0.84,-0.49,0)]
    for (x,y,z,want) in walk { precondition(RotationDecider.direction(x,y,z)==want,"\(x) \(y) \(z)") }
    precondition(RotationDecider.direction(0,-2,0)==nil && RotationDecider.direction(0.6,-0.6,-0.5)==nil)
    var r=RotationDecider()
    precondition(r.feed(0.77,0.07,-0.61,at:0,current:0)==nil && r.feed(0.77,0.07,-0.61,at:0.3,current:0)==nil)
    precondition(r.feed(0,0,-1,at:0.4,current:0)==nil && r.feed(0.77,0.07,-0.61,at:0.6,current:0)==nil)
    precondition(r.feed(0.77,0.07,-0.61,at:1.2,current:0)==90 && r.feed(0.77,0.07,-0.61,at:2,current:90)==nil)
    precondition(r.feed(0,0.95,-0.3,at:3,current:0,allowUpsideDown:false)==nil && r.feed(0,0.95,-0.3,at:9,current:0,allowUpsideDown:false)==nil)
    precondition(dockEdge(0) == .bottom && dockEdge(90) == .left && dockEdge(180) == .bottom && dockEdge(270) == .right)
    // One reading, then stillness: the turn must still happen, also right after unlocking.
    var g=MotionGate(), still=RotationDecider(), turned:Int?
    precondition(!g.update(0) && g.update(5) && g.update(5))
    for step in 0..<4 where g.update(6) { turned=turned ?? still.feed(0.77,0.07,-0.61,at:Double(step)*0.25,current:0) }
    precondition(turned==90)
    g.restart(); precondition(!g.update(6) && g.update(7) && g.update(7) && g.update(1) && !g.update(0))
    var p=ProfileSwitch()
    precondition(!p.active(tablet:true) && !p.active(tablet:nil) && !p.active(tablet:false) && p.active(tablet:true))
    p.choice = .off; precondition(!p.active(tablet:true)); p.choice = .on; precondition(p.active(tablet:nil))
    var b=BrightnessCurve()
    let dim=b.target(5); b.restart(); let bright=b.target(1000)
    precondition(dim<0.35 && bright>0.7 && BrightnessCurve.base(100000)<=1)
    b.learn(actual:0.5); precondition(abs(b.target(1000)-0.5)<0.001)
    var n=Notes(); precondition(n.lines.isEmpty)
    n.rotation="failed"; n.access="allow"; precondition(n.lines==["failed","allow"])
    n.access=""; precondition(n.lines==["failed"])
    print("Posture logic PASS")
}
