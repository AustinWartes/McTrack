import SwiftUI
import UIKit
import Foundation
import ARKit
import SceneKit
import AVFoundation
import CoreImage
import simd
import Vision
import ImageIO

struct HDRShot {
    let pose: simd_float4x4
    let k: simd_float3x3
    let w: Int
    let h: Int
    let rgb: [Float]
}

// First-pass radiance estimate from ARKit's processed camera stream, not RAW.
enum HDRBake {
    // Robust pairwise log-radiance ratios on common spherical directions.
    // Regularized graph solve keeps corrections modest and preserves HDR range.
    static func overlapGains(_ shots: [HDRShot], _ views: [simd_float4x4]) -> [SIMD3<Float>] {
        var edges: [(Int,Int,SIMD3<Float>,Float)] = []
        func sample(_ s: HDRShot, _ u: Int, _ v: Int) -> SIMD3<Float> {
            let j = (v*s.w+u)*3
            return SIMD3(s.rgb[j],s.rgb[j+1],s.rgb[j+2])
        }
        for i in shots.indices { for j in shots.indices where j > i {
            let a = shots[i], b = shots[j]
            let transform = simd_mul(views[j],simd_inverse(views[i]))
            var ratios: [[Float]] = [[],[],[]]
            let step = max(8,min(a.w,a.h)/32)
            for y in stride(from:step,to:a.h-step,by:step) { for x in stride(from:step,to:a.w-step,by:step) {
                let dx = (Float(x)-a.k.columns.2.x)/a.k.columns.0.x
                let dy = (a.k.columns.2.y-Float(y))/a.k.columns.1.y
                let q = simd_mul(transform,SIMD4<Float>(dx,dy,-1,0))
                let z = -q.z
                if z <= 0.1 { continue }
                let u = b.k.columns.0.x*q.x/z+b.k.columns.2.x
                let v = b.k.columns.2.y-b.k.columns.1.y*q.y/z
                if u < 4 || v < 4 || u >= Float(b.w-4) || v >= Float(b.h-4) { continue }
                let p = sample(a,x,y), r = sample(b,Int(u),Int(v))
                for c in 0..<3 where p[c] > 0.008 && r[c] > 0.008 && p[c].isFinite && r[c].isFinite {
                    ratios[c].append(log(p[c]/r[c]))
                }
            } }
            if ratios.allSatisfy({ $0.count >= 24 }) {
                var delta = SIMD3<Float>.zero
                for c in 0..<3 { ratios[c].sort(); delta[c] = ratios[c][ratios[c].count/2] }
                let confidence = min(Float(1),Float(ratios[0].count)/100)
                edges.append((i,j,delta,confidence))
            }
        } }
        var offsets = [SIMD3<Float>](repeating:.zero,count:shots.count)
        for _ in 0..<60 {
            var sums = [SIMD3<Float>](repeating:.zero,count:shots.count)
            var weights = [Float](repeating:0.35,count:shots.count)
            for (i,j,d,w) in edges {
                sums[i] += (offsets[j]-d)*w; sums[j] += (offsets[i]+d)*w
                weights[i] += w; weights[j] += w
            }
            for i in offsets.indices { offsets[i] = offsets[i]*0.5 + (sums[i]/weights[i])*0.5 }
        }
        return offsets.map { v in SIMD3<Float>(exp(max(-0.7,min(0.7,v.x))),exp(max(-0.7,min(0.7,v.y))),exp(max(-0.7,min(0.7,v.z)))) }
    }
    // Match textured patches in the ARKit-predicted overlap. Estimate bounded
    // world-space rotation corrections; reject ambiguous or inconsistent matches.
    struct LocalWarp {
        static let size = 12
        var offsets = [SIMD2<Float>](repeating:.zero,count:size*size)
        func sample(_ u:Float,_ v:Float,_ w:Int,_ h:Int) -> SIMD2<Float> {
            let x = max(0,min(Float(Self.size-1),u/Float(w-1)*Float(Self.size-1)))
            let y = max(0,min(Float(Self.size-1),v/Float(h-1)*Float(Self.size-1)))
            let ix = min(Self.size-2,Int(x)), iy = min(Self.size-2,Int(y))
            let fx = x-Float(ix), fy = y-Float(iy), n = Self.size
            let a = offsets[iy*n+ix]*(1-fx)+offsets[iy*n+ix+1]*fx
            let b = offsets[(iy+1)*n+ix]*(1-fx)+offsets[(iy+1)*n+ix+1]*fx
            return a*(1-fy)+b*fy
        }
    }
    static func refinedViews(_ shots: [HDRShot]) -> ([simd_float4x4],[LocalWarp]) {
        let views = shots.map { simd_inverse($0.pose) }
        var edges: [(Int,Int,SIMD3<Float>)] = []
        var pairs: [(Int,Int,SIMD2<Float>,SIMD2<Float>)] = []
        func lum(_ s: HDRShot,_ x:Int,_ y:Int) -> Float {
            let i = (y*s.w+x)*3
            return log(0.01 + max(0,0.2126*s.rgb[i]+0.7152*s.rgb[i+1]+0.0722*s.rgb[i+2]))
        }
        func ray(_ s: HDRShot,_ x:Float,_ y:Float) -> SIMD4<Float> {
            SIMD4<Float>((x-s.k.columns.2.x)/s.k.columns.0.x,(s.k.columns.2.y-y)/s.k.columns.1.y,-1,0)
        }
        func world(_ s:HDRShot,_ x:Float,_ y:Float) -> SIMD3<Float> {
            let r = simd_mul(s.pose,ray(s,x,y)); return simd_normalize(SIMD3<Float>(r.x,r.y,r.z))
        }
        for i in shots.indices { for j in shots.indices where j > i {
            let a = shots[i], b = shots[j], t = simd_mul(views[j],a.pose)
            var matches: [SIMD3<Float>] = []
            var points: [(SIMD2<Float>,SIMD2<Float>)] = []
            for y in stride(from:24,to:a.h-24,by:40) { for x in stride(from:24,to:a.w-24,by:40) {
                var patch:[(Int,Int,Float)] = []
                var ok = true
                for dy in stride(from:-6,through:6,by:3) { for dx in stride(from:-6,through:6,by:3) {
                    let q = simd_mul(t,ray(a,Float(x+dx),Float(y+dy)))
                    if q.z >= -0.1 { ok = false; continue }
                    let u = b.k.columns.0.x*q.x/(-q.z)+b.k.columns.2.x
                    let v = b.k.columns.2.y-b.k.columns.1.y*q.y/(-q.z)
                    if u < 20 || v < 20 || u >= Float(b.w-20) || v >= Float(b.h-20) { ok = false; continue }
                    patch.append((Int(u.rounded()),Int(v.rounded()),lum(a,x+dx,y+dy)))
                } }
                guard ok, patch.count == 25 else { continue }
                let mean = patch.reduce(Float(0)) { $0+$1.2 }/25
                let av = patch.map { $0.2-mean }; let energy = av.reduce(Float(0)) { $0+$1*$1 }
                if energy < 0.12 { continue }
                func score(_ dx:Int,_ dy:Int) -> Float {
                    let vals = patch.map { lum(b,$0.0+dx,$0.1+dy) }
                    let m = vals.reduce(0,+)/25
                    var dot:Float = 0, norm:Float = 0
                    for k in 0..<25 { let v = vals[k]-m; dot += av[k]*v; norm += v*v }
                    return dot/sqrt(max(0.000001,energy*norm))
                }
                var best:Float = -1, second:Float = -1; var bx=0, by=0
                for dy in stride(from:-15,through:15,by:3) { for dx in stride(from:-15,through:15,by:3) {
                    let v = score(dx,dy); if v > best { second = best; best = v; bx=dx; by=dy } else { second=max(second,v) }
                } }
                guard best > 0.85, best-second > 0.035, abs(bx)<15, abs(by)<15 else { continue }
                let mid = patch[12]
                let r1 = world(a,Float(x),Float(y)), r2 = world(b,Float(mid.0+bx),Float(mid.1+by))
                matches.append(simd_cross(r2,r1))
                points.append((SIMD2<Float>(Float(x),Float(y)),SIMD2<Float>(Float(mid.0+bx),Float(mid.1+by))))
            } }
            guard matches.count >= 6 else { continue }
            var median = SIMD3<Float>.zero
            for c in 0..<3 { let v = matches.map { $0[c] }.sorted(); median[c] = v[v.count/2] }
            let inliers = matches.filter { simd_length($0-median)<0.009 }
            if inliers.count >= 6 && inliers.count*2 >= matches.count && simd_length(median)<0.035 { edges.append((i,j,median))
                for k in matches.indices where simd_length(matches[k]-median)<0.009 {
                    pairs.append((i,j,points[k].0,points[k].1))
                }
            }
        } }
        var corrections = [SIMD3<Float>](repeating:.zero,count:shots.count)
        for _ in 0..<40 {
            var sums = [SIMD3<Float>](repeating:.zero,count:shots.count), weights = [Float](repeating:1,count:shots.count)
            for (i,j,d) in edges { sums[i] += corrections[j]-d; sums[j] += corrections[i]+d; weights[i]+=1; weights[j]+=1 }
            for i in corrections.indices { corrections[i] = corrections[i]*0.5 + sums[i]/weights[i]*0.5 }
        }
        let refined: [simd_float4x4] = shots.indices.map { i in
            let c = corrections[i], length = simd_length(c)
            if length < 0.00001 { return views[i] }
            let q = simd_quatf(angle:min(length,0.025),axis:c/length)
            let rotation = simd_float4x4(q)
            return simd_inverse(simd_mul(rotation,shots[i].pose))
        }
        // Split remaining correspondence error between both images, in their own pixel coordinates.
        let poses = refined.map { simd_inverse($0) }
        let n = LocalWarp.size
        var sums = shots.map { _ in [SIMD2<Float>](repeating:.zero,count:n*n) }
        var weights = shots.map { _ in [Float](repeating:0,count:n*n) }
        func project(_ from:Int,_ to:Int,_ p:SIMD2<Float>) -> SIMD2<Float>? {
            let q = simd_mul(refined[to],simd_mul(poses[from],ray(shots[from],p.x,p.y)))
            guard q.z < -0.1 else { return nil }
            let k = shots[to].k
            return SIMD2<Float>(k.columns.0.x*q.x/(-q.z)+k.columns.2.x,k.columns.2.y-k.columns.1.y*q.y/(-q.z))
        }
        func add(_ i:Int,_ p:SIMD2<Float>,_ residual:SIMD2<Float>) {
            guard simd_length(residual)<18 else { return }
            let gx = p.x/Float(shots[i].w-1)*Float(n-1), gy = p.y/Float(shots[i].h-1)*Float(n-1)
            for y in max(0,Int(gy)-2)...min(n-1,Int(gy)+2) {
                for x in max(0,Int(gx)-2)...min(n-1,Int(gx)+2) {
                    let dx = Float(x)-gx, dy = Float(y)-gy
                    let weight = exp(-(dx*dx+dy*dy)/1.5)
                    sums[i][y*n+x] += residual*weight*0.5
                    weights[i][y*n+x] += weight
                }
            }
        }
        for (i,j,a,b) in pairs {
            if let pb = project(i,j,a), let pa = project(j,i,b) {
                add(i,a,a-pa); add(j,b,b-pb)
            }
        }
        let warps = shots.indices.map { i -> LocalWarp in
            var warp = LocalWarp()
            for k in 0..<n*n { warp.offsets[k] = sums[i][k]/(weights[i][k]+1.5) }
            return warp
        }
        return (refined,warps)
    }
    static func write(_ shots: [HDRShot], to url: URL, progress: (Double, String) -> Void) throws -> Double {
        let w = 4096, h = 2048
        var data = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(h) +X \(w)\n".utf8)
        progress(0, "Matching overlapping image features")
        let (views, warps) = refinedViews(shots)
        progress(0.04, "Matching overlap brightness and color")
        let gains = overlapGains(shots, views)
        let fullTurn: Double = 2.0 * Double.pi
        let longitude: [Double] = (0..<w).map { x -> Double in
            let fraction: Double = (Double(x) + 0.5) / Double(w)
            return fraction * fullTurn - Double.pi
        }
        var missing = 0
        var panorama = [SIMD3<Float>](repeating: .zero, count: w*h)
        var broad = [SIMD3<Float>](repeating:.zero,count:w*h)
        var valid = [Bool](repeating: false, count: w*h)
        progress(0.08, "Projecting panorama")
        for y in 0..<h {
            let lat = Double.pi/2-(Double(y)+0.5)/Double(h)*Double.pi
            if y % 32 == 0 { progress(0.08 + 0.67 * Double(y)/Double(h), "Projecting panorama") }
            for x in 0..<w {
                let a = longitude[x]
                let d = SIMD4<Float>(Float(cos(lat)*sin(a)), Float(sin(lat)), Float(-cos(lat)*cos(a)), 0)
                var sum = SIMD3<Float>.zero, total: Float = 0
                var best = SIMD3<Float>.zero, bestWeight: Float = 0
                var secondWeight: Float = 0
                var broadSum = SIMD3<Float>.zero; var broadTotal:Float = 0
                
                for i in shots.indices {
                    let s = shots[i], q = simd_mul(views[i], d)
                    let z = -q.z
                    if z <= 0.01 { continue }
                    var u = s.k.columns.0.x*q.x/z+s.k.columns.2.x
                    var v = s.k.columns.2.y-s.k.columns.1.y*q.y/z
                    if u < 1 || v < 1 || u >= Float(s.w-2) || v >= Float(s.h-2) { continue }
                    let shift = warps[i].sample(u,v,s.w,s.h)
                    u += shift.x; v += shift.y
                    if u < 1 || v < 1 || u >= Float(s.w-2) || v >= Float(s.h-2) { continue }
                    let edge = min(min(u,Float(s.w-1)-u),min(v,Float(s.h-1)-v))
                    let shortSide: Float = Float(min(s.w, s.h))
                    let feather: Float = min(Float(1), (edge / shortSide) * Float(8))
                    let z2: Float = z * z
                    let z4: Float = z2 * z2
                    let central = z4 * z4
                    let weight: Float = feather * feather * central * central * central
                    let ix = Int(u), iy = Int(v), fx = u-Float(ix), fy = v-Float(iy)
                    func pixel(_ xx: Int,_ yy: Int) -> SIMD3<Float> { let j = (yy*s.w+xx)*3; return SIMD3(s.rgb[j],s.rgb[j+1],s.rgb[j+2]) }
                    let wx: Float = 1.0 - fx
                    let wy: Float = 1.0 - fy
                    let a0: SIMD3<Float> = pixel(ix, iy) * wx
                    let a1: SIMD3<Float> = pixel(ix + 1, iy) * fx
                    let b0: SIMD3<Float> = pixel(ix, iy + 1) * wx
                    let b1: SIMD3<Float> = pixel(ix + 1, iy + 1) * fx
                    let top: SIMD3<Float> = a0 + a1
                    let bottom: SIMD3<Float> = b0 + b1
                    let topWeighted: SIMD3<Float> = top * wy
                    let bottomWeighted: SIMD3<Float> = bottom * fy
                    let p: SIMD3<Float> = (topWeighted + bottomWeighted) * gains[i]
                    let contribution: SIMD3<Float> = p * weight
                    let bw = feather * feather * z4 * z4
                    broadSum += p*bw; broadTotal += bw
                    sum += contribution
                    total += weight
                    if weight > bestWeight { secondWeight = bestWeight; bestWeight = weight; best = p }
                    else { secondWeight = max(secondWeight,weight) }

                }
                if total <= 0 { missing += 1; continue }
                let average = sum/total
                let disagreement = simd_length(average-best)/max(0.025,simd_length(best))
                let confidence = max(0,min(1,(1-secondWeight/max(bestWeight,1e-20))*3))
                let detail = max(0,min(1,(disagreement-0.025)*5))
                let mix = confidence*confidence*(3-2*confidence)*detail*0.35
                panorama[y*w+x] = average*(1-mix)+best*mix
                broad[y*w+x] = broadSum/max(broadTotal,1e-20)
                valid[y*w+x] = true
            }
        }
        progress(0.75, "Balancing broad lighting and fine detail")
        let block = 32, cw = w/block, ch = h/block
        var delta = [SIMD3<Float>](repeating:.zero,count:cw*ch)
        var counts = [Float](repeating:0,count:cw*ch)
        for y in 0..<h { for x in 0..<w where valid[y*w+x] {
            let i=y*w+x, j=(y/block)*cw+x/block
            let l = simd_length(panorama[i]); let r = simd_length(broad[i])
            let gain = max(Float(-0.35),min(Float(0.35),log((r+0.002)/(l+0.002))))
            delta[j] += SIMD3<Float>(repeating:gain); counts[j]+=1
        }}
        broad.removeAll()
        for i in delta.indices { delta[i] /= max(1,counts[i]) }
        for _ in 0..<3 {
            let old=delta
            for y in 0..<ch { for x in 0..<cw {
                var v=SIMD3<Float>.zero; var total:Float=0
                for dy in -1...1 { for dx in -1...1 { let j=min(ch-1,max(0,y+dy))*cw+(x+dx+cw)%cw; if counts[j]>0 { v+=old[j];total+=1 } }}
                delta[y*cw+x]=v/max(1,total)
            }}
        }
        for y in 0..<h { for x in 0..<w where valid[y*w+x] {
            let u=Float(x)/Float(block)-0.5, v=Float(y)/Float(block)-0.5
            let ix=Int(floor(u)),iy=Int(floor(v)),fx=u-Float(ix),fy=v-Float(iy)
            func at(_ a:Int,_ b:Int)->SIMD3<Float> { delta[min(ch-1,max(0,b))*cw+(a+cw)%cw] }
            let a=at(ix,iy)*(1-fx)+at(ix+1,iy)*fx
            let b=at(ix,iy+1)*(1-fx)+at(ix+1,iy+1)*fx
            let i=y*w+x
            let gain = exp((a*(1-fy)+b*fy).x)
            panorama[i] *= gain
        }}
        progress(0.76, "Filling coverage gaps")
        // Pull-push pyramid: average only known radiance, then interpolate missing pixels.
        var levels = [(w,h,panorama,valid)]
        while let last = levels.last, last.0 > 1 || last.1 > 1 {
            let (pw,ph,px,mask) = last
            let nw = max(1,pw/2), nh = max(1,ph/2)
            var next = [SIMD3<Float>](repeating:.zero,count:nw*nh)
            var known = [Bool](repeating:false,count:nw*nh)
            for yy in 0..<nh { for xx in 0..<nw {
                var sum = SIMD3<Float>.zero; var n: Float = 0
                for dy in 0..<2 { for dx in 0..<2 { let i = min(ph-1,yy*2+dy)*pw+min(pw-1,xx*2+dx); if mask[i] { sum += px[i]; n += 1 } } }
                if n > 0 { next[yy*nw+xx] = sum/n; known[yy*nw+xx] = true }
            } }
            levels.append((nw,nh,next,known))
        }
        if levels.count > 1 { for l in stride(from:levels.count-2,through:0,by:-1) {
            let (cw,ch,_,mask) = levels[l]; let (pw,ph,parent,_) = levels[l+1]
            for yy in 0..<ch { for xx in 0..<cw where !mask[yy*cw+xx] {
                let u = Float(xx)*0.5-0.25, v = Float(yy)*0.5-0.25
                let ix = Int(floor(u)), iy = Int(floor(v)); let fx = u-Float(ix), fy = v-Float(iy)
                func at(_ x:Int,_ y:Int)->SIMD3<Float> { parent[min(ph-1,max(0,y))*pw+((x%pw)+pw)%pw] }
                let a = at(ix,iy)*(1-fx)+at(ix+1,iy)*fx
                let b = at(ix,iy+1)*(1-fx)+at(ix+1,iy+1)*fx
                levels[l].2[yy*cw+xx] = a*(1-fy)+b*fy
            } }
        } }
        panorama = levels[0].2
        levels.removeAll()
        progress(0.88, "Saving HDRI")
        for y in 0..<h {
            if y % 64 == 0 { progress(0.88+0.12*Double(y)/Double(h), "Saving HDRI") }
            var channels = Array(repeating: [UInt8](repeating: 0, count: w), count: 4)
            for x in 0..<w {
                let p = panorama[y*w+x], peak = max(p.x,max(p.y,p.z))
                if peak > 1e-32 && peak.isFinite {
                    let e = Int(floor(log2(Double(peak))))+1
                    let scale = Float(256*pow(2.0,Double(-e)))
                    channels[0][x] = UInt8(clamping: Int(p.x*scale)); channels[1][x] = UInt8(clamping: Int(p.y*scale)); channels[2][x] = UInt8(clamping: Int(p.z*scale)); channels[3][x] = UInt8(clamping: e+128)
                }
            }
            data.append(contentsOf: [2,2,UInt8(w >> 8),UInt8(w & 255)])
            for c in channels { for start in stride(from: 0,to: w,by: 128) { let end = min(start+128,w); data.append(UInt8(end-start)); data.append(contentsOf: c[start..<end]) } }
        }
        try data.write(to: url, options: .atomic)
        return Double(missing)/Double(w*h)
    }
}

