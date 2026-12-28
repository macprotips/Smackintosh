// Puts pictures side by side: swift sheet.swift out cols width files... [crop=x,y,w,h in px, top-left]
import AppKit
var a=Array(CommandLine.arguments.dropFirst()); var crop:CGRect?; a.removeAll{ if $0.hasPrefix("crop="){ let v=$0.dropFirst(5).split(separator:",").map{Double($0)!}; crop=CGRect(x:v[0],y:v[1],width:v[2],height:v[3]); return true }; return false }
let out=a[0],cols=Int(a[1])!,w=Double(a[2])!; let im=a[3...].map{ f->CGImage in let i=NSBitmapImageRep(data:try! Data(contentsOf:URL(fileURLWithPath:f)))!.cgImage!; return crop.map{ i.cropping(to:$0)! } ?? i }
let h=(w*Double(im[0].height)/Double(im[0].width)).rounded(), rows=(im.count+cols-1)/cols
let c=CGContext(data:nil,width:Int(w)*cols,height:Int(h)*rows,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!; c.interpolationQuality = .high
for (k,i) in im.enumerated(){ c.draw(i,in:CGRect(x:Double(k%cols)*w,y:Double(rows-1-k/cols)*h,width:w-4,height:h-4)) }
try! NSBitmapImageRep(cgImage:c.makeImage()!).representation(using:.jpeg,properties:[.compressionFactor:0.9])!.write(to:URL(fileURLWithPath:out))
