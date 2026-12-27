import AppKit
import FoldCore
import SwiftUI

protocol PillActions: AnyObject {
    func pillDidChangeQuery(_ text: String)
    func pillDidChangeScope(_ scope: PaneModel.Scope)
    func pillMoveSelection(_ offset: Int)
    func pillOpenSelection()
    func pillPreview()
    func pillClose()
    func pillUndo()
}

/// Ce que montre la pastille d'un panneau.
@Observable
final class PillState {
    var summary = ""
    var selection = ""
    var query = ""
    var matches = ""
    var scope: PaneModel.Scope = .here
    var isSearching = false
    /// Le champ de recherche a le clavier (⌘F), par opposition au filtre tapé à la volée.
    var isEditing = false
    /// Les opérations s'affichent dans le panneau actif seulement.
    var showsOperations = true

    @ObservationIgnored weak var actions: (any PillActions)?
    @ObservationIgnored var frame: CGRect = .zero
}

/// La seule surface d'état de Fold. Une capsule de verre qui dit, selon le moment :
/// combien d'éléments, ce qui est sélectionné, ce qu'on cherche, ce qui se copie, ce qu'on peut annuler.
struct PillView: View {
    let state: PillState
    private var center: OperationCenter { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Content: Hashable { case operation, notice, search, selection, summary, nothing }

    private var content: Content {
        if state.isEditing || !state.query.isEmpty { return .search }
        if state.showsOperations {
            if !center.visible.isEmpty { return .operation }
            if center.notice != nil { return .notice }
        }
        if !state.selection.isEmpty { return .selection }
        return state.summary.isEmpty ? .nothing : .summary
    }

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if content != .nothing {
                Group {
                    switch content {
                    case .operation: OperationLine(operations: center.visible)
                    case .notice: if let notice = center.notice { NoticeLine(notice: notice, undo: { state.actions?.pillUndo() }) }
                    case .search: SearchLine(state: state)
                    case .selection: Text(state.selection).lineLimit(1).truncationMode(.middle).foregroundStyle(.primary)
                    case .summary, .nothing: Text(state.summary).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .padding(.horizontal, 14)
                .frame(height: 32)
                .fixedSize(horizontal: content == .summary, vertical: true)
                .glassEffect(.regular.interactive(content != .summary), in: .capsule)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.frame = $0 }
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
        }
        .padding(.bottom, 14)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.18), value: content)
        .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: state.selection)
        .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: center.notice)
        .onChange(of: content == .nothing) { if $1 { state.frame = .zero } }
    }
}

private struct OperationLine: View {
    let operations: [RunningOperation]

    var body: some View {
        if let operation = operations.first {
            HStack(spacing: 10) {
                ProgressRing(fraction: operation.progress.fraction)
                Text(operation.title).lineLimit(1).truncationMode(.middle)
                Text(detail(operation)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                if operations.count > 1 {
                    Text("+\(operations.count - 1)").foregroundStyle(.secondary)
                }
                Button(operation.isPaused ? "Reprendre" : "Pause", systemImage: operation.isPaused ? "play.fill" : "pause.fill") { operation.togglePause() }
                    .help(operation.isPaused ? "Reprendre" : "Mettre en pause")
                Button("Arrêter", systemImage: "xmark") { operation.control.cancel() }.help("Arrêter")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(PillButtonStyle())
        }
    }

    private func detail(_ operation: RunningOperation) -> String {
        if operation.isPaused { return "En pause" }
        guard let fraction = operation.progress.fraction else { return "Préparation…" }
        let percent = "\(Int(fraction * 100)) %"
        guard let remaining = operation.remaining, remaining > 2 else { return percent }
        return "\(percent)  ·  \(Formatting.duration(remaining))"
    }
}

private struct ProgressRing: View {
    let fraction: Double?

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2.5)
            if let fraction {
                Circle().trim(from: 0, to: max(0.02, fraction))
                    .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.12), value: fraction)
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .frame(width: 15, height: 15)
    }
}

private struct NoticeLine: View {
    let notice: OperationCenter.Notice
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.tone == .success ? "checkmark" : "exclamationmark.triangle.fill")
                .foregroundStyle(notice.tone == .success ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .font(.system(size: 11, weight: .bold))
            Text(notice.text).lineLimit(1).truncationMode(.middle).help(notice.detail ?? notice.text)
            if notice.canUndo { Button("Annuler", action: undo).buttonStyle(PillButtonStyle(isTinted: true)) }
            if notice.tone == .failure {
                Button("Fermer", systemImage: "xmark") { OperationCenter.shared.dismissNotice() }
                    .labelStyle(.iconOnly).buttonStyle(PillButtonStyle())
            }
        }
    }
}

private struct SearchLine: View {
    let state: PillState

    var body: some View {
        HStack(spacing: 9) {
            if state.isSearching {
                ProgressView().controlSize(.mini).frame(width: 13)
            } else {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).frame(width: 13)
            }
            if state.isEditing {
                PillField(state: state).frame(minWidth: 90, idealWidth: 170, maxWidth: 220, minHeight: 18, maxHeight: 18)
            } else {
                Text(state.query).lineLimit(1).truncationMode(.head)
            }
            if !state.matches.isEmpty { Text(state.matches).foregroundStyle(.secondary) }
            HStack(spacing: 2) {
                ForEach(PaneModel.Scope.allCases, id: \.self) { scope in
                    Button(scope.title) { state.actions?.pillDidChangeScope(scope) }
                        .buttonStyle(ScopeButtonStyle(isOn: scope == state.scope))
                }
            }
            Button("Fermer", systemImage: "xmark") { state.actions?.pillClose() }
                .labelStyle(.iconOnly).buttonStyle(PillButtonStyle())
        }
    }
}

private struct ScopeButtonStyle: ButtonStyle {
    let isOn: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(isOn ? .primary : .secondary)
            .background(isOn ? AnyShapeStyle(.primary.opacity(0.13)) : AnyShapeStyle(.clear), in: .capsule)
            .contentShape(.capsule)
    }
}

struct PillButtonStyle: ButtonStyle {
    var isTinted = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(isTinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .padding(.vertical, 6).padding(.horizontal, 4)
            .opacity(configuration.isPressed ? 0.5 : 1)
            .contentShape(.rect)
    }
}

/// Champ de recherche qui laisse les flèches, Retour et Échap piloter la liste.
private struct PillField: NSViewRepresentable {
    let state: PillState

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusingField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12, weight: .medium)
        field.placeholderString = "Rechercher"
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.stringValue = state.query
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        if field.stringValue != state.query { field.stringValue = state.query }
    }

    final class FocusingField: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // Au tour de boucle suivant : SwiftUI n'a pas fini d'installer la vue.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window === window else { return }
                window.makeFirstResponder(self)
                self.currentEditor()?.selectedRange = NSRange(location: self.stringValue.utf16.count, length: 0)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let state: PillState
        init(state: PillState) { self.state = state }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            state.actions?.pillDidChangeQuery(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): state.actions?.pillMoveSelection(1)
            case #selector(NSResponder.moveUp(_:)): state.actions?.pillMoveSelection(-1)
            case #selector(NSResponder.insertNewline(_:)): state.actions?.pillOpenSelection()
            case #selector(NSResponder.cancelOperation(_:)): state.actions?.pillClose()
            case #selector(NSResponder.insertTab(_:)):
                let scopes = PaneModel.Scope.allCases
                state.actions?.pillDidChangeScope(scopes[(state.scope.rawValue + 1) % scopes.count])
            default: return false
            }
            return true
        }
    }
}
