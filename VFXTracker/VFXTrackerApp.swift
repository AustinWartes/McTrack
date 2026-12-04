import SwiftUI
import UIKit

final class CaptureOrientation: NSObject, UIApplicationDelegate {
    static var mask: UIInterfaceOrientationMask = .allButUpsideDown
    static var scene: UIWindowScene? { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive } }
    static func lock() -> Int {
        let orientation = scene?.interfaceOrientation ?? .portrait
        let angle: Int
        switch orientation {
        case .landscapeLeft: mask = .landscapeLeft; angle = 180
        case .landscapeRight: mask = .landscapeRight; angle = 0
        default: mask = .portrait; angle = 90
        }
        scene?.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        return angle
    }
    static func unlock() {
        mask = .allButUpsideDown
        scene?.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Self.mask }
}

@main
struct VFXTrackerApp: App {
    @UIApplicationDelegateAdaptor(CaptureOrientation.self) var delegate
    var body: some Scene { WindowGroup { HomeView().preferredColorScheme(.dark) } }
}

private struct LibraryPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(McTrackStyle.accent.opacity(configuration.isPressed ? 0.85 : 0), lineWidth: 1)
                .shadow(color: McTrackStyle.accent.opacity(configuration.isPressed ? 0.40 : 0), radius: 5)
                .allowsHitTesting(false))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct HomeView: View {
    @StateObject private var store = TrackingStore()
    @State private var shooting = false
    @State private var library = false
    @State private var hdr = false
    @State private var hdrLibrary = false
    private let coral = McTrackStyle.accent
    private func libraryTile(_ title: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 21, weight: .medium))
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity).padding(.vertical, 16)
            .background(McTrackStyle.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.18)))
            .foregroundStyle(McTrackStyle.text)
    }
    var body: some View {
        if shooting {
            ContentView(store: store, onHome: { shooting = false })
        } else if hdr {
            HDRCaptureView(close: { hdr = false })
        } else if library {
            CaptureLibrary(store:store,close:{ library = false }, showTabs:false)
        } else if hdrLibrary {
            CaptureLibrary(store:store,close:{ hdrLibrary = false }, showTabs:false, hdr:true)
        } else {
            ZStack {
                McTrackStyle.background.ignoresSafeArea()
                VStack(spacing: 24) {
                    McTrackWordmark(size: 76, accentGlow: true)
                    Text("CAMERA  /  OBJECT TRACKING").font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(3).foregroundStyle(.secondary)
                    VStack(spacing: 12) {
                        Button { shooting = true } label: { Label("Start Shooting", systemImage: "viewfinder").frame(maxWidth: .infinity).padding(16).background(coral, in: RoundedRectangle(cornerRadius: 16)).foregroundStyle(.white).shadow(color: coral.opacity(0.35), radius: 4) }
                        Button { hdr = true } label: { Label("Capture HDRI", systemImage: "globe").frame(maxWidth: .infinity).padding(16).background(McTrackStyle.glass(RoundedRectangle(cornerRadius: 16), active: true)).foregroundStyle(.white) }
                        HStack(spacing: 12) {
                            Button { store.refreshTakes(); library = true } label: { libraryTile("Recordings", icon: "film") }
                            Button { hdrLibrary = true } label: { libraryTile("HDRI Library", icon: "globe") }
                        }.buttonStyle(LibraryPressStyle())
                    }.font(.system(size: 17, weight: .semibold)).frame(maxWidth: 340)
                }.padding(24)
            }
        }
    }
}
