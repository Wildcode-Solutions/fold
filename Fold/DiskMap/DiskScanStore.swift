import FoldCore
import Foundation

/// L'analyse complète du disque de démarrage. Elle tourne en arrière-plan, une seule à la fois,
/// et son résultat reste en mémoire jusqu'à la prochaine analyse.
@MainActor
final class DiskScanStore {
    static let shared = DiskScanStore()
    static let root = "/"

    private(set) var scan: DiskScan?
    private(set) var progress = ScanProgress()
    private(set) var isRunning = false
    private var cancelFlag: CancelFlag?
    private var observers: [ObjectIdentifier: () -> Void] = [:]

    func observe(_ owner: AnyObject, _ action: @escaping () -> Void) {
        observers[ObjectIdentifier(owner)] = action
    }

    /// Lance l'analyse de tout le disque de démarrage. Sans effet si elle tourne déjà.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        progress = ScanProgress()
        let flag = CancelFlag()
        cancelFlag = flag
        // Les dossiers protégés sont laissés de côté tant que l'accès complet n'est pas accordé : pas de rafale de demandes.
        let protected = DiskAccess.protectedFolders
        let root = Self.root
        notify()
        Task {
            let result = await Disk.run(background: true) {
                DiskScanner.scan(
                    root,
                    skips: { path in protected.contains { PathTools.isSameOrInside(path, $0) } },
                    isCancelled: { flag.isRaised },
                    progress: { report in
                        Task { @MainActor in
                            DiskScanStore.shared.progress = report
                            DiskScanStore.shared.notify()
                        }
                    }
                )
            }
            isRunning = false
            cancelFlag = nil
            // Une analyse arrêtée ne remplace pas la précédente.
            if let result { scan = result }
            notify()
        }
    }

    /// Arrête l'analyse en cours. Le résultat précédent reste affiché.
    func cancel() {
        cancelFlag?.raise()
    }

    private func notify() {
        observers.values.forEach { $0() }
    }
}
