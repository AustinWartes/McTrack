import Foundation
import simd

// Rebuild brackets from retained samples. Pose-based prediction followed by
// local normalized correlation; no assumptions about absolute scene depth.
enum HDRBracket {
    struct Sample {
        let shot: HDRShot
        let bytes: [UInt8]
        let ratio: Float
        func gray(_ x: Int, _ y: Int) -> Float {
            let i = (y*shot.w+x)*4
            return Float(bytes[i])*0.299 + Float(bytes[i+1])*0.587 + Float(bytes[i+2])*0.114
        }
    }
    static func read(_ folder: URL, _ id: Int, _ ev: Int) throws -> Sample {
        let base = folder.appendingPathComponent("Sources/point-\(id)-ev-\(ev)")
        let d = try JSONSerialization.jsonObject(with: Data(contentsOf:base.appendingPathExtension("json"))) as? [String:Any]
        guard let d, let w=d["width"] as? Int, let h=d["height"] as? Int, w>0,h>0,w<=4096,h<=4096, let p=d["pose"] as? [NSNumber],p.count==16,let k=d["intrinsics"] as? [NSNumber],k.count==9,let r=d["ratio"] as? NSNumber,r.floatValue.isFinite,r.floatValue>0 else { throw CocoaError(.fileReadCorruptFile) }
        let a=p.map{$0.floatValue}, b=k.map{$0.floatValue}
        guard a.allSatisfy({$0.isFinite}),b.allSatisfy({$0.isFinite}),b[0]>0,b[4]>0 else { throw CocoaError(.fileReadCorruptFile) }
        let pose=simd_float4x4(columns:(SIMD4(a[0],a[1],a[2],a[3]),SIMD4(a[4],a[5],a[6],a[7]),SIMD4(a[8],a[9],a[10],a[11]),SIMD4(a[12],a[13],a[14],a[15])))
        let intr=simd_float3x3(columns:(SIMD3(b[0],b[1],b[2]),SIMD3(b[3],b[4],b[5]),SIMD3(b[6],b[7],b[8])))
        let bytes=[UInt8](try Data(contentsOf:base.appendingPathExtension("rgba")))
        guard bytes.count==w*h*4 else { throw CocoaError(.fileReadCorruptFile) }
        return Sample(shot:HDRShot(pose:pose,k:intr,w:w,h:h,rgb:[],depth:HDRDepth.load(base)),bytes:bytes,ratio:r.floatValue)
    }
    static func merge(_ samples:[Sample], useDepth:Bool = true) -> HDRShot {
        let ref=samples[0], s=ref.shot, w=s.w,h=s.h
        let lut:[Float]=(0...255).map { n in let v=Float(n)/255; return v<=0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4) }
        var sum=[Float](repeating:0,count:w*h*3)
        var weights=[Float](repeating:0,count:w*h), fallback=sum
        var shortest=[Float](repeating:.infinity,count:w*h)
        var shortestClipped=[Bool](repeating:false,count:w*h)
        for (index,other) in samples.enumerated() {
            let t=simd_mul(simd_inverse(other.shot.pose),s.pose), k=other.shot.k
            func project(_ x:Float,_ y:Float,_ depth:Float=0) -> SIMD2<Float>? {
                let ray=SIMD4<Float>((x-s.k.columns.2.x)/s.k.columns.0.x,(s.k.columns.2.y-y)/s.k.columns.1.y,-1,depth)
                let q=simd_mul(t,ray)
                guard q.z < -0.01 else { return nil }
                return SIMD2(k.columns.0.x*q.x/(-q.z)+k.columns.2.x,k.columns.2.y-k.columns.1.y*q.y/(-q.z))
            }
            var aligned:[UInt8]? = nil
            var mask=[UInt8](repeating:0,count:w*h)
            if useDepth, let depth=s.depth, other.shot.w==w,other.shot.h==h {
                var output=[UInt8](repeating:0,count:w*h*4)
                let tm=HDRArchive.matrix(t), km=HDRArchive.matrix(s.k), target=HDRArchive.matrix(k)
                let ok=other.bytes.withUnsafeBufferPointer { src in
                    depth.values.withUnsafeBufferPointer { d in
                        tm.withUnsafeBufferPointer { tr in km.withUnsafeBufferPointer { ki in target.withUnsafeBufferPointer { kt in
                            output.withUnsafeMutableBufferPointer { dst in mask.withUnsafeMutableBufferPointer { valid in
                                mc_hdr_remap(src.baseAddress,Int32(w),Int32(h),d.baseAddress,Int32(depth.w),Int32(depth.h),tr.baseAddress,ki.baseAddress,kt.baseAddress,dst.baseAddress,valid.baseAddress)
                            }}
                        }}}
                    }
                }
                if ok==1 { aligned=output }
            }
            var warp=HDRBake.LocalWarp(); let n=HDRBake.LocalWarp.size
            if index != 0 && aligned == nil {
                var offsets=warp.offsets, confidence=[Float](repeating:0,count:n*n)
                for gy in 0..<n { for gx in 0..<n {
                    let x=max(12,min(w-13,Int(Float(gx)*Float(w-1)/Float(n-1)))), y=max(12,min(h-13,Int(Float(gy)*Float(h-1)/Float(n-1))))
                    guard let center=project(Float(x),Float(y)) else { continue }
                    var patch:[(SIMD2<Float>,Float)]=[]
                    for dy in stride(from:-8,through:8,by:4) { for dx in stride(from:-8,through:8,by:4) {
                        if let p=project(Float(x+dx),Float(y+dy)) { patch.append((p,ref.gray(x+dx,y+dy))) }
                    }}
                    guard patch.count==25 else { continue }
                    let mean=patch.reduce(Float(0)){$0+$1.1}/25
                    let a=patch.map{$0.1-mean}, energy=a.reduce(Float(0)){$0+$1*$1}
                    guard energy>400 else { continue }
                    func score(_ shift:SIMD2<Float>) -> Float {
                        var b:[Float]=[]
                        for (p,_) in patch { let q=p+shift; guard q.x>=0,q.y>=0,q.x<Float(other.shot.w-1),q.y<Float(other.shot.h-1) else { return -1 }; b.append(other.gray(Int(q.x),Int(q.y))) }
                        let m=b.reduce(0,+)/25; var dot:Float=0,norm:Float=0
                        for j in 0..<25 { let v=b[j]-m; dot+=a[j]*v; norm+=v*v }
                        return dot/sqrt(max(1,energy*norm))
                    }
                    var best:Float = -1; var shift=SIMD2<Float>.zero
                    // Inverse-depth hypotheses explicitly use the measured translation.
                    var hypotheses:[Float] = [0,0.25,0.5,1,2,3]
                    if useDepth, let d=s.depth?.sample(Float(x),Float(y),w,h) { hypotheses.append(1/d) }
                    for inv in hypotheses {
                        guard let p=project(Float(x),Float(y),inv) else { continue }
                        let base=p-center
                        for dy in stride(from:-12,through:12,by:4) { for dx in stride(from:-12,through:12,by:4) {
                            let v=base+SIMD2(Float(dx),Float(dy)); if simd_length(v)>40 { continue }; let c=score(v); if c>best { best=c;shift=v }
                        }}
                    }
                    let coarse=shift
                    for dy in -2...2 { for dx in -2...2 { let v=coarse+SIMD2(Float(dx),Float(dy)); let c=score(v); if simd_length(v)<=40 && c>best { best=c;shift=v } }}
                    if best>0.88 && best>score(.zero)+0.035 { offsets[gy*n+gx]=shift;confidence[gy*n+gx]=best }
                }}
                for gy in 0..<n { for gx in 0..<n {
                    var v=SIMD2<Float>.zero; var total:Float=0.2
                    for yy in max(0,gy-2)...min(n-1,gy+2) { for xx in max(0,gx-2)...min(n-1,gx+2) { let j=yy*n+xx; let d=Float((xx-gx)*(xx-gx)+(yy-gy)*(yy-gy)); let weight=confidence[j]*exp(-d/2); v+=offsets[j]*weight;total+=weight }}
                    warp.offsets[gy*n+gx]=v/total
                }}
            }
            for y in 0..<h { for x in 0..<w {
                let j:Int
                let bytes:[UInt8]
                if let aligned {
                    guard mask[y*w+x] != 0 else {continue}
                    j=(y*w+x)*4;bytes=aligned
                } else {
                    guard var p=project(Float(x),Float(y)) else {continue}
                    p+=warp.sample(Float(x),Float(y),w,h)
                    guard p.x>=0,p.y>=0,p.x<=Float(other.shot.w-1),p.y<=Float(other.shot.h-1) else {continue}
                    j=(Int(p.y.rounded())*other.shot.w+Int(p.x.rounded()))*4;bytes=other.bytes
                }
                let i=(y*w+x)*3
                let rj=(y*w+x)*4
                let rgb=SIMD3<Float>(lut[Int(bytes[j])],lut[Int(bytes[j+1])],lut[Int(bytes[j+2])])/other.ratio
                let reference=SIMD3<Float>(lut[Int(ref.bytes[rj])],lut[Int(ref.bytes[rj+1])],lut[Int(ref.bytes[rj+2])])/ref.ratio
                let peak=Float(max(bytes[j],max(bytes[j+1],bytes[j+2])))/255
                let refPeak=Float(max(ref.bytes[rj],max(ref.bytes[rj+1],ref.bytes[rj+2])))/255
                // One weight for the entire RGB triplet. Prefer unclipped samples.
                let pixel=y*w+x
                if other.ratio < shortest[pixel] { shortest[pixel]=other.ratio; shortestClipped[pixel]=peak >= 0.98; for c in 0..<3 { fallback[i+c]=rgb[c] } }
                guard peak < 0.98 else { continue }
                var weight=max(Float(0.000001),min(1,peak*8)*min(1,max(0,0.98-peak)*12))
                if index != 0 && refPeak>0.08 && refPeak<0.92 && peak>0.04 && peak<0.96 {
                    let disagreement=abs(log((simd_length(rgb)+0.002)/(simd_length(reference)+0.002)))
                    weight *= max(peak > 0.8 ? 0.25 : 0.025,exp(-disagreement*disagreement*4))
                }
                for c in 0..<3 { sum[i+c]+=rgb[c]*weight }; weights[pixel]+=weight

            }}
        }
        for pixel in weights.indices { for c in 0..<3 { let i=pixel*3+c; sum[i] = weights[pixel]>0 && !shortestClipped[pixel] ? sum[i]/weights[pixel] : fallback[i] } }
        return HDRShot(pose:s.pose,k:s.k,w:w,h:h,rgb:sum,depth:s.depth)
    }
    static func rebuild(_ folder:URL, fallback:[HDRShot], useDepth:Bool = true, progress:(Double,String)->Void) -> (shots:[HDRShot], warning:String?) {
        var result:[HDRShot]=[]
        for id in 0..<22 {
            progress(Double(id)/22*0.25,"Aligning exposure brackets \(id+1)/22")
            do { let samples=try (0..<5).map { try read(folder,id,$0) }; result.append(merge(samples,useDepth:useDepth)) } catch { return (fallback,"Original bracket \(id+1) unreadable; used retained merged images: \(error.localizedDescription)") }
        }
        return (result,nil)
    }
}
