import AppKit
import FoldCore
import SwiftUI

/// Fenêtre de réglages. Une seule page : s'il en fallait deux, il y aurait trop de réglages.
final class SettingsWindow {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "Réglages"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        DiskAccess.refresh()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @Bindable private var preferences = Preferences.shared
    @State private var hasFullAccess = DiskAccess.isComplete

    private static let terminals: [(id: String, name: String)] = [
        ("com.apple.Terminal", "Terminal"), ("com.googlecode.iterm2", "iTerm"), ("dev.warp.Warp-Stable", "Warp"), ("com.mitchellh.ghostty", "Ghostty"),
        ("net.kovidgoyal.kitty", "kitty"), ("org.alacritty", "Alacritty"), ("com.github.wez.wezterm", "WezTerm"), ("co.zeit.hyper", "Hyper"),
    ]
    private var installed: [(id: String, name: String)] {
        Self.terminals.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
    }
    private var hasNotch: Bool { NotchController.notchedScreen != nil }

    var body: some View {
        Form {
            Section("Affichage") {
                Toggle("Dossiers en premier", isOn: $preferences.foldersFirst)
                Toggle("Éléments masqués", isOn: $preferences.showsHidden)
                Toggle(isOn: $preferences.showsFolderSizes) {
                    Text("Taille des dossiers")
                    Text("Calculée en arrière-plan, sans gêner la navigation.")
                }
                Toggle(isOn: $preferences.showsGit) {
                    Text("État Git")
                    Text("Branche et fichiers modifiés, dans les dossiers suivis par Git.")
                }
            }
            Section("Clavier") {
                Toggle(isOn: $preferences.returnOpens) {
                    Text("Retour ouvre l’élément")
                    Text("Sinon Retour renomme, comme dans le Finder. ⌘↓ ouvre toujours.")
                }
            }
            Section("Encoche") {
                Toggle(isOn: $preferences.showsNotch) {
                    Text("Survoler l’encoche")
                    Text("Passez le pointeur sur l’encoche pour voir l’étagère, les dossiers récents et l’espace disque. Glissez-y des fichiers pour les poser sur l’étagère.")
                }
                .disabled(!hasNotch)
                Toggle(isOn: $preferences.showsWeather) {
                    Text("Météo dans l’encoche")
                    Text("Température et prévisions du jour. Fold demande votre position, arrondie à une dizaine de kilomètres, et l’envoie à Open-Meteo.")
                }
                .disabled(!hasNotch || !preferences.showsNotch)
                if !hasNotch {
                    Text("Cet écran n’a pas d’encoche.")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Terminal") {
                Picker("Ouvrir les dossiers dans", selection: $preferences.terminal) {
                    ForEach(installed, id: \.id) { Text($0.name).tag($0.id) }
                }
            }
            Section("Autorisation") {
                LabeledContent {
                    if hasFullAccess {
                        Label("Accordé", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Ouvrir les réglages…") { DiskAccess.openSettings() }
                    }
                } label: {
                    Text("Accès complet au disque")
                    Text("Nécessaire pour voir la corbeille et mesurer Documents ou Bureau sans demande répétée.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            DiskAccess.refresh()
            hasFullAccess = DiskAccess.isComplete
        }
    }
}
