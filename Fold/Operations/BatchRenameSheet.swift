import AppKit
import FoldCore
import SwiftUI

/// Renommer plusieurs éléments d'un coup, en voyant le résultat avant de valider.
enum BatchRenameSheet {
    static func present(_ items: [FileItem], siblings: [String], in window: NSWindow?, then: @escaping ([String]) -> Void) {
        guard let window else { return }
        let sheet = SheetPanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView, .resizable], backing: .buffered, defer: true)
        sheet.contentViewController = NSHostingController(rootView: BatchRenameView(items: items, siblings: siblings) { pairs in
            // Retour peut arriver par le champ et par le bouton : on ne répond qu'une fois.
            guard sheet.sheetParent != nil else { return }
            window.endSheet(sheet)
            guard let pairs, !pairs.isEmpty else { return }
            OperationCenter.shared.perform(.rename(pairs), in: window) { receipt in
                if receipt.failures.isEmpty { then(pairs.map(\.to)) }
            }
        })
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet)
    }
}

/// Feuille où les raccourcis d'édition restent au champ de texte.
final class SheetPanel: NSPanel {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleTextEditingKey(event) || super.performKeyEquivalent(with: event)
    }
}

private struct BatchRenameView: View {
    let items: [FileItem]
    let siblings: [String]
    let finish: ([RenamePair]?) -> Void
    @State private var recipe = RenameRecipe()
    @State private var previews: [RenamePreview] = []
    @FocusState private var isFindFocused: Bool

    private var ready: [RenamePreview] { previews.filter { $0.status == .ready } }
    private var canRename: Bool { !ready.isEmpty && problems == 0 && recipe.regexProblem == nil }
    private var problems: Int { previews.count { if case .problem = $0.status { true } else { false } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Renommer \(items.count) éléments").font(.title3.weight(.semibold))

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Rechercher").foregroundStyle(.secondary)
                    HStack {
                        TextField("", text: $recipe.find, prompt: Text("Texte à remplacer")).focused($isFindFocused)
                        Toggle("Aa", isOn: $recipe.matchesCase).help("Respecter la casse")
                        Toggle(".*", isOn: $recipe.usesRegex).help("Expression régulière")
                    }
                    .toggleStyle(.button)
                }
                GridRow {
                    Text("Remplacer par").foregroundStyle(.secondary)
                    TextField("", text: $recipe.replacement, prompt: Text("Rien : le texte trouvé est retiré"))
                }
                GridRow {
                    Text("Modèle").foregroundStyle(.secondary)
                    HStack {
                        TextField("", text: $recipe.template)
                        Menu("Insérer", systemImage: "plus") {
                            ForEach(RenameRecipe.tokens, id: \.token) { token in
                                Button("\(token.title)  \(token.token)") { recipe.template += token.token }
                            }
                        }
                        .labelStyle(.iconOnly).fixedSize().help("Numéro, date, dossier…")
                    }
                }
                GridRow {
                    Text("Casse").foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        Picker("Casse", selection: $recipe.letterCase) {
                            ForEach(RenameRecipe.LetterCase.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        if ["{n}", "{nn}", "{nnn}"].contains(where: recipe.template.contains) {
                            Stepper("Numéroter à partir de \(recipe.numberStart)", value: $recipe.numberStart, in: 0...99999)
                        }
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { if canRename { finish(ready.map(\.pair)) } }

            List(previews) { preview in
                HStack(spacing: 10) {
                    Text(preview.oldName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                    result(preview).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 12))
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
            .frame(minHeight: 180)

            HStack {
                Text(status).font(.callout).foregroundStyle(problems > 0 || recipe.regexProblem != nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                Spacer()
                Button("Annuler", role: .cancel) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("Renommer") { finish(ready.map(\.pair)) }.keyboardShortcut(.defaultAction)
                    .disabled(!canRename)
            }
            .controlSize(.large)
        }
        .padding(22)
        .frame(minWidth: 600, idealWidth: 640, minHeight: 460, idealHeight: 520)
        .onAppear { isFindFocused = true }
        .task(id: recipe) {
            let (items, recipe, siblings) = (items, recipe, siblings)
            // Les dates de prise de vue se lisent dans les photos : à côté du fil principal.
            let next = await Disk.run { BatchRenamer.preview(items, recipe: recipe, siblings: siblings) }
            if !Task.isCancelled { previews = next }
        }
    }

    @ViewBuilder
    private func result(_ preview: RenamePreview) -> some View {
        switch preview.status {
        case .unchanged: Text(preview.newName).foregroundStyle(.tertiary)
        case .ready: Text(preview.newName).fontWeight(.medium)
        case .problem(let message): Text(preview.newName.isEmpty ? message : "\(preview.newName)  —  \(message)").foregroundStyle(.orange)
        }
    }

    private var status: String {
        if let problem = recipe.regexProblem { return problem }
        if problems > 0 { return Formatting.count(problems, "nom à corriger", "noms à corriger") }
        return ready.isEmpty ? "Aucun changement" : Formatting.count(ready.count, "nom change", "noms changent")
    }
}