private struct HDRDot: Identifiable { let id: Int; let point: CGPoint }

private final class HDRController: NSObject, ObservableObject, ARSessionDelegate {
    @Published var message = "Allow exposure to settle, then begin."
    @Published var count = 0
    @Published var bakeProgress = 0.0
    @Published var aligned = false
    @Published var direction = ""
    @Published var arrow: Double?
    private var driftActive = false
    private var lastGuidance = 0.0
    @Published var dots: [HDRDot] = []
    @Published var progress: Double = 0
    @Published var active: Int?
    var viewport: CGSize = .zero
    private var completed = Set<Int>()
    private var candidate: Int?
    private var processing = false
    private var generation = 0
    private var deadline = Double.infinity
    private var lastUI = 0.0
    private var recoveryUntil = 0.0
    @Published var frozenPreview: UIImage?
        private let worker = DispatchQueue(label: "McTrack.HDR.merge", qos: .userInitiated)
    @Published var sun: SIMD3<Float>?
    @Published var direct = false
    @Published var started = false
    @Published var busy = false
    @Published var output: URL?
    let session = ARSession()
    private let ci = CIContext()
    private var targets: [SIMD3<Float>] = []
    private var shots: [HDRShot] = []
    private var sourceFolder: URL?
    private var center: SIMD3<Float>?
    private var baseDuration = 0.01
    private var baseISO: Float = 100
    private var baseline = 0.001
    private var device: AVCaptureDevice?
    private var evIndex = 0
    private var readyAt = Double.infinity
    private var lastPose: simd_float4x4?
    private var accum: [Float] = [], weights: [Float] = []
    private var reference: HDRShot?
    private var stableSince: Double?
    private let evs: [Double] = [0,-2,-4,2,4]
    override init() { super.init(); session.delegate = self; session.delegateQueue = .main }
    func run() { session.delegate = self; session.delegateQueue = .main; let config = ARWorldTrackingConfiguration(); config.worldAlignment = .gravity; session.run(config, options: [.resetTracking,.removeExistingAnchors]) }
    func stop() { generation += 1; frozenPreview = nil; restore(); session.pause() }
    private func recoverExposure() {
        generation += 1
        readyAt = .infinity
        recoveryUntil = (session.currentFrame?.timestamp ?? 0) + 0.65
        if let d = device {
            do { try d.lockForConfiguration(); defer { d.unlockForConfiguration() }; if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure } } catch { message = "Exposure reset failed: \(error.localizedDescription)" }
        }
        frozenPreview = nil
    }
    private func restore() { if let d = device { if (try? d.lockForConfiguration()) != nil { if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }; if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }; if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }; d.unlockForConfiguration() } }; device = nil }
    func logSun() { if let f = session.currentFrame { let z = f.camera.transform.columns.2; sun = -SIMD3(z.x,z.y,z.z); message = "Sun direction saved (intensity not measured)." } }
    func begin() {
        guard let f = session.currentFrame, let d = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera, d.isExposureModeSupported(.custom) else { message = "Manual exposure unavailable on this ARKit camera."; return }
        guard !direct || sun != nil else { message = "Log the sun direction first."; return }
        do { try d.lockForConfiguration(); if d.isWhiteBalanceModeSupported(.locked) { d.whiteBalanceMode = .locked }; if d.isFocusModeSupported(.locked) { d.focusMode = .locked }; d.unlockForConfiguration() } catch { message = error.localizedDescription; return }
        device = d; baseDuration = max(0.00001,CMTimeGetSeconds(d.exposureDuration)); baseISO = d.iso; baseline = baseDuration*Double(baseISO)
        center = nil
        let z = f.camera.transform.columns.2; let heading = atan2(Double(-z.x),Double(-z.z))
        targets = []
        for (lat,n) in [(0.0,8),(45.0,6),(-45.0,6),(90.0,1),(-90.0,1)] {
            let b = lat*Double.pi/180
            for i in 0..<n { let a = heading+Double(i)*2*Double.pi/Double(n); targets.append(SIMD3(Float(cos(b)*sin(a)),Float(sin(b)),Float(-cos(b)*cos(a)))) }
        }
        started = true; message = "Aim at any white dot and hold still."
    }
    private func setExposure(_ timestamp: Double) {
        guard let d = device else { return }
        let requested = baseDuration * Double(baseISO) * pow(2,evs[evIndex]); let format = d.activeFormat
        let maximum = min(CMTimeGetSeconds(format.maxExposureDuration), 1.0 / 30.0)
        let duration = max(CMTimeGetSeconds(format.minExposureDuration), min(maximum, requested / Double(baseISO)))
        let iso = min(format.maxISO,max(format.minISO,Float(requested/duration)))
        generation += 1
        let token = generation
        deadline = timestamp + 5
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self = self, self.generation == token, self.busy else { return }
            self.retry("Exposure stalled. Aim again to retry.")
        }
        do {
            try d.lockForConfiguration()
            readyAt = .infinity
            d.setExposureModeCustom(duration: CMTime(seconds: duration, preferredTimescale: 1000000000), iso: iso) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self = self, self.generation == token else { return }
                    self.readyAt = (self.session.currentFrame?.timestamp ?? timestamp) + max(0.20, duration * 2)
                }
            }
            d.unlockForConfiguration()
        } catch { retry(error.localizedDescription) }
    }
    private func retry(_ text: String) {
        recoverExposure(); busy = false; processing = false; stableSince = nil
        accum = []; weights = []; reference = nil
        active = nil; candidate = nil; progress = 0; message = text
    }
    func session(_ session: ARSession, didUpdate f: ARFrame) {
        guard started, count < targets.count, output == nil else { return }
        let pose = f.camera.transform, z = pose.columns.2, p = pose.columns.3
        let position = SIMD3<Float>(p.x,p.y,p.z)
        let forward = -SIMD3<Float>(z.x,z.y,z.z)
        let remaining = targets.indices.filter { !completed.contains($0) }
        let nearest = remaining.max { simd_dot(forward,targets[$0]) < simd_dot(forward,targets[$1]) }
        let selected = busy ? active : nearest
        let alignment: Float = selected.map { simd_dot(forward,targets[$0]) } ?? -1
        if f.timestamp - lastUI > 0.05 {
            lastUI = f.timestamp
            let orientation = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.interfaceOrientation ?? .portrait
            if viewport.width > 0 && viewport.height > 0 {
                dots = remaining.compactMap { i in
                    guard simd_dot(forward,targets[i]) > 0 else { return nil }
                    let world = position + targets[i] * 10
                    let point = f.camera.projectPoint(world, orientation: orientation, viewportSize: viewport)
                    guard point.x.isFinite, point.y.isFinite, point.x >= 0, point.y >= 0, point.x <= viewport.width, point.y <= viewport.height else { return nil }
                    return HDRDot(id:i,point:point)
                }
            }
            aligned = alignment > 0.985
            if let i = nearest, !busy, alignment < 0.985 {
                let local = simd_mul(simd_inverse(pose), SIMD4<Float>(targets[i], 0))
                var x = Double(local.x), y = Double(-local.y)
                switch orientation {
                case .portrait: (x,y) = (-y,x)
                case .landscapeLeft: (x,y) = (-x,-y)
                default: break
                }
                arrow = abs(x)+abs(y) < 0.001 ? 90 : atan2(y,x)*180/Double.pi+90
            } else { arrow = nil }
            if let center = center, f.timestamp-lastGuidance > 0.7 {
                lastGuidance = f.timestamp
                let delta = center-position
                let drift = simd_length(delta)
                driftActive = driftActive ? drift > 0.18 : drift > 0.30
                if driftActive {
                    let local = simd_mul(simd_inverse(pose),SIMD4<Float>(delta,0))
                    let right = SIMD3<Float>(pose.columns.0.x,0,pose.columns.0.z)
                    let horizontal = SIMD3<Float>(forward.x,0,forward.z)
                    let dx = simd_length(right) > 0.1 ? simd_dot(delta,simd_normalize(right)) : local.x
                    let dz = simd_length(horizontal) > 0.1 ? simd_dot(delta,simd_normalize(horizontal)) : -local.z
                    if abs(delta.y) > max(abs(dx),abs(dz)) { direction = delta.y > 0 ? "Raise phone" : "Lower phone" }
                    else if abs(dx) > abs(dz) { direction = dx > 0 ? "Move right" : "Move left" }
                    else { direction = dz > 0 ? "Move forwards" : "Move backwards" }
                } else { direction = "" }
            }
        }
        if processing { return }
        if !busy {
            guard f.timestamp >= recoveryUntil else { return }
            guard let i = nearest, alignment > 0.985, case .normal = f.camera.trackingState else { stableSince = nil; candidate = nil; active = nil; progress = 0; return }
            if candidate != i { candidate = i; stableSince = f.timestamp; active = i; progress = 0 }
            guard f.timestamp-(stableSince ?? f.timestamp) > 0.30 else { return }
            if let d = device {
                baseDuration = max(0.00001, CMTimeGetSeconds(d.exposureDuration)); baseISO = d.iso
                if count == 0 { baseline = baseDuration * Double(baseISO) }
            }
            busy = true; evIndex = 0; reference = nil; accum = []; weights = []; lastPose = pose; active = i; setExposure(f.timestamp); return
        }
        if f.timestamp > deadline { retry("Exposure timed out. Aim again to retry."); return }
        guard f.timestamp >= readyAt else { return }
        guard let last = lastPose, alignment > 0.966, simd_dot(forward,-SIMD3<Float>(last.columns.2.x,last.columns.2.y,last.columns.2.z)) > 0.996 else { retry("Hold steady while exposures are captured."); return }
        guard let d = device else { retry("Camera unavailable."); return }
        let buffer = f.capturedImage
        let k0 = f.camera.intrinsics
        let ratio = Float(max(1e-9,CMTimeGetSeconds(d.exposureDuration)*Double(d.iso)/baseline))
        let duration = CMTimeGetSeconds(d.exposureDuration), iso = d.iso
        let pointID = active ?? -1, bracketID = evIndex
        if sourceFolder == nil {
            let root = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("HDRI")
            let folder = root.appendingPathComponent(UUID().uuidString)
            do { try FileManager.default.createDirectory(at:folder.appendingPathComponent("Sources"),withIntermediateDirectories:true); sourceFolder = folder } catch { retry(error.localizedDescription); return }
        }
        let archive = sourceFolder!
        let token = generation, oldRef = reference, oldAccum = accum, oldWeights = weights
        let finalExposure = evIndex == evs.count-1
        let context = ci
        processing = true
        worker.async { [weak self] in
            let image = CIImage(cvPixelBuffer:buffer)
            let scale = min(CGFloat(1),960/image.extent.width)
            let resized = image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
            let w = Int(resized.extent.width), h = Int(resized.extent.height)
            var bytes = [UInt8](repeating:0,count:w*h*4)
            bytes.withUnsafeMutableBytes { ptr in if let address = ptr.baseAddress { context.render(resized,toBitmap:address,rowBytes:w*4,bounds:CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h)),format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)) } }
            var k = k0; k.columns.0.x *= Float(scale); k.columns.1.y *= Float(scale); k.columns.2.x *= Float(scale); k.columns.2.y *= Float(scale)
            do {
                let base = archive.appendingPathComponent("Sources/point-\(pointID)-ev-\(bracketID)")
                try Data(bytes).write(to:base.appendingPathExtension("rgba"),options:.atomic)
                let info: [String:Any] = ["width":w,"height":h,"pose":HDRArchive.matrix(pose),"intrinsics":HDRArchive.matrix(k),"ratio":ratio,"duration":duration,"iso":iso,"format":"RGBA8 sRGB"]
                try JSONSerialization.data(withJSONObject:info).write(to:base.appendingPathExtension("json"),options:.atomic)
            } catch { DispatchQueue.main.async { if self?.generation == token { self?.retry(error.localizedDescription) } }; return }
            let ref = oldRef ?? HDRShot(pose:pose,k:k,w:w,h:h,rgb:[])
            guard ref.w == w, ref.h == h else { DispatchQueue.main.async { if self?.generation == token { self?.retry("Image size changed. Retry point.") } }; return }
            var a = oldRef == nil ? [Float](repeating:0,count:w*h*3) : oldAccum
            var weights = oldRef == nil ? a : oldWeights
            let lut: [Float] = (0...255).map { n in let v = Float(n)/255; return v <= 0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4) }
            let relative = simd_mul(simd_inverse(pose),ref.pose)
            for i in 0..<w*h {
                let x = Float(i%w), y = Float(i/w)
                let ray = SIMD4<Float>((x-ref.k.columns.2.x)/ref.k.columns.0.x,(ref.k.columns.2.y-y)/ref.k.columns.1.y,-1,0)
                let q = simd_mul(relative,ray)
                guard q.z < -0.01 else { continue }
                let u = k.columns.0.x*q.x/(-q.z)+k.columns.2.x
                let v = k.columns.2.y-k.columns.1.y*q.y/(-q.z)
                guard u >= 0, v >= 0, u < Float(w-1), v < Float(h-1) else { continue }
                let j = Int(v.rounded())*w+Int(u.rounded())
                for c in 0..<3 { let n = Int(bytes[j*4+c]); let v = Float(n)/255; let weight = max(Float(0.00001),1-abs(2*v-1)); a[i*3+c] += lut[n]/ratio*weight; weights[i*3+c] += weight } }
            if finalExposure { for i in a.indices { a[i] /= max(weights[i],0.00001) } }
            DispatchQueue.main.async {
                guard let self = self, self.generation == token else { return }
                self.processing = false; self.reference = ref; self.accum = a; self.weights = weights
                self.evIndex += 1; self.progress = Double(self.evIndex)/5
                self.message = "Exposure \(self.evIndex) / 5"
                if !finalExposure { self.setExposure(self.session.currentFrame?.timestamp ?? 0); return }
                guard let id = self.active else { self.retry("Retry point."); return }
                if self.center == nil { let p = ref.pose.columns.3; self.center = SIMD3<Float>(p.x,p.y,p.z) }
                let shot = HDRShot(pose:ref.pose,k:ref.k,w:w,h:h,rgb:a)
                do { try HDRArchive.save(shot, folder:archive, id:id) } catch { self.retry(error.localizedDescription); return }
                self.shots.append(shot)
                self.recoverExposure()
                self.completed.insert(id); self.dots.removeAll { $0.id == id }; self.count += 1
                self.busy = false; self.stableSince = nil; self.active = nil; self.candidate = nil; self.progress = 0
                self.accum = []; self.weights = []; self.reference = nil
                self.message = "Point captured. Aim at another dot."
                UIImpactFeedbackGenerator(style:.light).impactOccurred()
                if self.count == self.targets.count { self.bake() }
            }
        }
    }
    private func bake() {
        stop(); busy = true; message = "Building 4K HDR panorama…"; let captured = shots; let sunDirection = sun; let savedFolder = sourceFolder
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            do { let root = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("HDRI",isDirectory:true); let folder = savedFolder ?? root.appendingPathComponent(UUID().uuidString,isDirectory:true); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true); let url = folder.appendingPathComponent("Environment.hdr"); let rebuilt = HDRBracket.rebuild(folder,fallback:captured) { value, stage in DispatchQueue.main.async { self?.bakeProgress = value; self?.message = stage } }; let missing = try HDRBake.write(rebuilt.shots,to:url) { value, stage in DispatchQueue.main.async { self?.bakeProgress = 0.25+0.75*value; self?.message = stage } }; var meta: [String:Any] = ["uncoveredFraction":missing,"radiance":"approximate processed ARKit exposure brackets","width":4096,"height":2048,"captureDate":ISO8601DateFormatter().string(from:Date()),"reconstructionWarning":rebuilt.warning ?? "None"]; if let s = sunDirection { meta["sunDirectionARKit"] = [s.x,s.y,s.z] }; try JSONSerialization.data(withJSONObject:meta,options:.prettyPrinted).write(to:folder.appendingPathComponent("hdri.json")); DispatchQueue.main.async { self?.output = url; self?.busy = false; self?.message = rebuilt.warning ?? String(format:"Finished • %.1f%% uncovered",missing*100) } } catch { DispatchQueue.main.async { self?.busy = false; self?.message = error.localizedDescription } }
        }
    }
}
private struct HDRPreview: UIViewRepresentable {
    let session: ARSession
    func makeUIView(context: Context) -> ARSCNView { let view = ARSCNView(); view.session = session; return view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
struct HDRCaptureView: View {
    @StateObject private var model = HDRController()
    @State private var selected = false
    @State private var naming = false
    @State private var captureName = ""
    @State private var nameError: String?
    let close: () -> Void
    private let coral = Color(red:1,green:0.32,blue:0.42)
    private func choice(_ title: String, _ subtitle: String, _ symbol: String, _ direct: Bool) -> some View {
        Button { model.direct = direct; selected = true } label: {
            VStack(spacing:16) { Image(systemName:symbol).font(.system(size:58,weight:.light)).foregroundStyle(coral); Text(title).font(.system(.title2,design:.rounded,weight:.semibold)); Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.65)) }
                .frame(maxWidth:.infinity,maxHeight:.infinity).padding().background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:24)).overlay(RoundedRectangle(cornerRadius:24).stroke(coral.opacity(0.45)))
        }.buttonStyle(.plain)
    }
    var body: some View {
        Group {
            if !selected {
                VStack(spacing:16) {
                    HStack { Button(action:close) { Image(systemName:"chevron.left") }; Spacer(); Text("Capture HDRI").font(.headline); Spacer() }
                    Text("Choose your lighting environment").font(.system(.title3,design:.rounded,weight:.semibold)).padding(.vertical,12)
                    GeometryReader { geo in
                        let layout = geo.size.width > geo.size.height * 1.35 ? AnyLayout(HStackLayout(spacing:16)) : AnyLayout(VStackLayout(spacing:16))
                        layout {
                            choice("Direct sunlight","Visible sun or direct sun rays","sun.max",true)
                            choice("Indirect / artificial","Shade, overcast or indoor lights","cloud.sun",false)
                        }
                    }
                }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(red:0.07,green:0.075,blue:0.09))
            } else {
                GeometryReader { geo in
                    ZStack {
                        if model.count < 22 { HDRPreview(session:model.session) } else { Color(red:0.07,green:0.075,blue:0.09).ignoresSafeArea() }
                        
                        if model.started && model.count < 22 {
                            ForEach(model.dots) { dot in
                                ZStack {
                                    Circle().fill(.white.opacity(model.active == dot.id ? 0.22 : 0.95))
                                    if model.active == dot.id {
                                        HDRPie(fraction:model.progress).fill(coral.opacity(0.9))
                                        Circle().stroke(coral,lineWidth:2)
                                    }
                                }.frame(width:28,height:28).shadow(color:.black.opacity(0.55),radius:4).shadow(color:.black.opacity(0.35),radius:1).position(dot.point)
                            }
                            Circle().stroke(model.aligned ? coral : .white.opacity(0.85),lineWidth:2).frame(width:76,height:76)
                            if let angle = model.arrow {
                                Image(systemName:"arrowtriangle.up.fill").font(.system(size:15,weight:.bold)).foregroundStyle(coral).shadow(color:.black,radius:3).offset(y:-49).rotationEffect(.degrees(angle))
                            }
                        } else if model.direct && model.sun == nil { Circle().stroke(coral,lineWidth:2).frame(width:76,height:76) }
                        VStack(spacing:12) {
                            HStack { Button(action:close) { Image(systemName:"chevron.left").padding(10).background(.black.opacity(0.5),in:Circle()) }.disabled(model.count == 22 && (model.busy || model.output != nil)); Spacer(); Text(model.count == 22 ? "Reconstructing HDRI" : "Capture HDRI").font(.headline); Spacer() }.padding()
                            Spacer()
                            if model.count == 22 { Image(systemName: model.output != nil ? "checkmark.circle" : "globe").font(.system(size:54,weight:.light)).foregroundStyle(coral) }
                            VStack(spacing:10) {
                                Text(model.message).font(.system(.subheadline,design:.rounded,weight:.medium))
                                if !model.direction.isEmpty && model.count < 22 { Text("For better results, " + model.direction.lowercased()).font(.caption.weight(.semibold)).foregroundStyle(coral) }
                                if !model.started {
                                    if model.direct && model.sun == nil { Button("Log Sun Direction") { model.logSun() }.buttonStyle(.borderedProminent); Text("Align using the screen. Never look directly at the sun.").font(.caption) }
                                    else { Button("Begin Capture") { model.begin() }.buttonStyle(.borderedProminent) }
                                } else {
                                    ProgressView(value:Double(model.count),total:22).tint(coral)
                                    Text("\(model.count) / 22 points").font(.caption.monospacedDigit())
                                    if model.output != nil { Button("Name HDRI") { naming = true }.buttonStyle(.borderedProminent); Text("Saved to HDRI Library").font(.caption) }
                                    else if model.count == 22 && model.busy { ProgressView(value:model.bakeProgress).tint(coral); Text("\(Int(model.bakeProgress*100))% · Keep McTrack open until finished.").font(.caption) }
                                }
                            }.padding().frame(maxWidth: model.count == 22 ? 460 : .infinity).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:18)).padding()
                            if model.count == 22 { Spacer() }
                        }
                    }.onAppear { model.viewport = geo.size; model.run(); UIApplication.shared.isIdleTimerDisabled = true }.onChange(of:geo.size) { size in model.viewport = size }.onDisappear { model.stop(); UIApplication.shared.isIdleTimerDisabled = false }
                }
            }
        }.foregroundStyle(.white).tint(coral).preferredColorScheme(.dark)
        .onChange(of:model.output) { url in if url != nil { naming = true } }
        .sheet(isPresented:$naming) {
            VStack {
                RenamePanel(title:"Name your HDRI",name:$captureName,save:{
                    guard let url = model.output else { return }
                    do { try LibraryNames.write(captureName,to:url.deletingLastPathComponent()); naming = false; close() }
                    catch { nameError = error.localizedDescription }
                },cancel:nil)
                if let nameError { Text(nameError).font(.caption).foregroundStyle(.red) }
            }.interactiveDismissDisabled()
        }
    }
}
private struct HDRPie: Shape {
    var fraction: Double
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x:rect.midX,y:rect.midY)
        var p = Path(); p.move(to:center)
        p.addArc(center:center,radius:min(rect.width,rect.height)/2,startAngle:.degrees(-90),endAngle:.degrees(-90+360*fraction),clockwise:false)
        p.closeSubpath(); return p
    }
}

