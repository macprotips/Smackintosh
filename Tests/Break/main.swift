// Runs Break off screen and prints how the pieces move: break <mode> [shots=1,2] [end=9]. Modes are in script.swift and
// below: dock, drag, wall, jolt, left, right, many, two, bare, flip, shake, items, leak and more.
import AppKit
import SpriteKit
import Metal
setvbuf(stdout,nil,_IONBF,0)
let dir="Pictures/desk/"
func load(_ n:String)->CGImage?{ guard let d=try? Data(contentsOf:URL(fileURLWithPath:dir+n)) else {return nil}; return NSBitmapImageRep(data:d)!.cgImage! }
func dec(_ a:Any)->CGRect{ let v=a as! [Double]; return CGRect(x:v[0],y:v[1],width:v[2],height:v[3]) }
let args=CommandLine.arguments
// The saved icon layer sits on flat green (51,128,77); make that see-through again.
func key(_ i:CGImage)->CGImage { let W=i.width,H=i.height; var p=[UInt8](repeating:0,count:W*H*4); let sp=CGColorSpaceCreateDeviceRGB()
  CGContext(data:&p,width:W,height:H,bitsPerComponent:8,bytesPerRow:W*4,space:sp,bitmapInfo:1)!.draw(i,in:CGRect(x:0,y:0,width:W,height:H)); let r=(Int(p[0]),Int(p[1]),Int(p[2]))
  for k in stride(from:0,to:p.count,by:4) where abs(Int(p[k])-r.0)+abs(Int(p[k+1])-r.1)+abs(Int(p[k+2])-r.2)<40 { p[k]=0;p[k+1]=0;p[k+2]=0;p[k+3]=0 }
  return CGContext(data:&p,width:W,height:H,bitsPerComponent:8,bytesPerRow:W*4,space:sp,bitmapInfo:1)!.makeImage()! }
MainActor.assumeIsolated { _ = NSApplication.shared }
let j=try! JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:dir+"d.json"))) as! [String:Any]
let sz=j["size"] as! [Double], barj=j["bar"] as! [String:Any], dj=j["dock"] as! [String:Any]
let desk0=Desktop(size:CGSize(width:sz[0],height:sz[1]),scale:j["scale"] as! Double,wallpaper:load("wall.png")!,
  icons:(j["icons"] as! [[String:Any]]).enumerated().map{ Desktop.Icon(image:load("icon\($0).png")!,frame:dec($1["f"]!),solids:($1["s"] as! [Any]).map(dec)) },
  windows:(j["windows"] as! [Any]).enumerated().map{ Desktop.Window(image:load("win\($0).png")!,frame:dec($1)) },
  menuBar:Desktop.MenuBar(image:args.contains("green") ? load("bar.png")! : key(load("bar.png")!),height:barj["h"] as! Double,lightText:barj["light"] as! Bool,apple:dec(barj["apple"]!)),
  dock:args.contains("nodock") ? nil : Desktop.Dock(still:load("still.png"),frame:dec(dj["f"]!),tiles:(dj["tiles"] as! [Any]).enumerated().map{ let f=dec($1); return Desktop.Icon(image:load("tile\($0).png")!,frame:f,solids:[f.insetBy(dx:1,dy:1)]) },slab:load("slab.png")!,slabFrame:dec(dj["sf"]!)))
func sideDock(_ right:Bool)->Desktop.Dock { let W=45.0,H=600.0,x=right ? 1352-W : 0,y=139.0
  let c=CGContext(data:nil,width:90,height:1200,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:1)!; c.setFillColor(CGColor(gray:0.1,alpha:1)); c.addPath(CGPath(roundedRect:CGRect(x:0,y:0,width:90,height:1200),cornerWidth:32,cornerHeight:32,transform:nil)); c.fillPath()
  let t=desk0.dock!.tiles.filter{ $0.frame.width<30 }.prefix(14).enumerated().map{ i,k in let f=CGRect(x:x+10,y:y+12+Double(i)*42,width:25,height:25); return Desktop.Icon(image:k.image,frame:f,solids:[f]) }
  return .init(still:nil,frame:CGRect(x:x,y:y,width:W,height:H),tiles:t,slab:c.makeImage()!,slabFrame:CGRect(x:x,y:y,width:W,height:H)) }
