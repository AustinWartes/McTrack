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
                else if let package { ShareLink(item:package) { Label("Share package",systemImage:"square.and.arrow.up") } }
                else if !include { ShareLink(item:folder) { Label("Export recording",systemImage:"square.and.arrow.up") } }
                else { Button("Prepare export") { prepare() }.disabled(selected == nil) }
                if let error { Text(error).foregroundStyle(.red) }
            }.disabled(busy).navigationTitle("Export recording").toolbar { ToolbarItem(placement:.topBarTrailing) { Button("Done") { dismiss() }.disabled(busy) } }
        }.tint(Color(red:1,green:0.32,blue:0.42))
    }
    private func prepare() {
        guard let selected else { return }; busy = true; error = nil
        let source = folder
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let fm = FileManager.default
                let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at:root,withIntermediateDirectories:true)
                let target = root.appendingPathComponent(source.lastPathComponent)
                try fm.copyItem(at:source,to:target)
                let env = target.appendingPathComponent("Environment"); try fm.createDirectory(at:env,withIntermediateDirectories:true); for name in ["Environment.hdr","hdri.json","display_name.txt"] { let file = selected.appendingPathComponent(name); if fm.fileExists(atPath:file.path) { try fm.copyItem(at:file,to:env.appendingPathComponent(name)) } }
                DispatchQueue.main.async { package = target; busy = false }
            } catch { let message = error.localizedDescription; DispatchQueue.main.async { self.error = message; busy = false } }
        }
    }
}
