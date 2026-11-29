import SwiftUI

extension Looper {
    /// Move the selection in a list screen (keys ↑ ↓, the Circuit's filter knob or Octave ▲ ▼).
    func dialogMove(_ d: Int) {
        guard var dl = dialog, case .list(let rows, _) = dl.kind, !rows.isEmpty else { return }
        dl.selected = max(0, min(rows.count - 1, dl.selected + d))
        dialog = dl
    }
    /// Choose the selected row (Enter, the Circuit's Play).
    func dialogChoose() {
        guard let dl = dialog, case .list(let rows, let pick) = dl.kind, dl.selected < rows.count else { return }
        dialog = nil
        pick(dl.selected)
    }
}

/// A screen over the panel: the name box, or a list (projects, templates, "save first?").
struct DialogView: View {
    @EnvironmentObject var looper: Looper
    let dialog: Dialog

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { looper.dialog = nil }
            VStack(alignment: .leading, spacing: 12) {
                Text(dialog.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.c(Theme.text))
                switch dialog.kind {
                case let .name(initial, note, save, exists): NameBox(initial: initial, note: note, save: save, exists: exists)
                case let .list(rows, pick): list(rows, pick)
                }
            }
            .padding(20)
            .frame(width: 520)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.c(Theme.body)))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.c(Theme.line)))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
        }
    }

    private func list(_ rows: [Dialog.Row], _ pick: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let w = dialog.warn { Text(w).font(.system(size: 13)).foregroundStyle(Theme.c(Theme.accent)) }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                            Button { looper.dialog = nil; pick(i) } label: {
                                HStack(spacing: 12) {
                                    Text(r.name).font(.system(size: 14, weight: r.current ? .semibold : .regular)).foregroundStyle(Theme.c(Theme.text)).lineLimit(1)
                                    Spacer()
                                    if !r.when.isEmpty { Text(r.when).font(.system(size: 12)).foregroundStyle(Theme.c(Theme.muted)) }
                                    if !r.tracks.isEmpty {
                                        HStack(spacing: 3) {
                                            ForEach(Array(r.tracks.enumerated()), id: \.offset) { _, t in
                                                RoundedRectangle(cornerRadius: 2).fill(Theme.c(t.color).opacity(t.on ? 1 : 0.25)).frame(width: 7, height: 12)
                                            }
                                        }
                                    }
                                    if !r.tempo.isEmpty { Text(r.tempo).font(.mono(11)).foregroundStyle(Theme.c(Theme.muted)).frame(width: 64, alignment: .trailing) }
                                }
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .background(RoundedRectangle(cornerRadius: 8).fill(i == dialog.selected ? mix(Theme.slate, 25, Theme.panel2) : Theme.c(Theme.panel2)))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.c(i == dialog.selected ? Theme.slate : Theme.line)))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(i)
                            .onHover { if $0 { looper.dialog?.selected = i } }
                        }
                    }
                }
                .frame(maxHeight: 420)
                .onChange(of: dialog.selected) { _, s in proxy.scrollTo(s) }
            }
        }
    }
}

struct NameBox: View {
    @EnvironmentObject var looper: Looper
    let initial: String
    let note: String
    let save: (String) -> Void
    let exists: (String) -> Bool
    @State private var text = ""
    @State private var replace: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.c(Theme.bg)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.c(Theme.line)))
                .focused($focused)
                .onSubmit(submit)
                .onChange(of: text) { _, _ in replace = nil }
                .onExitCommand { looper.dialog = nil }
            if let r = replace {
                Text("“\(r)” already exists. Save again to replace it.").font(.system(size: 12)).foregroundStyle(Theme.c(Theme.accent))
            } else {
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.c(Theme.muted))
            }
            HStack {
                Spacer()
                Button("Cancel") { looper.dialog = nil }.keyboardShortcut(.cancelAction)
                Button(replace == nil ? "Save" : "Replace", action: submit).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear {
            text = initial
            DispatchQueue.main.async { focused = true }
        }
    }

    private func submit() {
        let n = text.trimmingCharacters(in: .whitespaces).map { "\\/:*?\"<>|".contains($0) ? "-" : String($0) }.joined()
        if n.isEmpty { return }
        // Saving under another one's name replaces it: ask once.
        if replace != n && exists(n) { replace = n; return }
        looper.dialog = nil
        save(n)
    }
}
