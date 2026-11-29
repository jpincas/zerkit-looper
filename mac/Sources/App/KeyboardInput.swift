import AppKit
import Carbon.HIToolbox

/// The computer keyboard (main.js's keydown): a one-octave piano on the home row, and the
/// looper's shortcuts. Physical key positions, so it works on any layout.
final class KeyboardInput {
    private weak var looper: Looper?
    private var monitor: Any?

    /// White keys on the home row (A S D F G H J), black keys on the row above (W E · T Y U).
    static let piano: [Int: Int] = [
        kVK_ANSI_A: 0, kVK_ANSI_W: 1, kVK_ANSI_S: 2, kVK_ANSI_E: 3, kVK_ANSI_D: 4, kVK_ANSI_F: 5,
        kVK_ANSI_T: 6, kVK_ANSI_G: 7, kVK_ANSI_Y: 8, kVK_ANSI_H: 9, kVK_ANSI_U: 10, kVK_ANSI_J: 11,
    ]
    static let digits: [Int: Int] = [
        kVK_ANSI_1: 1, kVK_ANSI_2: 2, kVK_ANSI_3: 3, kVK_ANSI_4: 4, kVK_ANSI_5: 5, kVK_ANSI_6: 6, kVK_ANSI_7: 7, kVK_ANSI_8: 8, kVK_ANSI_0: 0,
    ]

    init(looper: Looper) {
        self.looper = looper
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
            self?.handle(e) ?? e
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.looper?.releaseAll(prefix: "key:")
            self?.looper?.shiftKey = false
        }
    }

    /// The event, or nil when it was ours (so the window doesn't beep).
    private func handle(_ e: NSEvent) -> NSEvent? {
        guard let l = looper else { return e }
        if e.type == .flagsChanged {
            let shift = e.modifierFlags.contains(.shift)
            if shift != l.shiftKey { l.shiftKey = shift }
            return e
        }
        // A text field has the keyboard (naming a project...): leave it alone.
        if let r = NSApp.keyWindow?.firstResponder, r is NSTextView { return e }
        let flags = e.modifierFlags.intersection([.command, .control, .option])
        if !flags.isEmpty { return e }                         // ⌘ shortcuts go to the menus
        let code = Int(e.keyCode)
        let src = "key:\(code)"
        // A screen is up: keys are for it.
        if l.dialog != nil {
            guard e.type == .keyDown else { return nil }
            switch code {
            case kVK_UpArrow: l.dialogMove(-1)
            case kVK_DownArrow: l.dialogMove(1)
            case kVK_Return, kVK_Space: l.dialogChoose()
            case kVK_Escape: l.dialog = nil
            default: break
            }
            return nil
        }
        if e.type == .keyUp {
            if Self.piano[code] != nil { l.release(src); return nil }
            return e
        }
        if let s = Self.piano[code] {
            if !e.isARepeat { l.press(src, s) }
            return nil
        }
        // Settings: ▲ ▼ choose, Enter / Space pick, ⌫ deletes.
        if l.page == .settings && l.editor == nil {
            switch code {
            case kVK_UpArrow: l.settingsMove(-1); return nil
            case kVK_DownArrow: l.settingsMove(1); return nil
            case kVK_Return, kVK_Space: l.settingsEnter(); return nil
            case kVK_Delete, kVK_ForwardDelete: l.settingsDelete(); return nil
            case kVK_Escape: l.togglePage(.settings); return nil
            default: break
            }
        }
        let isArrow = code == kVK_UpArrow || code == kVK_DownArrow
        if e.isARepeat && !isArrow { return nil }
        let shift = e.modifierFlags.contains(.shift)
        if let d = Self.digits[code] {
            if d == 0 { l.jamButton() } else { l.select(d - 1) }
            return nil
        }
        switch code {
        case kVK_Space: l.play()
        case kVK_ANSI_X: l.record()
        case kVK_ANSI_Z: shift ? l.redo() : l.undo()
        case kVK_ANSI_C: l.toggleClick()
        case kVK_UpArrow: l.tempo(shift ? 5 : 1)
        case kVK_DownArrow: l.tempo(shift ? -5 : -1)
        case kVK_ANSI_Comma: l.octave(-1)
        case kVK_ANSI_Period: l.octave(1)
        case kVK_Delete, kVK_ForwardDelete: shift ? l.clearAll() : l.clearTrack()
        case kVK_Escape: if l.page != .looper { l.page = .looper } else { return e }
        default: return e
        }
        return nil
    }
}
