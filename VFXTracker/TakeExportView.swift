import SwiftUI
import Foundation

// A staged folder preserves the existing native share workflow without mutating the take.
struct TakeExportView: View {
    let folder: URL
    @Environment(\.dismiss) private var dismiss
    @State private var include = false
    @State private var selected: URL?
    @State private var package: URL?
    @State private var busy = false
    @State private var error: String?
    private var environments: [URL] {
        let root = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("HDRI")
        return ((try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []).filter { FileManager.default.fileExists(atPath:$0.appendingPathComponent("Environment.hdr").path) }
    }
    var body: some View {
        NavigationStack {
            Form {
                Text(LibraryNames.read(folder,fallback:folder.lastPathComponent))
                Toggle("Include HDRI",isOn:$include).onChange(of:include) { _ in package = nil }
                if include { Picker("Environment",selection:$selected) { Text("Choose HDRI").tag(nil as URL?); ForEach(environments,id:\.self) { url in Text(LibraryNames.read(url,fallback:"Environment HDRI")).tag(Optional(url)) } }.onChange(of:selected) { _ in package = nil } }
                if busy { ProgressView("Preparing export…") }
                else { Button("Export recording") { prepare() }.disabled(include && selected == nil) }
                if let error { Text(error).foregroundStyle(.red) }
            }.disabled(busy).navigationTitle("Export recording").toolbar { ToolbarItem(placement:.topBarTrailing) { Button("Done") { dismiss() }.disabled(busy) } }
        }.tint(Color(red:1,green:0.32,blue:0.42))
        .sheet(isPresented:Binding(get:{package != nil},set:{if !$0 {package = nil}})) { if let package { NativeFileShare(url:package) } }
    }
    private func prepare() {
        busy = true; error = nil
        let source = folder, environment = include ? selected : nil
        let name = ExportArchive.safeName(LibraryNames.read(source,fallback:source.lastPathComponent))
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let fm = FileManager.default
                let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at:root,withIntermediateDirectories:true)
                let target = root.appendingPathComponent(name).appendingPathExtension("zip")
                var files: [(URL,String)] = []
                if let enumerator = fm.enumerator(at:source,includingPropertiesForKeys:[.isRegularFileKey]) {
                    for case let file as URL in enumerator {
                        if try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true {
                            let relative = String(file.path.dropFirst(source.path.count+1))
                            if !relative.hasPrefix("Environment/") { files.append((file,relative)) }
                        }
                    }
                }
                if let environment {
                    for name in ["Environment.hdr","hdri.json","display_name.txt"] {
                        let file = environment.appendingPathComponent(name)
                        if fm.fileExists(atPath:file.path) { files.append((file,"Environment/"+name)) }
                    }
                }
                try ExportArchive.zip(files,to:target)
                DispatchQueue.main.async { package = target; busy = false }
            } catch { let message = error.localizedDescription; DispatchQueue.main.async { self.error = message; busy = false } }
        }
    }
}
