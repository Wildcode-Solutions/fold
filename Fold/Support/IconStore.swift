import AppKit
import FoldCore
import QuickLookThumbnailing

/// Icônes du système. La générique s'affiche tout de suite ; l'icône propre à l'élément
/// (application, dossier personnalisé) la remplace dès qu'elle est prête.
final class IconStore {
    static let shared = IconStore()

    private var generic: [String: NSImage] = [:]
    private let specific = NSCache<NSString, NSImage>()
    private var waiting: [String: [(NSImage) -> Void]] = [:]

    private init() { specific.countLimit = 4000 }

    func generic(for item: FileItem) -> NSImage {
        let key = item.kind == .folder ? "/" : (item.kind == .package ? "p:" : "f:") + item.fileExtension
        if let known = generic[key] { return known }
        let image = NSWorkspace.shared.icon(for: TypeCatalog.info(for: item).type)
        generic[key] = image
        return image
    }

    /// L'image à montrer immédiatement.
    func icon(for item: FileItem, size: CGFloat) -> NSImage {
        specific.object(forKey: key(item, size)) ?? generic(for: item)
    }

    /// Charge l'icône propre à l'élément s'il en a une. `update` n'est appelé que si l'image change.
    func refine(_ item: FileItem, size: CGFloat, update: @escaping (NSImage) -> Void) {
        guard item.isDirectory || item.hasCustomIcon || item.isAlias || item.isSymlink else { return }
        let key = key(item, size)
        if specific.object(forKey: key) != nil { return }
        let id = key as String
        if waiting[id] != nil {
            waiting[id]!.append(update)
            return
        }
        waiting[id] = [update]
        let path = item.path
        Task {
            // Le premier rendu d'une icône d'application peut prendre 50 ms : hors du fil principal.
            let rendered = await Disk.run { RenderedIcon(path: path, points: size) }
            let image = NSImage(cgImage: rendered.image, size: NSSize(width: size, height: size))
            specific.setObject(image, forKey: key)
            waiting.removeValue(forKey: id)?.forEach { $0(image) }
        }
    }

    private func key(_ item: FileItem, _ size: CGFloat) -> NSString {
        "\(Int(size)):\(Int(item.modified)):\(item.label):\(item.path)" as NSString
    }

    private nonisolated struct RenderedIcon: @unchecked Sendable {
        let image: CGImage
        init(path: String, points: CGFloat) {
            let icon = NSWorkspace.shared.icon(forFile: path)
            let pixels = Int(points * 2)
            let context = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.interpolationQuality = .high
            var rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
            if let source = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                context.draw(source, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
            }
            image = context.makeImage()!
        }
    }
}

/// Aperçus du contenu : images, vidéos, PDF, modèles 3D.
final class ThumbnailStore {
    static let shared = ThumbnailStore()

    private let cache = NSCache<NSString, NSImage>()
    /// Fichiers dont l'aperçu a échoué : inutile de réessayer à chaque passage.
    private var failures: Set<String> = []

    private init() { cache.totalCostLimit = 220 * 1024 * 1024 }

    func cached(_ item: FileItem, size: CGFloat) -> NSImage? { cache.object(forKey: key(item, size)) }

    /// Demande un aperçu. Le jeton rendu permet d'abandonner si la cellule sort de l'écran.
    func request(_ item: FileItem, size: CGFloat, completion: @escaping @MainActor @Sendable (NSImage) -> Void) -> Token? {
        let key = key(item, size) as String
        guard !item.isCloudOnly, !failures.contains(key) else { return nil }
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url, size: CGSize(width: size, height: size), scale: 2, representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable representation, error in
            let image = representation.map { Rendered(image: $0.cgImage) }
            let wasCancelled = (error as? QLThumbnailError)?.code == .requestCancelled
            Task { @MainActor in
                guard let image else {
                    if !wasCancelled { self.failures.insert(key) }
                    return
                }
                let result = NSImage(cgImage: image.image, size: NSSize(width: image.image.width / 2, height: image.image.height / 2))
                self.cache.setObject(result, forKey: key as NSString, cost: image.image.bytesPerRow * image.image.height)
                completion(result)
            }
        }
        return Token(request: request)
    }

    private func key(_ item: FileItem, _ size: CGFloat) -> NSString {
        "\(Int(size)):\(item.modified):\(item.size):\(item.path)" as NSString
    }

    private nonisolated struct Rendered: @unchecked Sendable { let image: CGImage }

    final class Token {
        private let request: QLThumbnailGenerator.Request
        init(request: QLThumbnailGenerator.Request) { self.request = request }
        func cancel() { QLThumbnailGenerator.shared.cancel(request) }
    }
}