let v=args[1]
// A desktop like the user's: many small cascaded windows, some middling, one Finder window, one that fills the screen.
func pane(_ w:Double,_ h:Double,_ hue:Double,_ n:String)->CGImage { let c=CGContext(data:nil,width:Int(w*2),height:Int(h*2),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:1)!
  c.addPath(CGPath(roundedRect:CGRect(x:0,y:0,width:w*2,height:h*2),cornerWidth:24,cornerHeight:24,transform:nil)); c.clip(); c.setFillColor(NSColor(hue:hue,saturation:0.25,brightness:0.96,alpha:1).cgColor); c.fill(CGRect(x:0,y:0,width:w*2,height:h*2)); c.setFillColor(NSColor(hue:hue,saturation:0.5,brightness:0.8,alpha:1).cgColor); c.fill(CGRect(x:0,y:h*2-56,width:w*2,height:56))
  for (i,k) in [NSColor.systemRed,.systemYellow,.systemGreen].enumerated() { c.setFillColor(k.cgColor); c.fillEllipse(in:CGRect(x:20+Double(i)*40,y:h*2-40,width:24,height:24)) }
  c.setFillColor(CGColor(gray:0.3,alpha:1)); for r in 0..<Int(h/26) { c.fill(CGRect(x:24,y:h*2-110-Double(r)*44,width:(w*2-60)*(r%3==2 ? 0.5:0.9),height:10)) }; return c.makeImage()! }
func wn(_ i:CGImage,_ x:Double,_ y:Double,_ w:Double,_ h:Double)->Desktop.Window { Desktop.Window(image:i,frame:CGRect(x:x,y:y,width:w,height:h)) }
var many:[Desktop.Window]=[wn(pane(1352,849,0.6,"b"),0,29,1352,849), wn(pane(920,492,0.55,"f"),432,210,920,492)]
for i in 0..<27 { let y:Double=693-Double(i)*24; many.append(wn(pane(220,130,Double(i%9)/9,"n"),1059,y,220,130)) }
let te=pane(656,422,0.1,"t"); many.append(wn(te,51,361,656,422)); many.append(wn(te,359,231,656,422)); many.append(wn(te,128,62,656,422))
let desk = v=="left"||v=="right" ? Desktop(size:desk0.size,scale:2,wallpaper:desk0.wallpaper,icons:desk0.icons,windows:desk0.windows,menuBar:desk0.menuBar,dock:sideDock(v=="right"))
  : ["many","jolt","bump","manyflip"].contains(v) ? Desktop(size:desk0.size,scale:2,wallpaper:desk0.wallpaper,icons:desk0.icons,windows:many,menuBar:desk0.menuBar,dock:desk0.dock.map{ .init(still:nil,frame:$0.frame,tiles:$0.tiles,slab:$0.slab,slabFrame:$0.slabFrame,hides:true) })
  : v=="two" ? Desktop(size:desk0.size,scale:2,wallpaper:desk0.wallpaper,icons:desk0.icons,windows:[many[29],many[30]],menuBar:desk0.menuBar,dock:desk0.dock)
  : v=="bare" ? Desktop(size:desk0.size,scale:2,wallpaper:desk0.wallpaper,icons:[],windows:[],menuBar:nil,dock:nil)
  : v=="noapple" ? Desktop(size:desk0.size,scale:2,wallpaper:desk0.wallpaper,icons:desk0.icons,windows:[],menuBar:.init(image:desk0.menuBar!.image,height:29,lightText:true,apple:nil),dock:desk0.dock) : desk0
