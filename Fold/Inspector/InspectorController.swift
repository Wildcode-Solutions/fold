import AppKit
import CryptoKit
import FoldCore
import SwiftUI
import UniformTypeIdentifiers

/// Colonne de droite : aperçu vivant et informations de la sélection.
final class InspectorController: NSViewController {
    private let state = InspectorState()

    override func loadView() {
        let host = NSHostingView(rootView: InspectorView(state: state))
        host.sizingOptions = []
        view = host
    }

    func show(_ items: [FileItem], folder: String) { state.show(items, folder: folder) }
}

@Observable
final class InspectorState {
    private(set) var items: [FileItem] = []
    /// Suit la sélection avec un léger retard : parcourir au clavier ne doit pas tout charger.
    private(set) var preview: PreviewContent?
    @ObservationIgnored private var previewed: String?
    private(set) var facts: [Fact] = []
    private(set) var tags: Set<String> = []
    private(set) var measure: FolderMeasure?
    private(set) var checksum: String?
    private(set) var isHashing = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var hashTask: Task<Void, Never>?

    struct Fact: Identifiable, Equatable, Sendable {
        let id: String
        let value: String
    }

    func show(_ selected: [FileItem], folder: String) {
        let next = selected.isEmpty ? [DirectoryReader.item(at: folder)].compactMap { $0 } : selected
        guard next != items else { return }
        items = next
        checksum = nil
        isHashing = false
        hashTask?.cancel()
        task?.cancel()
        guard next.count == 1, let item = next.first else {
            preview = nil
            previewed = nil
            facts = []
            tags = []
            measure = nil
            return
        }
        // Même fichier, contenu modifié : on garde l'aperçu à l'écran pendant qu'on le relit.
        if previewed != item.path {
            facts = []
            preview = nil
        }
        previewed = item.path
        measure = item.isDirectory ? FolderSizeStore.shared.measure(item.path) : nil
        task = Task {
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            let content = await PreviewContent.load(item)
            guard !Task.isCancelled else { return }
            preview = content
            let url = item.url
            let found = await Disk.run { (FactFinder.facts(for: item), Self.tagNames(url)) }
            guard !Task.isCancelled else { return }
            facts = found.0
            tags = Set(found.1)
            guard item.isDirectory, DiskAccess.canMeasure(item), !item.isSymlink else { return }
            let flag = CancelFlag()
            let result = await withTaskCancellationHandler {
                await Disk.run(background: true) { FolderSizer.measure(item.path, isCancelled: { flag.isRaised }) }
            } onCancel: { flag.raise() }
            if !Task.isCancelled { measure = result }
        }
    }

