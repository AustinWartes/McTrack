import SwiftUI
import UIKit
import Foundation
import ARKit
import SceneKit
import AVFoundation
import CoreImage
import simd

private struct HDRShot {
    let pose: simd_float4x4
    let k: simd_float3x3
    let w: Int
    let h: Int
    let rgb: [Float]
}

// First-pass radiance estimate from ARKit's processed camera stream, not RAW.
private enum HDRBake {
    static func write(_ shots: [HDRShot], to url: URL) throws -> Double {
        let w = 4096, h = 2048
        var data = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(h) +X \(w)\n".utf8)
        let views = shots.map { simd_inverse($0.pose) }
        let fullTurn: Double = 2.0 * Double.pi
        let longitude: [Double] = (0..<w).map { x -> Double in
            let fraction: Double = (Double(x) + 0.5) / Double(w)
            return fraction * fullTurn - Double.pi
        }
        var missing = 0
        for y in 0..<h {
            let lat = Double.pi/2-(Double(y)+0.5)/Double(h)*Double.pi
            var channels = Array(repeating: [UInt8](repeating: 0, count: w), count: 4)
            for x in 0..<w {
                let a = longitude[x]
                let d = SIMD4<Float>(Float(cos(lat)*sin(a)), Float(sin(lat)), Float(-cos(lat)*cos(a)), 0)
                var sum = SIMD3<Float>.zero, total: Float = 0
                for i in shots.indices {
                    let s = shots[i], q = simd_mul(views[i], d)
                    let z = -q.z
                    if z <= 0.01 { continue }
                    let u = s.k.columns.0.x*q.x/z+s.k.columns.2.x
                    let v = s.k.columns.2.y-s.k.columns.1.y*q.y/z
                    if u < 1 || v < 1 || u >= Float(s.w-2) || v >= Float(s.h-2) { continue }
                    let edge = min(min(u,Float(s.w-1)-u),min(v,Float(s.h-1)-v))
                    let shortSide: Float = Float(min(s.w, s.h))
                    let feather: Float = min(Float(1), (edge / shortSide) * Float(8))
                    let z2: Float = z * z
                    let weight: Float = feather * (z2 * z2)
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
                    let p: SIMD3<Float> = topWeighted + bottomWeighted
                    let contribution: SIMD3<Float> = p * weight
                    sum += contribution
                    total += weight
                }
                if total <= 0 { missing += 1; continue }
                let p = sum/total, peak = max(p.x,max(p.y,p.z))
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

private final class HDRController: NSObject, ObservableObject, ARSessionDelegate {
    @Published var message = "Allow exposure to settle, then begin."
    @Published var count = 0
    @Published var aligned = false
    @Published var direction = ""
    @Published var sun: SIMD3<Float>?
    @Published var direct = false
    @Published var started = false
    @Published var busy = false
    @Published var output: URL?
    let session = ARSession()
    private let ci = CIContext()
    private var targets: [SIMD3<Float>] = []
    private var shots: [HDRShot] = []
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
    private let evs: [Double] = [-4,-2,0,2,4]
    override init() { super.init(); session.delegate = self; session.delegateQueue = .main }
    func run() { session.delegate = self; session.delegateQueue = .main; let config = ARWorldTrackingConfiguration(); config.worldAlignment = .gravity; session.run(config, options: [.resetTracking,.removeExistingAnchors]) }
    func stop() { session.pause(); restore() }
    private func restore() { if let d = device { if (try? d.lockForConfiguration()) != nil { if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }; if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }; if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }; d.unlockForConfiguration() } }; device = nil }
    func logSun() { if let f = session.currentFrame { let z = f.camera.transform.columns.2; sun = -SIMD3(z.x,z.y,z.z); message = "Sun direction saved (intensity not measured)." } }
    func begin() {
        guard let f = session.currentFrame, let d = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera, d.isExposureModeSupported(.custom) else { message = "Manual exposure unavailable on this ARKit camera."; return }
        guard !direct || sun != nil else { message = "Log the sun direction first."; return }
        do { try d.lockForConfiguration(); if d.isWhiteBalanceModeSupported(.locked) { d.whiteBalanceMode = .locked }; if d.isFocusModeSupported(.locked) { d.focusMode = .locked }; d.unlockForConfiguration() } catch { message = error.localizedDescription; return }
        device = d; baseDuration = max(0.00001,CMTimeGetSeconds(d.exposureDuration)); baseISO = d.iso; baseline = baseDuration*Double(baseISO)
        let p = f.camera.transform.columns.3; center = SIMD3(p.x,p.y,p.z)
        let z = f.camera.transform.columns.2; let heading = atan2(Double(-z.x),Double(z.z))
        targets = []
        for (lat,n) in [(0.0,8),(45.0,4),(-45.0,4),(90.0,1),(-90.0,1)] {
            let b = lat*Double.pi/180
            for i in 0..<n { let a = heading+Double(i)*2*Double.pi/Double(n); targets.append(SIMD3(Float(cos(b)*sin(a)),Float(sin(b)),Float(-cos(b)*cos(a)))) }
        }
        started = true; message = "Aim toward the target and hold still."
    }
    private func setExposure(_ timestamp: Double) {
        guard let d = device else { return }
        let requested = baseline*pow(2,evs[evIndex]); let format = d.activeFormat
        let duration = min(CMTimeGetSeconds(format.maxExposureDuration),max(CMTimeGetSeconds(format.minExposureDuration),requested/Double(baseISO)))
        let iso = min(format.maxISO,max(format.minISO,Float(requested/duration)))
        do { try d.lockForConfiguration(); readyAt = .infinity; d.setExposureModeCustom(duration: CMTime(seconds: duration,preferredTimescale: 1000000000),iso: iso) { [weak self] _ in DispatchQueue.main.async { self?.readyAt = (self?.session.currentFrame?.timestamp ?? timestamp)+max(0.20,duration*2) } }; d.unlockForConfiguration() } catch { busy = false; message = error.localizedDescription }
    }
    func session(_ session: ARSession, didUpdate f: ARFrame) {
        guard started, count < targets.count, output == nil else { return }
        let pose = f.camera.transform, z = pose.columns.2, p = pose.columns.3
        let forward = -SIMD3(z.x,z.y,z.z), target = targets[count]
        let local = simd_mul(simd_inverse(pose),SIMD4(target,0))
        let drift = simd_length(SIMD3(p.x,p.y,p.z)-(center ?? .zero))
        aligned = simd_dot(forward,target) > 0.995 && drift < 0.12
        direction = drift >= 0.12 ? "Return to capture position" : String(format: "Aim: %+.0f° horizontal, %+.0f° vertical",atan2(Double(local.x),Double(-local.z))*180/Double.pi,atan2(Double(local.y),Double(-local.z))*180/Double.pi)
        if !busy {
            guard aligned, case .normal = f.camera.trackingState else { stableSince = nil; return }
            if stableSince == nil { stableSince = f.timestamp }
            guard f.timestamp-(stableSince ?? f.timestamp)>0.45 else { return }
            busy = true; evIndex = 0; reference = nil; accum = []; weights = []; lastPose = pose; setExposure(f.timestamp); return
        }
        guard f.timestamp >= readyAt else { return }
        if !aligned || simd_dot(forward,-SIMD3(lastPose!.columns.2.x,lastPose!.columns.2.y,lastPose!.columns.2.z)) < 0.999 { busy = false; stableSince = nil; message = "Movement detected; retrying point."; return }
        guard let d = device else { return }
        let image = CIImage(cvPixelBuffer: f.capturedImage)
        let scale = min(1,960/image.extent.width)
        let resized = image.transformed(by: CGAffineTransform(scaleX: scale,y: scale))
        let w = Int(resized.extent.width), h = Int(resized.extent.height)
        var bytes = [UInt8](repeating: 0,count: w*h*4)
        bytes.withUnsafeMutableBytes { ptr in if let address = ptr.baseAddress { ci.render(resized,toBitmap: address,rowBytes: w*4,bounds: CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h)),format: .RGBA8,colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) } }
        if reference == nil { var k = f.camera.intrinsics; k.columns.0.x *= Float(scale); k.columns.1.y *= Float(scale); k.columns.2.x *= Float(scale); k.columns.2.y *= Float(scale); reference = HDRShot(pose:pose,k:k,w:w,h:h,rgb:[]); accum = [Float](repeating:0,count:w*h*3); weights = accum }
        guard let ref = reference, ref.w == w, ref.h == h else { busy = false; stableSince = nil; return }
        let ratio = Float(max(1e-9,CMTimeGetSeconds(d.exposureDuration)*Double(d.iso)/baseline))
        for i in 0..<w*h { for c in 0..<3 { let v = Float(bytes[i*4+c])/255; let linear = v <= 0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4); let weight = max(0.00001,1-abs(2*v-1)); accum[i*3+c] += linear/ratio*weight; weights[i*3+c] += weight } }
        evIndex += 1; message = "Point \(count+1): exposure \(evIndex)/5"
        if evIndex < evs.count { setExposure(f.timestamp); return }
        for i in accum.indices { accum[i] /= max(weights[i],0.00001) }
        shots.append(HDRShot(pose:ref.pose,k:ref.k,w:w,h:h,rgb:accum)); count += 1; busy = false; stableSince = nil; message = "Point captured. Move to next target."
        UIImpactFeedbackGenerator(style:.light).impactOccurred()
        if count == targets.count { bake() }
    }
    private func bake() {
        stop(); busy = true; message = "Building 4K HDR panorama…"; let captured = shots; let sunDirection = sun
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            do { let root = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("HDRI",isDirectory:true); let folder = root.appendingPathComponent(UUID().uuidString,isDirectory:true); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true); let url = folder.appendingPathComponent("Environment.hdr"); let missing = try HDRBake.write(captured,to:url); var meta: [String:Any] = ["uncoveredFraction":missing,"radiance":"approximate processed ARKit exposure brackets","width":4096,"height":2048]; if let s = sunDirection { meta["sunDirectionARKit"] = [s.x,s.y,s.z] }; try JSONSerialization.data(withJSONObject:meta,options:.prettyPrinted).write(to:folder.appendingPathComponent("hdri.json")); DispatchQueue.main.async { self?.output = url; self?.busy = false; self?.message = String(format:"Finished • %.1f%% uncovered",missing*100) } } catch { DispatchQueue.main.async { self?.busy = false; self?.message = error.localizedDescription } }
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
    let close: () -> Void
    var body: some View {
        ZStack { HDRPreview(session:model.session).ignoresSafeArea(); VStack(spacing:12) {
            HStack { Button(action:close) { Image(systemName:"chevron.left") }.disabled(model.count == 18 && model.busy); Spacer(); Text("Capture HDRI").font(.headline); Spacer() }.padding()
            Spacer(); if model.started && model.output == nil { Image(systemName:"scope").font(.system(size:48)).foregroundStyle(model.aligned ? Color.green : Color.pink); Text(model.direction).font(.caption.monospaced()).padding(8).background(.black.opacity(0.65),in:Capsule()) }; Spacer()
            VStack(spacing:10) { Text(model.message).font(.subheadline); if !model.started { Toggle("Direct sunlight",isOn:$model.direct); if model.direct { Button("Log sun direction (screen only)") { model.logSun() } }; Button("Begin 18-point capture") { model.begin() }.buttonStyle(.borderedProminent) } else { ProgressView(value:Double(model.count),total:18); Text("\(model.count) / 18 points"); if let url = model.output { ShareLink(item:url) { Label("Export HDRI",systemImage:"square.and.arrow.up") }.buttonStyle(.borderedProminent); ShareLink(item:url.deletingLastPathComponent().appendingPathComponent("hdri.json")) { Text("Export capture metadata") } } else if model.count == 18 { ProgressView(); Text("Keep McTrack open until finished.").font(.caption) } } }.padding().background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:18)).padding()
        } }.onAppear { model.run(); UIApplication.shared.isIdleTimerDisabled = true }.onDisappear { model.stop(); UIApplication.shared.isIdleTimerDisabled = false }
    }
}

struct HDRLibraryView: View {
    let close: () -> Void
    private var files: [URL] {
        let root = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("HDRI")
        return ((try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []).map { $0.appendingPathComponent("Environment.hdr") }.filter { FileManager.default.fileExists(atPath:$0.path) }
    }
    var body: some View {
        NavigationStack { List { if files.isEmpty { Text("No completed HDRIs yet.").foregroundStyle(.secondary) }; ForEach(files,id:\.self) { url in VStack(alignment:.leading) { Text("Environment HDRI"); if let date = (try? url.resourceValues(forKeys:[.creationDateKey]))?.creationDate { Text(date.formatted()).font(.caption).foregroundStyle(.secondary) }; ShareLink(item:url) { Label("Export HDRI",systemImage:"square.and.arrow.up") }; ShareLink(item:url.deletingLastPathComponent().appendingPathComponent("hdri.json")) { Text("Export metadata") } } } }.navigationTitle("HDRI Library").toolbar { ToolbarItem(placement:.cancellationAction) { Button("Done",action:close) } } }
    }
}
