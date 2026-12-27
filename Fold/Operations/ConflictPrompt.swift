import AppKit
import FoldCore
import SwiftUI

/// Demande quoi faire quand un élément porte déjà ce nom.
enum ConflictPrompt {
    static func ask(_ conflict: FileConflict, in window: NSWindow?) async -> ConflictResolution {
        await withCheckedContinuation { continuation in
            let panel = SheetPanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
            var isAnswered = false
            let view = ConflictView(conflict: conflict) { resolution in
                guard !isAnswered else { return }
                isAnswered = true
                if let parent = panel.sheetParent { parent.endSheet(panel) } else { panel.close() }
                continuation.resume(returning: resolution)
            }
            panel.contentViewController = NSHostingController(rootView: view)
            panel.isReleasedWhenClosed = false
            if let window, window.isVisible {
                window.beginSheet(panel)
            } else {
                panel.center()
                panel.makeKeyAndOrderFront(nil)
            }
        }
    }
}

private struct ConflictView: View {
    let conflict: FileConflict
    let answer: (ConflictResolution) -> Void
    @State private var appliesToAll = false

    private var name: String { PathTools.displayName(PathTools.name(of: conflict.existing.path)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("« \(name) » existe déjà").font(.title3.weight(.semibold)).lineLimit(2)
                Text(conflict.canMerge
                    ? "Fusionner réunit le contenu des deux dossiers sans rien effacer."
                    : "L’élément remplacé ira dans la corbeille : vous pourrez revenir en arrière.")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                SideCard(title: "Déjà en place", side: conflict.existing, other: conflict.source)
                Image(systemName: "arrow.left").foregroundStyle(.tertiary)
                SideCard(title: "À placer", side: conflict.source, other: conflict.existing)
            }
            if conflict.remaining > 0 {
                Toggle("Appliquer aux \(conflict.remaining + 1) conflits", isOn: $appliesToAll)
            }
            HStack {
                Button("Annuler", role: .cancel) { answer(ConflictResolution(.cancel)) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Ignorer") { choose(.skip) }
                Button("Remplacer") { choose(.replace) }.disabled(!conflict.canReplace)
                    .help(conflict.canReplace ? "" : "Impossible : cet élément contient celui que vous déplacez.")
                if conflict.canMerge {
                    Button("Garder les deux") { choose(.keepBoth) }
                    Button("Fusionner") { choose(.merge) }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Garder les deux") { choose(.keepBoth) }.keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 560)
    }

    private func choose(_ choice: ConflictChoice) { answer(ConflictResolution(choice, applyToAll: appliesToAll)) }
}

private struct SideCard: View {
    let title: String
    let side: FileConflict.Side
    let other: FileConflict.Side

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: side.path)).resizable().frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(Formatting.date(side.modified))
                    // Le plus récent et le plus lourd : ce qu'on cherche à savoir avant de choisir.
                    if side.modified > other.modified { Tag(text: "plus récent") }
                }
                if !side.isDirectory {
                    HStack(spacing: 6) {
                        Text(Formatting.size(side.size)).foregroundStyle(.secondary)
                        if side.size > other.size { Tag(text: "plus gros") }
                    }
                }
            }
            .font(.callout)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 66)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }

    private struct Tag: View {
        let text: String
        var body: some View {
            Text(text).font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(.tint.opacity(0.18), in: .capsule).foregroundStyle(.tint)
        }
    }
}
