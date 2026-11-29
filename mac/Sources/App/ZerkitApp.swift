import AppKit
import SwiftUI

@main
struct ZerkitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window("Zerkit", id: "main") {
            RootView()
                .environmentObject(delegate.looper)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1180, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Project") { delegate.looper.newProject() }.keyboardShortcut("n")
                Button("Open…") { delegate.looper.openProject() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { delegate.looper.save() }.keyboardShortcut("s")
                Button("Save As…") { delegate.looper.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    lazy var looper = Looper()
    private var keyboard: KeyboardInput?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("launched (\(Flavor.isDev ? "dev" : "release") \(Flavor.commit))")
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        keyboard = KeyboardInput(looper: looper)
        looper.loadUserSounds()
        if !LaunchOptions.flag("--demo") { looper.session.startup() }
        looper.applyLaunchOptions()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// The window: the panel, and under it the playing panel when it's open, on the page grey.
struct RootView: View {
    @EnvironmentObject var looper: Looper

    var body: some View {
        // Redraws with the display tick, so time-based things (playhead, lights) move.
        let _ = looper.frame
        GeometryReader { geo in
            let w = min(1180, max(980, geo.size.width - 32))
            ScrollView(.vertical) {
                PanelStack(width: w).frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
        }
        .frame(minWidth: 1012, minHeight: 700)
        .background(Theme.c(Theme.page))
        .overlay { if let d = looper.dialog { DialogView(dialog: d) } }
        .overlay(alignment: .bottom) { ToastView() }
        .background(WindowAccessor { window in
            window.backgroundColor = NSColor(Theme.c(Theme.page))
            window.titlebarAppearsTransparent = true
            window.title = ""
            if let path = LaunchOptions.value("--snapshot") {
                let looper = self.looper
                Snapshotter.run(render: {
                    let size = window.contentView?.bounds.size ?? CGSize(width: 1180, height: 860)
                    let w = min(1180, max(980, size.width - 32))
                    let view = PanelStack(width: w)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .overlay { if let d = looper.dialog { DialogView(dialog: d) } }
                        .environmentObject(looper)
                        .background(Theme.c(Theme.page))
                        .environment(\.colorScheme, .dark)
                        .environment(\.snapshot, true)
                    let r = ImageRenderer(content: view)
                    r.scale = 1
                    return r.cgImage
                }, to: path, quit: LaunchOptions.flag("--quit"))
            }
        })
        .preferredColorScheme(.dark)
    }
}

/// The panel and, when it's open, the playing panel under it.
struct PanelStack: View {
    @EnvironmentObject var looper: Looper
    let width: CGFloat
    var body: some View {
        VStack(spacing: 12) {
            PanelView().frame(width: width, height: PanelView.height(width: width))
            if looper.notePanel { KeysArea().frame(width: width) }
        }
        .padding(16)
    }
}

struct ToastView: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        if let t = looper.toast {
            Text(t.text).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.c(t.warn ? Theme.accent : Theme.text))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.c(t.warn ? "#332a14" : "#22262f")))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.c(t.warn ? "#6b5420" : Theme.line)))
                .shadow(color: .black.opacity(0.45), radius: 15, y: 10)
                .padding(.bottom, 16)
                .transition(.opacity)
        }
    }
}

/// Hands the hosting NSWindow to a closure once (for the snapshot and the window's look).
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
