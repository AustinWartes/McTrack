import Foundation

// Spherical coarse-label optimization. Only covered sources can own a cell.
// The seam penalty rises where two sources disagree or contain strong edges.
enum HDRSeams {
    static let width=512, height=256
    struct Sample { let id:Int; let color:SIMD3<Float>; let weight:Float }
    static func peak(_ p:SIMD3<Float>)->Float { max(p.x,max(p.y,p.z)) }
    static func distance(_ a:SIMD3<Float>,_ b:SIMD3<Float>)->Float {
        let d=a-b
        return sqrt(d.x*d.x+d.y*d.y+d.z*d.z)/max(0.03,peak(a)+peak(b))
    }
    struct Votes {
        let ids:SIMD4<Int32>; let weights:SIMD4<Float>
        func weight(_ id:Int)->Float {
            var result:Float=0
            for k in 0..<4 where ids[k]==Int32(id) { result+=weights[k] }
            return result
        }
    }
    struct Map {
        let labels:[Int32]
        func votes(_ x:Int,_ y:Int,_ w:Int,_ h:Int)->Votes {
            let u=(Float(x)+0.5)*Float(width)/Float(w)-0.5
            let v=(Float(y)+0.5)*Float(height)/Float(h)-0.5
            let ix=Int(floor(u)), iy=Int(floor(v))
            // Narrow smooth transition; most pixels belong to one coherent source.
            func ramp(_ t:Float)->Float { let a=max(0,min(1,(t-0.25)*2)); return a*a*(3-2*a) }
            let fx=ramp(u-Float(ix)), fy=ramp(v-Float(iy))
            func at(_ x:Int,_ y:Int)->Int32 { labels[max(0,min(height-1,y))*width+(x+width)%width] }
            return Votes(ids:SIMD4(at(ix,iy),at(ix+1,iy),at(ix,iy+1),at(ix+1,iy+1)),weights:SIMD4((1-fx)*(1-fy),fx*(1-fy),(1-fx)*fy,fx*fy))
        }
    }
    static func build(count:Int, samples:(Int,Int)->[Sample])->Map {
        let n=width*height
        // Dense compact tables avoid retaining full-resolution warped source images.
        var colors=[SIMD3<Float>](repeating:.zero,count:n*count)
        var costs=[Float](repeating:.infinity,count:n*count)
        var labels=[Int32](repeating:-1,count:n)
        for y in 0..<height { for x in 0..<width {
            let j=y*width+x, candidates=samples(x,y).filter{$0.weight>0 && $0.weight.isFinite}
            guard let best=candidates.max(by:{$0.weight<$1.weight}) else { continue }
            labels[j]=Int32(best.id)
            for p in candidates {
                let k=j*count+p.id
                colors[k]=p.color
                costs[k]=min(12,log(best.weight/p.weight))*0.32
            }
        }}
        func boundary(_ j:Int,_ k:Int,_ a:Int,_ b:Int)->Float {
            if a==b || b<0 { return 0 }
            let ja=j*count+a,jb=j*count+b,ka=k*count+a,kb=k*count+b
            var mismatch:Float=0, edge:Float=0
            if costs[jb].isFinite { mismatch+=distance(colors[ja],colors[jb]) }
            if costs[ka].isFinite { mismatch+=distance(colors[ka],colors[kb]) }
            if costs[ka].isFinite { edge+=distance(colors[ja],colors[ka]) }
            if costs[jb].isFinite { edge+=distance(colors[jb],colors[kb]) }
            return 0.18+1.5*mismatch+0.7*edge
        }
        // Alternating sweeps minimize a local energy; not a global graph-cut solver.
        for pass in 0..<8 {
            for index in 0..<n {
                let j=pass%2==0 ? index : n-1-index
                guard labels[j]>=0 else { continue }
                let x=j%width,y=j/width
                let neighbors=[y*width+(x+width-1)%width,y*width+(x+1)%width,max(0,y-1)*width+x,min(height-1,y+1)*width+x]
                var best=Int(labels[j]), energy=Float.infinity
                for a in 0..<count where costs[j*count+a].isFinite {
                    var e=costs[j*count+a]
                    for k in neighbors where k != j { e+=boundary(j,k,a,Int(labels[k])) }
                    if e<energy { energy=e;best=a }
                }
                labels[j]=Int32(best)
            }
        }
        return Map(labels:labels)
    }
    // Multiscale luminance-only balancing: retain selected fine detail and RGB
    // ratios, use broad overlap consensus for low-frequency exposure differences.
    // This is deliberately not a full per-source Laplacian pyramid compositor.
    static func balance(_ image:inout [SIMD3<Float>],average:inout [SIMD3<Float>],valid:[Bool],w:Int,h:Int) {
        let block=8,cw=w/block,ch=h/block
        var field=[Float](repeating:0,count:cw*ch), weights=field
        for y in 0..<h { for x in 0..<w {
            let i=y*w+x
            guard valid[i] else { continue }
            let p=peak(image[i]),q=peak(average[i])
            // Exclude emissive samples from exposure balancing.
            guard p<1,q<1 else { continue }
            let j=(y/block)*cw+x/block
            field[j]+=max(-0.25,min(0.25,log((q+0.01)/(p+0.01))))
            weights[j]+=1
        }}
        average.removeAll(keepingCapacity:false)
        for j in field.indices { field[j]/=max(1,weights[j]) }
        var combined=[Float](repeating:0,count:field.count)
        for scale in 0..<8 {
            let old=field
            for y in 0..<ch { for x in 0..<cw {
                var sum:Float=0,total:Float=0
                for dy in -1...1 { for dx in -1...1 {
                    let j=max(0,min(ch-1,y+dy))*cw+(x+dx+cw)%cw
                    if weights[j]>0 { sum+=old[j];total+=1 }
                }}
                field[y*cw+x]=sum/max(1,total)
            }}
            if scale==1 || scale==3 || scale==7 { for j in field.indices { combined[j]+=field[j]/3 } }
        }
        for y in 0..<h { for x in 0..<w {
            let i=y*w+x
            guard valid[i] else { continue }
            let u=(Float(x)+0.5)/Float(block)-0.5,v=(Float(y)+0.5)/Float(block)-0.5
            let ix=Int(floor(u)),iy=Int(floor(v)),fx=u-Float(ix),fy=v-Float(iy)
            func at(_ x:Int,_ y:Int)->Float { combined[max(0,min(ch-1,y))*cw+(x+cw)%cw] }
            let a=at(ix,iy)*(1-fx)+at(ix+1,iy)*fx
            let b=at(ix,iy+1)*(1-fx)+at(ix+1,iy+1)*fx
            let p=peak(image[i])
            image[i] *= exp((a*(1-fy)+b*fy)/max(1,p*p*4))
        }}
    }
}
