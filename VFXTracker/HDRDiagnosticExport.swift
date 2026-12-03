import Foundation

// Diagnostic packages contain processed camera samples, not sensor RAW files.
enum HDRDiagnosticExport {
    static func make(folder: URL, name: String, progress: (String) -> Void) throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("McTrackDiagnostics-" + UUID().uuidString, isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        do {
            let source = folder.appendingPathComponent("Sources",isDirectory:true)
            let entries = try fm.contentsOfDirectory(at:source,includingPropertiesForKeys:[.isRegularFileKey,.fileSizeKey])
            var files: [(URL,String)] = []
            var sizes: [String:Int] = [:]
            func add(_ url: URL, _ path: String) throws {
                let values = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
                guard values.isRegularFile == true else { return }
                files.append((url,path)); sizes[path] = values.fileSize ?? 0
            }
            for url in entries.sorted(by:{$0.lastPathComponent < $1.lastPathComponent}) {
                if ["json","rgba","f32"].contains(url.pathExtension) { try add(url,"Sources/" + url.lastPathComponent) }
            }
            for filename in ["Environment.hdr","hdri.json","reprocess.json","display_name.txt"] {
                let url = folder.appendingPathComponent(filename)
                if fm.fileExists(atPath:url.path) { try add(url,filename) }
            }
            guard sizes["Environment.hdr"] != nil else { throw CocoaError(.fileNoSuchFile) }
            var missing: [String] = []
            for point in 0..<22 {
                for ext in ["json","f32"] {
                    let path = "Sources/merged-\(point).\(ext)"
                    if sizes[path] == nil { missing.append(path) }
                }
                for ev in 0..<5 {
                    for ext in ["json","rgba"] {
                        let path = "Sources/point-\(point)-ev-\(ev).\(ext)"
                        if sizes[path] == nil { missing.append(path) }
                    }
                }
            }
            let manifest: [String:Any] = ["schema":1,"exportAppVersion":"1.4.2","displayName":name,"exportDate":ISO8601DateFormatter().string(from:Date()),"expectedPoints":22,"expectedBracketsPerPoint":5,"bracketEVOrder":[0,-2,-4,2,4],"matrixLayout":"column-major","poseConvention":"ARKit camera-to-world, Y up, camera forward -Z","rgbaLayout":"packed RGBA8 sRGB, no header, dimensions in matching JSON","mergedLayout":"packed interleaved RGB float32 little-endian linear approximate radiance, no header","exposureRatio":"duration times ISO divided by first capture baseline","fileSizes":sizes,"missingExpectedFiles":missing]
            let manifestURL = root.appendingPathComponent("diagnostic_manifest.json")
            try JSONSerialization.data(withJSONObject:manifest,options:[.prettyPrinted,.sortedKeys]).write(to:manifestURL)
            files.append((manifestURL,"diagnostic_manifest.json"))
            progress("Packaging \(files.count) files…")
            let output = root.appendingPathComponent(ExportArchive.safeName(name) + " - Reconstruction.zip")
            try ExportArchive.zip(files,to:output)
            try fm.removeItem(at:manifestURL)
            return output
        } catch { try? fm.removeItem(at:root); throw error }
    }
}
