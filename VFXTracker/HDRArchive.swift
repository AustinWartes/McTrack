import Foundation
import simd
import SwiftUI
import UIKit

// Merged linear radiance plus original processed exposure samples are retained.
enum HDRArchive {
    static func captureDate(_ folder:URL) -> Date {
        if let data=try? Data(contentsOf:folder.appendingPathComponent("hdri.json")), let obj=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any], let value=obj["captureDate"] as? String, let date=ISO8601DateFormatter().date(from:value) { return date }
        return (try? folder.resourceValues(forKeys:[.creationDateKey]).creationDate) ?? .distantPast
    }
    static func newer(_ a:URL,_ b:URL) -> Bool {
        let x=captureDate(a), y=captureDate(b)
        return x == y ? a.path > b.path : x > y
    }

    static func matrix(_ m: simd_float4x4) -> [Float] { (0..<4).flatMap { c in (0..<4).map { r in m[c][r] } } }
    static func matrix(_ m: simd_float3x3) -> [Float] { (0..<3).flatMap { c in (0..<3).map { r in m[c][r] } } }
    static func save(_ s: HDRShot, folder: URL, id: Int) throws {
        let base = folder.appendingPathComponent("Sources/merged-\(id)")
        try s.rgb.withUnsafeBufferPointer { ptr in try Data(buffer:ptr).write(to:base.appendingPathExtension("f32"),options:.atomic) }
        let info: [String:Any] = ["width":s.w,"height":s.h,"pose":matrix(s.pose),"intrinsics":matrix(s.k)]
        try JSONSerialization.data(withJSONObject:info).write(to:base.appendingPathExtension("json"),options:.atomic)
    }
    static func available(_ folder: URL) -> Bool {
        let root = folder.appendingPathComponent("Sources")
        return (0..<22).allSatisfy { id in
            let base = root.appendingPathComponent("merged-\(id)")
            return FileManager.default.fileExists(atPath:base.appendingPathExtension("json").path) && FileManager.default.fileExists(atPath:base.appendingPathExtension("f32").path)
        }
    }
    static func load(_ folder: URL) throws -> [HDRShot] {
        let files = try FileManager.default.contentsOfDirectory(at:folder.appendingPathComponent("Sources"),includingPropertiesForKeys:nil).filter { $0.lastPathComponent.hasPrefix("merged-") && $0.pathExtension == "json" }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return try files.map { url in
            guard let d = try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [String:Any], let w = d["width"] as? Int, let h = d["height"] as? Int, let pn = d["pose"] as? [NSNumber], let kn = d["intrinsics"] as? [NSNumber], pn.count == 16, kn.count == 9, w > 0, h > 0, w <= 4096, h <= 4096 else { throw NSError(domain:"McTrack Sources",code:1,userInfo:[NSLocalizedDescriptionKey:"Invalid source metadata: \(url.lastPathComponent)"]) }
            let p = pn.map { $0.floatValue }; let k = kn.map { $0.floatValue }
            guard p.allSatisfy({ $0.isFinite }), k.allSatisfy({ $0.isFinite }), k[0] > 0, k[4] > 0 else { throw NSError(domain:"McTrack Sources",code:2,userInfo:[NSLocalizedDescriptionKey:"Invalid camera calibration: \(url.lastPathComponent)"]) }
            let raw = try Data(contentsOf:url.deletingPathExtension().appendingPathExtension("f32"))
            guard raw.count == w*h*12 else { throw NSError(domain:"McTrack Sources",code:3,userInfo:[NSLocalizedDescriptionKey:"Wrong radiance byte count: \(url.lastPathComponent) (\(raw.count), expected \(w*h*12))"]) }
            var rgb = [Float](repeating:0,count:w*h*3)
            _ = rgb.withUnsafeMutableBytes { raw.copyBytes(to:$0) }
            let pose = simd_float4x4(columns:(SIMD4(p[0],p[1],p[2],p[3]),SIMD4(p[4],p[5],p[6],p[7]),SIMD4(p[8],p[9],p[10],p[11]),SIMD4(p[12],p[13],p[14],p[15])))
            let intr = simd_float3x3(columns:(SIMD3(k[0],k[1],k[2]),SIMD3(k[3],k[4],k[5]),SIMD3(k[6],k[7],k[8])))
            return HDRShot(pose:pose,k:intr,w:w,h:h,rgb:rgb)
        }
    }
}
struct RenamePanel: View {
    let title: String
    @Binding var name: String
    let save: () -> Void
    let cancel: (() -> Void)?
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            Text(title).font(.title2.weight(.semibold))
            TextField("Capture name",text:$name).font(.body).padding(14).frame(minHeight:54).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
            HStack { if let cancel { Button("Cancel",action:cancel) }; Spacer(); Button("Save name",action:save).buttonStyle(.borderedProminent).disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) }
        }.padding(24).presentationDetents([.height(250)]).presentationBackground(Color(red:0.075,green:0.08,blue:0.095)).tint(Color(red:1,green:0.32,blue:0.42)).preferredColorScheme(.dark)
    }
}