struct HDRLibraryView: View {
    let close: () -> Void
    var embedded = false
    @State private var rename: URL?
    @State private var name = ""
    @State private var revision = 0
    @State private var selecting = false
    @State private var selection = Set<URL>()
    @State private var confirmDelete = false
    @State private var error: String?
    private var files: [URL] {
        let root = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("HDRI")
        return ((try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []).map { $0.appendingPathComponent("Environment.hdr") }.filter { FileManager.default.fileExists(atPath:$0.path) }.sorted { HDRArchive.newer($0.deletingLastPathComponent(),$1.deletingLastPathComponent()) }
    }
    var body: some View {
        NavigationStack {
            List {
                if files.isEmpty { Text("No completed HDRIs yet.").foregroundStyle(.secondary) }
                ForEach(files,id:\.self) { url in
                    let folder = url.deletingLastPathComponent()
                    VStack(alignment:.leading,spacing:12) {
                        HStack {
                            if selecting { Button { if selection.contains(folder) { selection.remove(folder) } else { selection.insert(folder) } } label: { Image(systemName:selection.contains(folder) ? "checkmark.circle.fill" : "circle") }.buttonStyle(.borderless) }; Text(LibraryNames.read(folder, fallback:"Environment HDRI")).font(.headline)
                            Spacer()
                            Button { name = LibraryNames.read(folder,fallback:"Environment HDRI"); rename = folder } label: { Image(systemName:"pencil") }.buttonStyle(.borderless)
                        }
                        if let date = (try? url.resourceValues(forKeys:[.creationDateKey]))?.creationDate { Text(date.formatted()).font(.caption).foregroundStyle(.secondary) }
                        ShareLink(item:url) { Label("Export HDRI",systemImage:"square.and.arrow.up") }.buttonStyle(.borderless)
                        let metadata = folder.appendingPathComponent("hdri.json")
                        if FileManager.default.fileExists(atPath:metadata.path) { ShareLink(item:metadata) { Label("Export metadata",systemImage:"doc.text") }.buttonStyle(.borderless) }
                    }.padding(.vertical,6)
                }
            }.id(revision).safeAreaInset(edge:.bottom) { HStack { Button(selecting ? "Cancel" : "Select") { selecting.toggle(); selection.removeAll() }; Spacer(); if selecting { Button("Select all") { selection = Set(files.map { $0.deletingLastPathComponent() }) }; Button("Delete (\(selection.count))",role:.destructive) { confirmDelete = true }.disabled(selection.isEmpty) } }.padding().background(.ultraThinMaterial) }
            .confirmationDialog("Permanently delete selected HDRIs?",isPresented:$confirmDelete,titleVisibility:.visible) { Button("Delete",role:.destructive) { for folder in selection { do { try FileManager.default.removeItem(at:folder) } catch { self.error = error.localizedDescription } }; selection.removeAll(); selecting = false; revision += 1 } }
            .navigationTitle("HDRI Library").toolbar { if !embedded { ToolbarItem(placement:.topBarTrailing) { Button("Done",action:close) } } }
            .alert("Rename HDRI",isPresented:Binding(get:{rename != nil},set:{if !$0 {rename = nil}})) {
                TextField("Name",text:$name)
                Button("Save") { if let folder = rename { do { try LibraryNames.write(name,to:folder); revision += 1 } catch { self.error = error.localizedDescription } }; rename = nil }
                Button("Cancel",role:.cancel) { rename = nil }
            }.alert("Could not rename",isPresented:Binding(get:{error != nil},set:{if !$0 {error = nil}})) { Button("OK") {error = nil} } message: {Text(error ?? "")}
        }.tint(Color(red:1,green:0.32,blue:0.42))
    }
}