if v=="leak" { MainActor.assumeIsolated { let snd=Sound(); snd.enabled=false; let dev=MTLCreateSystemDefaultDevice()!; var t0=0
  func mem()->Int { var i=task_vm_info_data_t(); var c=mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size/4); _=withUnsafeMutablePointer(to:&i){ $0.withMemoryRebound(to:integer_t.self,capacity:Int(c)){ task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&c) } }; return Int(i.phys_footprint)/1_048_576 }
  weak var last:CollapseScene?; for n in 1...6 { autoreleasepool { let s=CollapseScene(desktop:desk0,notch:nil,sound:snd); s.hint = .tilt; last=s; let r=SKRenderer(device:dev); r.scene=s; var t=0.0; while t<(n%2==0 ? 9:4) { r.update(atTime:100+t); if t0<n, t>0.05 { t0=n; s.begin() }; t+=1/120 }; _=s.restore(); for k in 0..<150 { r.update(atTime:100+t+Double(k)/120) }; r.scene=nil }
    RunLoop.main.run(until:Date()+0.2); print("drop",n,"scene freed:",last==nil,"memory",mem(),"MB") }; exit(0) } }
MainActor.assumeIsolated {
  let sound=Sound(); sound.enabled=false
  let notch=args.contains("nonotch") ? nil : NSScreen.screens.first{ $0.isBuiltIn }?.notch
  let m0=CACurrentMediaTime(), k0=clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); let scene=CollapseScene(desktop:desk,notch:notch,sound:sound)
  print(String(format:"scene built in %.0f ms, of which %.0f working",(CACurrentMediaTime()-m0)*1000,Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-k0)/1e6)); let dev=MTLCreateSystemDefaultDevice()!, q=dev.makeCommandQueue()!, r=SKRenderer(device:dev); r.scene=scene; r.ignoresSiblingOrder=true
  let W=1352,H=878; let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:W*2,height:H*2,mipmapped:false); td.usage=[.renderTarget,.shaderRead]; let tex=dev.makeTexture(descriptor:td)!
  func shot(_ n:String){ let p=MTLRenderPassDescriptor(); p.colorAttachments[0].texture=tex; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store
    let sd=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.stencil8,width:W*2,height:H*2,mipmapped:false); sd.usage = .renderTarget; sd.storageMode = .private; p.stencilAttachment.texture=dev.makeTexture(descriptor:sd)
    let c=q.makeCommandBuffer()!; r.render(withViewport:CGRect(x:0,y:0,width:W*2,height:H*2),commandBuffer:c,renderPassDescriptor:p); c.commit(); c.waitUntilCompleted()
    var b=[UInt8](repeating:0,count:W*H*16); tex.getBytes(&b,bytesPerRow:W*8,from:MTLRegionMake2D(0,0,W*2,H*2),mipmapLevel:0)
    let i=CGContext(data:&b,width:W*2,height:H*2,bitsPerComponent:8,bytesPerRow:W*8,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue|CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
    try! NSBitmapImageRep(cgImage:i).representation(using:.jpeg,properties:[:])!.write(to:URL(fileURLWithPath:".build/break-\(n).jpg")) }
  var g=SIMD2(0.0,-1.0); scene.gravitySource={ g }
  let world=scene.children[0]
  func kind(_ z:CGFloat)->[SKSpriteNode]{ world.children.compactMap{ $0 as? SKSpriteNode }.filter{ $0.zPosition==z } }
  let wins=world.children.compactMap{ $0 as? SKSpriteNode }.filter{ $0.zPosition>2 && $0.zPosition<9.5 }; print("windows:",wins.count); let made=CACurrentMediaTime()
  let icons=kind(1),slabs=kind(15),tiles=kind(16),bars=kind(20); let apple=kind(30).first
  let all=wins+icons+slabs+tiles+bars+[apple].compactMap{$0}
  var was=all.map{ $0.position }, cpu=0.0, worst=0.0, steps=0
  func stats(_ t:Double){ let d=zip(all,was).map{ hypot($0.position.x-$1.x,$0.position.y-$1.y) }; was=all.map{ $0.position }; print(String(format:"   shifted since last: mean %.2f max %.1f pt | step mean %.2f ms worst %.1f",d.reduce(0,+)/Double(d.count),d.max() ?? 0,cpu/Double(max(steps,1))*1000,worst*1000)); cpu=0;worst=0;steps=0; let mov=all.filter{ ($0.physicsBody?.isDynamic ?? false) && $0.physicsBody!.collisionBitMask != 0 }
    let sp=mov.map{ hypot($0.physicsBody!.velocity.dx,$0.physicsBody!.velocity.dy) }
    // real overlap: shrunken rotated boxes, sampled
    func bx(_ n:SKSpriteNode)->CGSize{ n.size }; func inside(_ p:CGPoint,_ n:SKSpriteNode,_ m:Double)->Bool{ let l=n.convert(p,from:world),s=bx(n); return abs(l.x)<s.width/2-m && abs(l.y)<s.height/2-m }
    var bad=0; let solid=tiles+slabs+[apple].compactMap{$0}+wins.filter{ $0.physicsBody?.categoryBitMask==2 }; print("   solid windows",wins.filter{ $0.physicsBody?.categoryBitMask==2 }.count,"passing through",wins.filter{ $0.physicsBody?.collisionBitMask==0 && $0.position.y > 0 }.count); for a in solid { for b in solid where a !== b { for u in [-0.35,0,0.35] { for v in [-0.35,0,0.35] { if inside(a.convert(CGPoint(x:bx(a).width*u,y:bx(a).height*v),to:world),b,3) { bad+=1; break } } } } }
    let off=mov.filter{ !CGRect(x:-2,y:-2,width:1356,height:882).contains($0.position) }.count
    print(String(format:"t=%5.2f moving>8: %2d  mean %6.1f  max %6.0f  overlaps %2d  off-screen %d  asleep %d/%d",t,sp.filter{ $0>8 }.count,sp.reduce(0,+)/Double(max(sp.count,1)),sp.max() ?? 0,bad,off,mov.filter{ $0.physicsBody!.isResting }.count,mov.count),apple.map{ String(format:"apple %.0f,%.0f",$0.position.x,$0.position.y) } ?? "") }
  let mode=args[1], hz=args.contains("60") ? 60.0 : 120.0; var t=0.0
  let shots=(args.first{ $0.hasPrefix("shots=") }?.dropFirst(6).split(separator:",").map{ Double($0)! }) ?? []; let end=Double(args.first{ $0.hasPrefix("end=") }?.dropFirst(4) ?? "7")!
  var si=0, began=false, lastStat = -1.0
  let start=Date(); lab(scene,mode)
  while t<end { scene_step(t); let c0=clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), e0=clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID); r.update(atTime:100+t); let dt=Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)-c0)/1e9; allcpu.append(dt*1000); procpu += Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-e0)/1e9; cpu+=dt; worst=max(worst,dt); steps+=1; if !began, t>0.05 { began=true; scene.begin() }
    script(scene,mode,t,&g,all,world)
    if si<shots.count, t>=shots[si] { shot("\(mode)\(si)"); si+=1 }
    if t-lastStat>=(t<4 ? 0.5 : 1) { lastStat=t; stats(t) }; t+=1/hz }
  let z=allcpu.dropFirst(5).sorted(); print(String(format:"thread CPU per frame: median %.2f 95%% %.2f 99%% %.2f worst %.2f ms, over 8.3: %.1f%%, whole process mean %.2f",z[z.count/2],z[z.count*95/100],z[z.count*99/100],z.last!,Double(z.filter{$0>8.3}.count)/Double(z.count)*100,procpu/Double(allcpu.count)*1000))
  print(String(format:"simulated %.1f s in %.1f s",end,Date().timeIntervalSince(start)))
}
func scene_step(_ t:Double){}
func lab(_ s:CollapseScene,_ m:String){}
