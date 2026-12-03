import Foundation
import ARKit
import CoreVideo

// Native camera-aligned axial depth, meters; invalid/low confidence = zero.
struct HDRDepth {
    let w: Int
    let h: Int
    let values: [Float]
    static func capture(_ data: ARDepthData?) -> HDRDepth? {
        guard let data, let confidence=data.confidenceMap else { return nil }
        let depth=data.depthMap, w=CVPixelBufferGetWidth(depth), h=CVPixelBufferGetHeight(depth)
        guard CVPixelBufferGetWidth(confidence)==w, CVPixelBufferGetHeight(confidence)==h else { return nil }
        CVPixelBufferLockBaseAddress(depth,.readOnly); CVPixelBufferLockBaseAddress(confidence,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depth,.readOnly); CVPixelBufferUnlockBaseAddress(confidence,.readOnly) }
        guard let d=CVPixelBufferGetBaseAddress(depth), let c=CVPixelBufferGetBaseAddress(confidence) else { return nil }
        var values=[Float](repeating:0,count:w*h)
        for y in 0..<h {
            let row=d.advanced(by:y*CVPixelBufferGetBytesPerRow(depth)).assumingMemoryBound(to:Float.self)
            let quality=c.advanced(by:y*CVPixelBufferGetBytesPerRow(confidence)).assumingMemoryBound(to:UInt8.self)
            for x in 0..<w where quality[x]>=2 && row[x].isFinite && row[x]>=0.2 && row[x]<=5 { values[y*w+x]=row[x] }
        }
        return HDRDepth(w:w,h:h,values:values)
    }
    func save(_ base:URL) throws {
        let header=[UInt32(w),UInt32(h)]
        var data=header.withUnsafeBytes { Data($0) }
        data.append(values.withUnsafeBytes { Data($0) })
        try data.write(to:base.appendingPathExtension("depth"),options:.atomic)
    }
    static func load(_ base:URL) -> HDRDepth? {
        guard let data=try? Data(contentsOf:base.appendingPathExtension("depth")),data.count>=8 else { return nil }
        let w=Int(data.withUnsafeBytes { $0.loadUnaligned(as:UInt32.self) }), h=Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:4,as:UInt32.self) })
        guard w>1,h>1,w<=1024,h<=1024,data.count==8+w*h*4 else { return nil }
        var values=[Float](repeating:0,count:w*h)
        _=values.withUnsafeMutableBytes { data.copyBytes(to:$0,from:8..<data.count) }
        return HDRDepth(w:w,h:h,values:values)
    }
    func sample(_ u:Float,_ v:Float,_ imageW:Int,_ imageH:Int) -> Float? {
        guard u.isFinite,v.isFinite,u>=0,v>=0,u<Float(imageW-1),v<Float(imageH-1) else { return nil }
        let x=u*Float(w-1)/Float(imageW-1), y=v*Float(h-1)/Float(imageH-1)
        let ix=min(w-2,Int(x)),iy=min(h-2,Int(y)),fx=x-Float(ix),fy=y-Float(iy)
        let a=values[iy*w+ix],b=values[iy*w+ix+1],c=values[(iy+1)*w+ix],d=values[(iy+1)*w+ix+1]
        let lo=min(min(a,b),min(c,d)),hi=max(max(a,b),max(c,d))
        guard lo>=0.2,hi<=5,hi-lo<max(0.08,lo*0.08) else { return nil }
        return (a*(1-fx)+b*fx)*(1-fy)+(c*(1-fx)+d*fx)*fy
    }
}
