// What is done to the pieces in each mode.
import SpriteKit
private var held: SKSpriteNode?, from=CGPoint.zero, t0=0.0, was=0, barWas:[SIMD3<Double>]=[]
@MainActor func script(_ s:CollapseScene,_ m:String,_ t:Double,_ g:inout SIMD2<Double>,_ all:[SKSpriteNode],_ world:SKNode){
  if m=="hint" || m=="hintp", t<0.1 { s.hint = m=="hint" ? .tilt : .pointer }
  if m=="flip", t>5 { g=SIMD2(0,1) }
  if m=="items", t>18, !checked { checked=true; let n=world.children.compactMap{ $0 as? SKSpriteNode }.filter{ $0.zPosition==21 }; var ok=0, left=0, gone=0
    for x in n { if s.menuSpot(on:x,at:x.position) != nil { ok+=1 } }
    for b in world.children.compactMap({ $0 as? SKSpriteNode }).filter({ $0.zPosition==20 }) { for c in b.children where c.name != "backing" { if s.menuSpot(on:b,at:s.convert(c.position,from:b)) != nil { left+=1 } else { gone += 1 } } }
    print("itemcheck: fallen",n.count,"clickable",ok,"| still on:",left+gone,"clickable",left); _=s.restore() }
  // Items leave a bar only in a frame in which it was hit, and some do on the first hits.
  if m=="items", t>18, bad { exit(1) }
  if m=="items", !s.restoring { let n=s.items.count, all=n+s.grip.count
    let speeds=s.bars.map{ b in let p=b.physicsBody!; return SIMD3(p.velocity.dx,p.velocity.dy,p.angularVelocity*b.size.width/2) }   // the last at its ends
    let jerk=zip(speeds,barWas).map{ simd_length($0-$1) }.max() ?? 0; barWas=speeds
    if n != was { print(String(format:"  %.2f s: %d off as a bar's speed jumps by %.0f",t,n-was,jerk)); if jerk<60 { bad=true; print("FAILED items dropped without a hit") }; was=n }
    if t>6.5, stage==0 { stage=1; let good=n>=2 && n<=all*3/4; print(good ? "ok    " : "FAILED","the first hits knock some off:",n,"of",all); if !good { bad=true } } }
  if m=="items", t<18, Int(t*120)%360==0 { print(String(format:"items off after %.0f s:",t),s.items.count,"of",s.items.count+s.grip.count) }
  if m=="items" { if t>5 { g=SIMD2(0.8*sin((t-5)*1.6),-0.7) } }
  if m=="side", t>5 { g=SIMD2(0.95,-0.3) }
  if m=="shake", t>5, t<7 { g=SIMD2(3*sin(t*40),-1+3*cos(t*31)) }; if m=="shake", t>=7 { g=SIMD2(0,-1) }
  if m=="drag" || m=="wall" { if held==nil, t>6 { let n=all.filter{ $0.zPosition==1 }.max{ $0.position.y<$1.position.y }!; held=n; from=CGPoint(x:n.position.x+18,y:n.position.y+14); s.grab(at:from); print("grab",n.position,"dragging",s.isDragging) }
    let to = m=="drag" ? CGPoint(x:300,y:620) : CGPoint(x:1351,y:2)
    if t>6, t<8 { let e=min(1,(t-6)/0.35); s.moveGrab(to:CGPoint(x:from.x+(to.x-from.x)*e,y:from.y+(to.y-from.y)*e)) }
    if m=="drag", t>7.6, t<8 { s.moveGrab(to:CGPoint(x:300+(t-7.6)*1500,y:620+(t-7.6)*200)) }
    if t>6, t<8, Int(t*120)%30==0, let h=held { print(String(format:"  %.2f held at %.0f,%.0f  v %.0f",t,h.position.x,h.position.y,hypot(h.physicsBody!.velocity.dx,h.physicsBody!.velocity.dy))) }
    if t>8, s.isDragging { s.letGo(); print("let go at",held!.position,"speed",held!.physicsBody!.velocity) } }
  if m=="jolt" { if abs(t-6)<0.004 { print("== slap 1"); s.jolt(1) }; if abs(t-8)<0.004 { print("== slap 2.5"); s.jolt(2.5) } }
  if m=="bump" { if t<0.1 { s.onBump = { bumps.append(String(format:"%.2f",clock)) } }; clock=t
    if held==nil, t>6 { let n=all.filter{ $0.zPosition>2 && $0.zPosition<9.5 && $0.physicsBody?.categoryBitMask==2 }.max{ $0.position.y<$1.position.y }!; held=n; from=n.position; s.grab(at:from); print("grab window at",n.position,"dragging",s.isDragging) }
    if t>6, t<8 { let e=min(1,(t-6)/0.3); let to=CGPoint(x:1340,y:500); s.moveGrab(to:CGPoint(x:from.x+(to.x-from.x)*e,y:from.y+(to.y-from.y)*e)) }
    if t>8, t<9 { let e=min(1,(t-8)/0.3); s.moveGrab(to:CGPoint(x:1340-700*e,y:500-480*e)) }
    if t>9, s.isDragging { s.letGo(); print("bumps felt at",bumps) } }
  if m=="manyflip", t>5 { g=SIMD2(0,1) }
  // A real window opens on the pile, the pieces rain onto it, then it's dragged away fast and closed.
  if m=="guest" { let x = t<13 ? 700.0 : max(300,700-(t-13)*1400), r=CGRect(x:x,y:300,width:420,height:260), inner=r.insetBy(dx:14,dy:14)
    if t>6, t<15 { s.windowSource={ [7:t<8 ? CGRect(x:700,y:60,width:420,height:260) : r] } } else if t>15 { s.windowSource={ [:] } }
    g=SIMD2(0,t>9 && t<10.6 ? 1 : -1)
    func pieces()->[SKSpriteNode] { s.loose.filter{ $0.physicsBody.map{ $0.isDynamic && $0.collisionBitMask & 128 != 0 } ?? false } }
    func ok(_ what:String,_ good:Bool) { print(good ? "ok    " : "FAILED",what); if !good { bad=true } }
    if t>6, t<6.5 { for b in s.loose.compactMap({ $0.physicsBody }) where b.isDynamic { thrown=max(thrown,b.velocity.dy,abs(b.velocity.dx)) } }   // falling is fine
    if t>6.5, stage==0 { stage=1; let hidden=s.icons.filter{ CGRect(x:700,y:60,width:420,height:260).contains($0.position) }; print("icons behind it when it opened:",hidden.count,"fastest",Int(s.icons.map{ hypot($0.physicsBody!.velocity.dx,$0.physicsBody!.velocity.dy) }.max()!)); print("fastest upwards or sideways:",Int(thrown)); ok("opening it doesn't throw the pile about",thrown<700) }
    if t>12.9, stage==1 { stage=2; let on=s.loose.filter{ $0.position.y>r.maxY-2 && $0.position.x>r.minX && $0.position.x<r.maxX && $0.position.y<r.maxY+140 }; print("lying on it:",on.count,"touching it:",pieces().count,"of",s.loose.count); ok("pieces land on it",on.count>2); ok("none are inside it",!pieces().contains{ inner.contains($0.position) }); ok("the window hasn't been moved",s.blocks[7].map{ hypot($0.position.x-r.midX,$0.position.y-r.midY)<1 } ?? false) }
    if t>14.8, stage==2 { stage=3; let fast=s.loose.compactMap{ $0.physicsBody }.map{ hypot($0.velocity.dx,$0.velocity.dy) }.max()!; print("fastest after dragging it:",Int(fast)); ok("dragging it is calm",fast<2500); ok("it's where it was dragged",abs(s.blocks[7]!.position.x-510)<2) }
    if t>17, stage==3 { stage=4; ok("closing it leaves nothing behind",pieces().isEmpty && s.blocks.isEmpty); ok("everything is still on screen",s.loose.allSatisfy{ s.frame.insetBy(dx:-60,dy:-60).contains($0.position) }); if bad { exit(1) } } }
  if m.hasPrefix("dock") { func pieces()->[SKSpriteNode] { world.children.compactMap{ $0 as? SKSpriteNode }.filter{ $0.zPosition==15 } }
    if t>5, !s.isDragging, Int(t*120)%180==0, t<12 { let n=pieces().filter{ $0.physicsBody?.isDynamic==true }.max{ $0.size.width<$1.size.width }!; from=n.position; s.grab(at:from); held=n; t0=t }
    if s.isDragging { let u=t-t0; if u<0.4 { s.moveGrab(to:CGPoint(x:from.x,y:from.y+500*min(1,u/0.35))) } else if u<0.52 { s.moveGrab(to:CGPoint(x:from.x+(m=="dock" ? 0:900),y:m=="dock" ? 20:400)) } else { s.letGo() } }
    if pieces().count != was { was=pieces().count; print(String(format:"%.2f pieces: %d",t,was)) }
    if t>13, !checked { checked=true; _=s.restore() } }
}
var bumps:[String]=[], clock=0.0

var checked=false, stage=0, bad=false, thrown=0.0
var allcpu:[Double]=[], procpu=0.0