    private nonisolated static func tagNames(_ url: URL) -> [String] { (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? [] }

    func toggleTag(_ name: String) {
        guard let item = items.first else { return }
        var names = Tags.names(at: item.url)
        if let index = names.firstIndex(of: name) { names.remove(at: index) } else { names.append(name) }
        Tags.set(names, at: item.url)
        tags = Set(names)
    }

    /// Empreinte à la demande : lire un gros fichier en entier prend du temps.
    func computeChecksum() {
        guard let item = items.first, item.kind == .file else { return }
        isHashing = true
        let flag = CancelFlag()
        hashTask = Task {
            let result = await withTaskCancellationHandler {
                await Disk.run(background: true) { FactFinder.sha256(item.path, isCancelled: { flag.isRaised }) }
            } onCancel: { flag.raise() }
            guard !Task.isCancelled else { return }
            isHashing = false
            checksum = result ?? "Lecture impossible"
        }
    }
}

/// Informations qui demandent de lire le fichier ou l'index. Tout se fait hors du fil principal.
nonisolated enum FactFinder {
    static func facts(for item: FileItem) -> [InspectorState.Fact] {
        var facts: [InspectorState.Fact] = []
        func add(_ name: String, _ value: String?) { if let value, !value.isEmpty { facts.append(.init(id: name, value: value)) } }

        if item.kind == .file, let metadata = MDItemCreate(nil, item.path as CFString) {
            func attribute<T>(_ name: CFString) -> T? { MDItemCopyAttribute(metadata, name) as? T }
            let width: Int? = attribute(kMDItemPixelWidth), height: Int? = attribute(kMDItemPixelHeight)
            if let width, let height { add("Dimensions", "\(width) × \(height)") } else { add("Dimensions", imageSize(item)) }
            if let seconds: Double = attribute(kMDItemDurationSeconds) { add("Durée", clock(seconds)) }
            if let pages: Int = attribute(kMDItemNumberOfPages) { add("Pages", "\(pages)") }
            add("Appareil", attribute(kMDItemAcquisitionModel))
            if let authors: [String] = attribute(kMDItemAuthors) { add("Auteur", authors.joined(separator: ", ")) }
            if let sources: [String] = attribute(kMDItemWhereFroms) { add("Provenance", sources.first(where: { !$0.isEmpty }).flatMap { URL(string: $0)?.host() } ) }
        } else if item.kind == .package, item.fileExtension == "app" {
            add("Version", Bundle(path: item.path)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        }
        if item.isSymlink { add("Pointe vers", try? FileManager.default.destinationOfSymbolicLink(atPath: item.path)) }
        add("Droits", rights(item))
        return facts
    }

    private static func imageSize(_ item: FileItem) -> String? {
        guard UTType(filenameExtension: item.fileExtension)?.conforms(to: .image) == true,
              let source = CGImageSourceCreateWithURL(item.url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return "\(width) × \(height)"
    }

    private static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let rest = String(format: "%02d:%02d", total / 60 % 60, total % 60)
        return total >= 3600 ? "\(total / 3600):\(rest)" : rest
    }

    private static func rights(_ item: FileItem) -> String {
        let letters = Array("rwxrwxrwx")
        let mode = Int(item.permissions)
        let text = String((0..<9).map { mode & (1 << (8 - $0)) != 0 ? letters[$0] : "-" })
        return item.isLocked ? text + "  ·  verrouillé" : text
    }

    static func sha256(_ path: String, isCancelled: () -> Bool) -> String? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        while true {
            if isCancelled() { return nil }
            guard let chunk = autoreleasepool(invoking: { try? file.read(upToCount: 4 << 20) }) else { return nil }
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Vue

private struct InspectorView: View {
    let state: InspectorState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if state.items.count > 1 {
                    ManyView(items: state.items)
                } else if let item = state.items.first {
                    OneView(state: state, item: item)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct OneView: View {
    let state: InspectorState
    let item: FileItem

    var body: some View {
        PreviewView(content: state.preview).frame(maxWidth: .infinity)

        VStack(alignment: .leading, spacing: 4) {
            Text(item.displayName).font(.system(size: 15, weight: .semibold)).textSelection(.enabled)
            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
        }

        HStack(spacing: 7) {
            ForEach(Tags.standard, id: \.name) { tag in
                let isOn = state.tags.contains(tag.name)
                Button { state.toggleTag(tag.name) } label: {
                    Circle().fill(Color(nsColor: Theme.labelColors[tag.label]).opacity(isOn ? 1 : 0.28)).frame(width: 14, height: 14)
                        .overlay { if isOn { Image(systemName: "checkmark").font(.system(size: 7, weight: .black)).foregroundStyle(.white) } }
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help(tag.name)
                .accessibilityLabel(tag.name)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }

        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            line("Modifié", Formatting.exactDate(item.modified))
            line("Créé", Formatting.exactDate(item.created))
            if let measure = state.measure, item.isDirectory {
                line("Contient", "\(Formatting.count(measure.files, "fichier", "fichiers")), \(Formatting.count(measure.folders, "dossier", "dossiers"))")
                line("Sur disque", Formatting.size(measure.diskBytes))
            }
            ForEach(state.facts) { line($0.id, $0.value) }
            GridRow {
                label("Chemin")
                Button {
                    FileClipboard.shared.write(item.path)
                    OperationCenter.shared.inform("Chemin copié")
                } label: {
                    Text(PathTools.abbreviated(item.path)).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain).help("Copier le chemin")
            }
            if item.kind == .file {
                GridRow {
                    label("SHA-256")
                    if let checksum = state.checksum {
                        Text(checksum).font(.system(size: 11).monospaced()).textSelection(.enabled)
                    } else if state.isHashing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Button("Calculer") { state.computeChecksum() }.buttonStyle(.plain).foregroundStyle(.tint)
                    }
                }
            }
        }
        .font(.system(size: 12))
    }

    private var subtitle: String {
        let size: String? = item.isDirectory ? state.measure.map { Formatting.size($0.bytes) } : Formatting.size(item.size)
        return [TypeCatalog.info(for: item).description, size].compactMap { $0 }.joined(separator: "  ·  ")
    }

    private func line(_ name: String, _ value: String) -> some View {
        GridRow {
            label(name)
            Text(value).textSelection(.enabled)
        }
    }

    private func label(_ name: String) -> some View { Text(name).foregroundStyle(.tertiary).gridColumnAlignment(.leading) }
}

private struct ManyView: View {
    let items: [FileItem]

    var body: some View {
        ZStack {
            ForEach(Array(items.prefix(5).enumerated().reversed()), id: \.element.path) { index, item in
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().frame(width: 84, height: 84)
                    .rotationEffect(.degrees(Double(index) * 7 - 10)).offset(x: CGFloat(index) * 12 - 20)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        VStack(alignment: .leading, spacing: 4) {
            Text(Formatting.items(items.count)).font(.system(size: 15, weight: .semibold))
            Text(details).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private var details: String {
        let folders = items.count(where: \.isFolder)
        let bytes = items.filter { !$0.isDirectory }.reduce(0) { $0 + $1.size }
        var parts: [String] = []
        if folders > 0 { parts.append(Formatting.count(folders, "dossier", "dossiers")) }
        if folders < items.count { parts.append("\(Formatting.count(items.count - folders, "fichier", "fichiers")), \(Formatting.size(bytes))") }
        return parts.joined(separator: "  ·  ")
    }
}
