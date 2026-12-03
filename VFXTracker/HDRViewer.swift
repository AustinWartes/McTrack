import SwiftUI
import UIKit
import SceneKit
import CoreMotion
import simd
import CryptoKit

// Decode the RGBE scanline format written by HDRBake. Preview only; never modifies radiance.
enum HDRPreviewImage {
    static func load(_ url: URL, ev: Float) throws -> UIImage {
        let bytes = [UInt8](try Data(contentsOf:url))
        var pos = 0
        func line() throws -> String {
            let start = pos
            while pos < bytes.count && bytes[pos] != 10 { pos += 1 }
            guard pos < bytes.count else { throw CocoaError(.fileReadCorruptFile) }
            let s = String(decoding:bytes[start..<pos],as:UTF8.self); pos += 1; return s
        }
        guard try line().hasPrefix("#?") else { throw CocoaError(.fileReadCorruptFile) }
        while try !line().isEmpty {}
        let dims = try line().split(separator:" ")
        guard dims.count == 4, dims[0] == "-Y", dims[2] == "+X", let h = Int(dims[1]), let w = Int(dims[3]), w >= 8, w <= 8192, h > 0, h <= 4096 else { throw CocoaError(.fileReadCorruptFile) }
        var rgba = [UInt8](repeating:255,count:w*h*4)
        var scan = [UInt8](repeating:0,count:w*4)
        let exposure = powf(2,ev)
        let lut = (0..<256).map { e in e == 0 ? Float(0) : powf(2,Float(e-136))*exposure }
        for y in 0..<h {
            guard pos+4 <= bytes.count, bytes[pos] == 2, bytes[pos+1] == 2, Int(bytes[pos+2])*256+Int(bytes[pos+3]) == w else { throw CocoaError(.fileReadCorruptFile) }
            pos += 4
            for c in 0..<4 {
                var x = 0
                while x < w {
                    guard pos < bytes.count else { throw CocoaError(.fileReadCorruptFile) }
                    let code = Int(bytes[pos]); pos += 1
                    let n = code > 128 ? code-128 : code
                    guard n > 0, x+n <= w else { throw CocoaError(.fileReadCorruptFile) }
                    if code > 128 {
                        guard pos < bytes.count else { throw CocoaError(.fileReadCorruptFile) }
                        let value = bytes[pos]; pos += 1
                        for i in 0..<n { scan[c*w+x+i] = value }
                    } else {
                        guard pos+n <= bytes.count else { throw CocoaError(.fileReadCorruptFile) }
                        for i in 0..<n { scan[c*w+x+i] = bytes[pos+i] }; pos += n
                    }
                    x += n
                }
            }
            for x in 0..<w {
                let scale = lut[Int(scan[3*w+x])]
                let r = Float(scan[x])*scale, g = Float(scan[w+x])*scale, b = Float(scan[2*w+x])*scale
                let peak = max(r,max(g,b)); let divisor = 1+peak
                for (c,v) in [r,g,b].enumerated() {
                    let t = max(0,min(1,v/divisor)); let srgb = t <= 0.0031308 ? 12.92*t : 1.055*powf(t,1/2.4)-0.055
                    rgba[(y*w+x)*4+c] = UInt8(clamping:Int(srgb*255))
                }
            }
        }
        guard let provider = CGDataProvider(data:Data(rgba) as CFData), let cg = CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { throw CocoaError(.fileReadCorruptFile) }
        return UIImage(cgImage:cg)
    }
}
struct HDRViewer: View {
    let folder: URL
    let close: () -> Void
    @State private var image: UIImage?
    @State private var error: String?
    @State private var ev: Float = 0
    @State private var motion = true
    @State private var reset = 0
    @State private var loading = false
    @State private var token = UUID()
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                if let image { HDRSphereView(image:image,motion:motion,reset:reset).ignoresSafeArea() }
                if loading { ProgressView("Loading panorama…").padding().background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:12)) }
                if let error { Text(error).padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)) }
                VStack {
                    ZStack {
                        Text(LibraryNames.read(folder,fallback:"Environment HDRI")).font(.headline).lineLimit(1)
                            .padding(.horizontal,18).padding(.vertical,10).background { Capsule().fill(.ultraThinMaterial).opacity(0.35) }.background(.black.opacity(0.10),in:Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.35),lineWidth:0.7))
                            .padding(.horizontal,54)
                        HStack {
                            Button(action:close) { Image(systemName:"chevron.left").frame(width:44,height:44) }
                                .background { Circle().fill(.ultraThinMaterial).opacity(0.35) }.background(.black.opacity(0.10),in:Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.35),lineWidth:0.7))
                            Spacer()
                        }
                    }
                    Spacer(minLength:0)
                    ViewThatFits(in:.horizontal) {
                        HStack(spacing:18) { motionControls; exposureControls }
                        VStack(spacing:8) { motionControls; exposureControls }
                    }.frame(maxWidth: geo.size.width > geo.size.height ? 520 : .infinity)
                        .padding(12).background { RoundedRectangle(cornerRadius:20).fill(.ultraThinMaterial).opacity(0.35) }.background(.black.opacity(0.10),in:RoundedRectangle(cornerRadius:20))
                        .overlay(RoundedRectangle(cornerRadius:20).strokeBorder(.white.opacity(0.35),lineWidth:0.7))
                }.foregroundStyle(.white).padding(.horizontal,12).padding(.vertical,4)
            }.onChange(of:geo.size) { _ in reset += 1 }
        }.environment(\.colorScheme,.dark).onAppear { load() }.onDisappear { token = UUID() }
    }
    private var motionControls: some View {
        HStack(spacing:16) {
            Button { motion.toggle() } label: { Label(motion ? "Motion on" : "Motion off",systemImage:"gyroscope") }.fixedSize()
            Button { reset += 1 } label: { Label("Recenter",systemImage:"scope") }.fixedSize()
        }.font(.subheadline)
    }
    private var exposureControls: some View {
        HStack { Text("EV"); Slider(value:$ev,in:-4...4,step:0.5,onEditingChanged:{ editing in if !editing { load() } }).frame(minWidth:100); Text(String(format:"%+.1f",ev)).monospacedDigit() }.font(.subheadline)
    }
    private func load() {
        let id = UUID(); token = id; loading = true; error = nil
        let url = folder.appendingPathComponent("Environment.hdr"), exposure = ev
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result { try HDRPreviewImage.load(url,ev:exposure) }
            DispatchQueue.main.async { guard token == id else { return }; loading = false; switch result { case .success(let img): image = img; case .failure(let e): error = e.localizedDescription } }
        }
    }
}
private struct HDRSphereView: UIViewRepresentable {
    let image: UIImage
    let motion: Bool
    let reset: Int
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(); let scene = SCNScene(); view.scene = scene; view.backgroundColor = .black
        let c = context.coordinator
        let sphere = SCNSphere(radius:10); sphere.segmentCount = 128
        let material = SCNMaterial(); material.lightingModel = .constant; material.isDoubleSided = true; material.diffuse.contents = image; material.diffuse.wrapS = .repeat; sphere.materials = [material]
        c.material = material; c.lastImage = image
        let node = SCNNode(geometry:sphere); node.scale = SCNVector3(-1,1,1); scene.rootNode.addChildNode(node)
        c.camera.camera = SCNCamera(); c.camera.camera?.fieldOfView = 75; c.camera.camera?.projectionDirection = .vertical; c.camera.camera?.zNear = 0.01; c.camera.camera?.zFar = 30; scene.rootNode.addChildNode(c.camera); view.pointOfView = c.camera
        view.addGestureRecognizer(UIPanGestureRecognizer(target:c,action:#selector(Coordinator.pan(_:))))
        c.view = view; c.setMotion(motion); return view
    }
    func updateUIView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        if c.lastImage !== image { c.material?.diffuse.contents = image; c.lastImage = image }
        if c.reset != reset { c.reset = reset; c.yaw = 0; c.pitch = 0; c.reference = nil; c.device = simd_quatf(angle:0,axis:SIMD3<Float>(0,1,0)); c.apply() }
        c.setMotion(motion)
    }
    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) { coordinator.manager.stopDeviceMotionUpdates() }
    final class Coordinator: NSObject {
        let camera = SCNNode(); let manager = CMMotionManager()
        weak var view: SCNView?
        var orientation: UIInterfaceOrientation = .unknown
        var material: SCNMaterial?; var lastImage: UIImage?; var reset = 0
        var yaw: Float = 0, pitch: Float = 0
        var reference: simd_quatf?; var device = simd_quatf(angle:0,axis:SIMD3<Float>(0,1,0))
        func setMotion(_ enabled: Bool) {
            if !enabled { manager.stopDeviceMotionUpdates(); reference = nil; return }
            guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
            manager.deviceMotionUpdateInterval = 1/60
            manager.startDeviceMotionUpdates(using:.xArbitraryZVertical,to:.main) { [weak self] motion,_ in
                guard let self, let q = motion?.attitude.quaternion else { return }
                let current = simd_quatf(ix:Float(q.x),iy:Float(q.y),iz:Float(q.z),r:Float(q.w))
                let orientation = self.view?.window?.windowScene?.interfaceOrientation ?? .portrait
                let angle: Float
                switch orientation {
                case .landscapeLeft: angle = .pi/2
                case .landscapeRight: angle = -.pi/2
                case .portraitUpsideDown: angle = .pi
                default: angle = 0
                }
                let basis = simd_quatf(angle:angle,axis:SIMD3<Float>(0,0,1))
                let screen = current * basis
                if self.reference == nil || self.orientation != orientation {
                    self.yaw = 0; self.pitch = 0
                    self.device = simd_quatf(angle:0,axis:SIMD3<Float>(0,1,0))
                    self.reference = screen
                    self.orientation = orientation
                }
                if let reference = self.reference { self.device = reference.inverse * screen; self.apply() }
            }
        }
        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            let delta = gesture.translation(in:gesture.view); gesture.setTranslation(.zero,in:gesture.view)
            yaw += Float(delta.x)*0.005; pitch = max(-1.55,min(1.55,pitch+Float(delta.y)*0.005)); apply()
        }
        func apply() {
            let a = simd_quatf(angle:yaw,axis:SIMD3<Float>(0,1,0)); let b = simd_quatf(angle:pitch,axis:SIMD3<Float>(1,0,0)); camera.simdOrientation = a*b*device
        }
    }
}
