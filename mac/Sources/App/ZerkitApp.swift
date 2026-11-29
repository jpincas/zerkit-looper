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
        .defaultSize(width: 1180, height: 830)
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

/// The window: the panel, filling it, and under it the playing panel when it's open.
struct RootView: View {
    @EnvironmentObject var looper: Looper

    var body: some View {
        GeometryReader { geo in PanelStack(size: geo.size) }
        .frame(minWidth: 900, minHeight: 560)
        .background(Theme.c(Theme.body))
        .ignoresSafeArea()
        .overlay { if let d = looper.dialog { DialogView(dialog: d) } }
        .overlay(alignment: .bottom) { ToastView() }
        .background(WindowAccessor { window in
            window.backgroundColor = NSColor(Theme.c(Theme.body))
            window.styleMask.insert(.fullSizeContentView)      // the panel runs under the title bar
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.title = ""
            // The playing panel opens below the looper: the window grows down to make room (as far as
            // the screen allows) and shrinks back when it closes, so the looper keeps its size.
            // The window keeps the looper's proportions (its pads are square), so there's no blank
            // space round it: held while a corner is dragged, fitted exactly when it's let go, and
            // again when the playing panel opens or closes (the window grows; the looper keeps its size).
            let fit = { [weak window, weak looper] in
                guard let window, let looper else { return }
                WindowFit.fit(window, keys: looper.notePanel)
            }
            looper.onNotePanel = { _ in fit() }
            DisplayLink.shared.start(on: window.contentView, looper: looper)
            NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { _ in fit() }
            fit()
            if LaunchOptions.flag("--open-keys") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { looper.notePanel = true } }
            if let path = LaunchOptions.value("--snapshot") {
                let looper = self.looper
                Snapshotter.run(render: {
                    let size = window.contentView?.bounds.size ?? CGSize(width: 1180, height: 860)
                    let view = PanelStack(size: size)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .overlay { if let d = looper.dialog { DialogView(dialog: d) } }
                        .environmentObject(looper)

                        .background(Theme.c(Theme.body))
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

/// Drives the panel's moving parts in step with the screen: each frame is drawn for the moment it
/// will be seen, so the playheads glide rather than step with a timer's jitter.
final class DisplayLink: NSObject {
    static let shared = DisplayLink()
    private weak var looper: Looper?
    private var link: CADisplayLink?

    func start(on view: NSView?, looper: Looper) {
        guard link == nil, let view else { return }
        self.looper = looper
        let l = view.displayLink(target: self, selector: #selector(frame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        looper.useDisplayLink()
    }

    @objc private func frame(_ l: CADisplayLink) { looper?.displayFrame(seen: l.targetTimestamp) }
}

/// Sizing the window to the looper.
enum WindowFit {
    /// The content height the looper needs at a width (and the width at a height).
    static func height(width: CGFloat, keys: Bool) -> CGFloat {
        PanelView.height(col: (width - 2 * PanelView.pad - 2 * PanelView.side - 9 * PanelView.gap) / 8) + (keys ? KeysArea.height : 0)
    }

    static func fit(_ window: NSWindow, keys: Bool) {
        let content = window.contentRect(forFrameRect: window.frame)
        var w = content.width, h = height(width: w, keys: keys)
        // Too tall for the screen: as tall as it can be, and as wide as that allows.
        if let screen = window.screen?.visibleFrame, h > content.maxY - screen.minY {
            h = content.maxY - screen.minY
            let col = (h - (keys ? KeysArea.height : 0) - PanelView.top - PanelView.pad - PanelView.rows - 7 * PanelView.gap) / 5
            w = PanelView.width(col: col)
        }
        var f = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.maxY - h, width: w, height: h))
        f.origin.y = window.frame.maxY - f.height                 // the top stays where it is
        if f != window.frame { window.setFrame(f, display: true) }
        window.contentAspectRatio = NSSize(width: w, height: h)
    }
}

/// The panel and, when it's open, the playing panel under it.
struct PanelStack: View {
    @EnvironmentObject var looper: Looper
    let size: CGSize
    var body: some View {
        let keys = looper.notePanel ? KeysArea.height : 0
        let col = PanelView.col(fitting: CGSize(width: size.width, height: size.height - keys))
        let w = PanelView.width(col: col)
        VStack(spacing: 0) {
            PanelView(col: col).frame(width: w, height: PanelView.height(col: col))
            if looper.notePanel { KeysArea().frame(width: w) }
        }
        .frame(width: size.width, height: size.height, alignment: .top)   // centred across, from the top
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
