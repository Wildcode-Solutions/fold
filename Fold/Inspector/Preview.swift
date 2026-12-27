import AVKit
import FoldCore
import PDFKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Ce que l'inspecteur montre d'un fichier. Tout est rendu dans l'app : pas d'attente
/// d'un processus extérieur à chaque changement de sélection.
enum PreviewContent {
    case image(NSImage)
    case text(String)
    case pdf(PDFDocument)
    case media(URL, hasPicture: Bool)
    case icon(NSImage)

    /// Lit juste ce qu'il faut pour l'afficher.
    static func load(_ item: FileItem) async -> PreviewContent {
        let icon = NSWorkspace.shared.icon(forFile: item.path)
        guard item.kind == .file, !item.isCloudOnly, item.size > 0 else { return .icon(icon) }
        let type = TypeCatalog.info(for: item).type
        if type.conforms(to: .image), let image = await Disk.run({ Loaded(PreviewReader.image(item.url)) }).value {
            return .image(NSImage(cgImage: image, size: .zero))
        }
        if type.conforms(to: .pdf), let document = await Disk.run({ Loaded(PDFDocument(url: item.url)) }).value { return .pdf(document) }
        if type.conforms(to: .audiovisualContent) {
            let isPlayable = (try? await AVURLAsset(url: item.url).load(.isPlayable)) ?? false
            if isPlayable { return .media(item.url, hasPicture: !type.conforms(to: .audio)) }
        }
        if let text = await Disk.run({ PreviewReader.text(item, type) }) { return .text(text) }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 300, height: 300), scale: 2, representationTypes: .thumbnail)
        if let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { return .image(thumbnail.nsImage) }
        return .icon(icon)
    }

    /// Transporte une valeur créée hors du fil principal, que personne d'autre ne garde.
    private nonisolated struct Loaded<Value>: @unchecked Sendable {
        let value: Value?
        init(_ value: Value?) { self.value = value }
    }
}

nonisolated enum PreviewReader {
    static func image(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Une photo de 50 Mpx est réduite dès la lecture : elle n'entre jamais entière en mémoire.
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 900,
        ] as CFDictionary)
    }

    static func text(_ item: FileItem, _ type: UTType) -> String? {
        // Beaucoup de fichiers de code n'ont pas de type connu : dans le doute, on regarde.
        let isText = type.conforms(to: .text) || type.conforms(to: .json) || type.conforms(to: .propertyList)
        guard isText || type.isDynamic || type == .data, let file = FileHandle(forReadingAtPath: item.path) else { return nil }
        defer { try? file.close() }
        guard var data = try? file.read(upToCount: 12_000), !data.contains(0) else { return nil }
        // La coupe peut tomber au milieu d'un caractère accentué.
        for _ in 0..<4 {
            if let text = String(data: data, encoding: .utf8) { return text }
            guard item.size > 12_000 else { break }
            data.removeLast()
        }
        return isText ? String(data: data, encoding: .isoLatin1) : nil
    }
}

struct PreviewView: View {
    let content: PreviewContent?

    var body: some View {
        switch content {
        case .image(let image):
            Image(nsImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 8)).overlay(Hairline()).frame(maxHeight: 260)
        case .text(let text):
            ScrollView {
                Text(verbatim: text).font(.system(size: 10.5).monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: 220)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12))
            .clipShape(.rect(cornerRadius: 12))
        case .pdf(let document):
            PDFPreview(document: document).frame(height: 300).clipShape(.rect(cornerRadius: 8)).overlay(Hairline())
        case .media(let url, let hasPicture):
            MediaPreview(url: url).frame(height: hasPicture ? 170 : 52).clipShape(.rect(cornerRadius: 12))
        case .icon(let icon):
            Image(nsImage: icon).resizable().scaledToFit().frame(height: 110)
        case nil:
            Color.clear.frame(height: 110)
        }
    }
}

/// Sépare une page blanche d'un fond blanc.
private struct Hairline: View {
    var body: some View { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
}

private struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = false
        view.backgroundColor = .clear
        view.pageShadowsEnabled = false
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) { if view.document !== document { view.document = document } }
}

private struct MediaPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        guard (view.player?.currentItem?.asset as? AVURLAsset)?.url != url else { return }
        view.player?.pause()
        view.player = AVPlayer(url: url)
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}
