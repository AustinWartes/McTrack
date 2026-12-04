import Foundation
import simd

// Same SIFT/ratio test and midpoint field as the approved offline prototype.
enum HDRFeatureAlignment {
    static func fit(_ shots:[HDRShot], folder:URL, useDepth:Bool) -> [HDRBake.LocalWarp]? {
        guard useDepth, shots.contains(where:{$0.depth != nil}) else { return nil }
        var features:[UnsafeMutableRawPointer] = []
        defer { for f in features { mc_hdr_free(f) } }
        for i in shots.indices {
            guard let raw = try? HDRBracket.read(folder,i,0), raw.shot.w == shots[i].w, raw.shot.h == shots[i].h,
                  let f = raw.bytes.withUnsafeBufferPointer({mc_hdr_features($0.baseAddress,Int32(raw.shot.w),Int32(raw.shot.h))}) else { return nil }
            features.append(f)
        }
        let n=HDRBake.LocalWarp.size
        let views=shots.map{simd_inverse($0.pose)}
        var sums=shots.map{_ in [SIMD2<Float>](repeating:.zero,count:n*n)}
        var weights=shots.map{_ in [Float](repeating:0,count:n*n)}
        func ray(_ i:Int,_ p:SIMD2<Float>) -> SIMD3<Float> {
            let k=shots[i].k
            return SIMD3((p.x-k.columns.2.x)/k.columns.0.x,(k.columns.2.y-p.y)/k.columns.1.y,-1)
        }
        func world(_ i:Int,_ r:SIMD3<Float>) -> SIMD3<Float> {
            let q=shots[i].pose*SIMD4(r.x,r.y,r.z,0); return SIMD3(q.x,q.y,q.z)
        }
        func project(_ i:Int,_ r:SIMD3<Float>) -> SIMD2<Float>? {
            let q=views[i]*SIMD4(r.x,r.y,r.z,0), k=shots[i].k
            guard q.z < -0.01 else {return nil}
            return SIMD2(k.columns.0.x*q.x / -q.z+k.columns.2.x,k.columns.2.y-k.columns.1.y*q.y / -q.z)
        }
        func center(_ i:Int)->SIMD3<Float>{let p=shots[i].pose.columns.3;return SIMD3(p.x,p.y,p.z)}
        func add(_ i:Int,_ p:SIMD2<Float>,_ obs:SIMD2<Float>) {
            let delta=obs-p; guard simd_length(delta)<=100 else{return}
            let gx=p.x/Float(shots[i].w-1)*Float(n-1), gy=p.y/Float(shots[i].h-1)*Float(n-1)
            let x0=max(0,Int(gx)-3),x1=min(n-1,Int(gx)+3),y0=max(0,Int(gy)-3),y1=min(n-1,Int(gy)+3)
            guard x0<=x1,y0<=y1 else{return}
            for y in y0...y1 {for x in x0...x1 {let dx=Float(x)-gx,dy=Float(y)-gy;let w=exp(-(dx*dx+dy*dy)/3);sums[i][y*n+x]+=delta*w;weights[i][y*n+x]+=w}}
        }
        var accepted=0
        var matches=[MCHDRMatch](repeating:MCHDRMatch(ax:0,ay:0,bx:0,by:0),count:4096)
        for i in shots.indices {for j in shots.indices where j>i {
            guard simd_dot(world(i,SIMD3(0,0,1)),world(j,SIMD3(0,0,1)))>=0.35,let depth=shots[i].depth else{continue}
            let count=matches.withUnsafeMutableBufferPointer{Int(mc_hdr_matches(features[i],features[j],$0.baseAddress,Int32($0.count)))}
            guard count>=8 else{continue}
            for m in matches.prefix(count) {
                let a=SIMD2(m.ax,m.ay),b=SIMD2(m.bx,m.by),r=world(i,ray(i,a)),s=world(j,ray(j,b))
                let dx=max(0,min(depth.w-1,Int((a.x*Float(depth.w-1)/Float(shots[i].w-1)).rounded())))
                let dy=max(0,min(depth.h-1,Int((a.y*Float(depth.h-1)/Float(shots[i].h-1)).rounded())))
                let d=depth.values[dy*depth.w+dx]
                guard d>0.2,d.isFinite,let pred=project(j,r*d+center(i)-center(j)),let base=project(j,r),simd_length(pred-b)<18,simd_length(base-b)<220 else{continue}
                let mid=simd_normalize(simd_normalize(r)+simd_normalize(s))
                guard let pa=project(i,mid),let pb=project(j,mid) else{continue}
                add(i,pa,a);add(j,pb,b);accepted+=1
            }
        }}
        guard accepted>=30 else{return nil}
        return shots.indices.map{i in
            var field=HDRBake.LocalWarp();let raw=(0..<n*n).map{sums[i][$0]/(weights[i][$0]+2)}
            for y in 0..<n {for x in 0..<n {
                var sum=SIMD2<Float>.zero;var total:Float=0
                for dy in -3...3 {for dx in -3...3 {let w=exp(-Float(dx*dx+dy*dy)/1.28);let xx=max(0,min(n-1,x+dx)),yy=max(0,min(n-1,y+dy));sum+=raw[yy*n+xx]*w;total+=w}}
                field.offsets[y*n+x]=raw[y*n+x]*0.65+sum/total*0.35
            }}
            return field
        }
    }
}
