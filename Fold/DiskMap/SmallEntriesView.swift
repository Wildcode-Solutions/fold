import AppKit
import SwiftUI

/// Un élément que la carte ne peut pas nommer : il est listé sous elle, cliquable.
struct SmallEntry: Identifiable {
    let id: String
    let title: String
    let detail: String
    let color: NSColor
    /// `nil` pour le bloc des petits fichiers, qui ne s'ouvre pas.
    let path: String?
    let isFolder: Bool
}

/// Tous les petits éléments, nommés, sous la carte. Un clic sur un dossier y entre, un clic sur un fichier le montre dans Fold.
struct SmallEntriesView: View {
    let entries: [SmallEntry]
    let onActivate: (SmallEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Trop petits pour être nommés sur la carte · \(entries.count)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            ScrollView {
                // SwiftUI.GridItem : le projet a sa propre classe GridItem, qui masquerait celle-ci.
                LazyVGrid(columns: [SwiftUI.GridItem(.adaptive(minimum: 170), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(entries) { entry in
                        Button {
                            onActivate(entry)
                        } label: {
                            chip(entry)
                        }
                        .buttonStyle(.plain)
                        .disabled(entry.path == nil)
                        .help(entry.title)
                    }
                }
            }
        }
    }

    private func chip(_ entry: SmallEntry) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color(nsColor: entry.color))
                .frame(width: 7, height: 7)
            Text(entry.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(entry.detail)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: entry.color).opacity(0.12)))
    }
}
