import AppKit
import FoldCore
import SwiftUI

/// Ce que montre la zone de l'encoche. Rien n'est visible tant qu'elle est fermée : elle se confond
/// alors avec l'encoche elle-même.
struct NotchView: View {
    let model: NotchModel

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: model.notchHeight)
            if model.isOpen {
                HStack(alignment: .top, spacing: 14) {
                    ShelfColumn(isTargeted: model.isDropTargeted)
                    RecentsColumn(paths: model.recents)
                    DiskColumn(volume: model.volume)
                    if Preferences.shared.showsWeather {
                        WeatherColumn(weather: model.weather)
                    }
                }
                .padding(.horizontal, 18)
                // Le contenu descend sous l'encoche, pour ne pas la coller.
                .padding(.top, 12)
                .padding(.bottom, 14)
                .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            Color.black,
            in: UnevenRoundedRectangle(bottomLeadingRadius: model.isOpen ? 24 : 10, bottomTrailingRadius: model.isOpen ? 24 : 10)
        )
        .environment(\.colorScheme, .dark)
        .animation(.smooth(duration: 0.25), value: model.isOpen)
        .animation(.smooth(duration: 0.2), value: model.isDropTargeted)
    }
}

// MARK: - Colonnes

/// Une colonne de la zone : un titre discret, puis son contenu.
private struct NotchColumn<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            content
            Spacer(minLength: 0)
        }
        .frame(width: 160, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// L'étagère : on y dépose des fichiers depuis n'importe où, on les reprend en les glissant dehors.
private struct ShelfColumn: View {
    let isTargeted: Bool

    var body: some View {
        NotchColumn(title: "Étagère", symbol: "tray") {
            let paths = Shelf.shared.paths
            if paths.isEmpty {
                EmptyShelf(isTargeted: isTargeted)
            } else {
                ForEach(paths.prefix(4), id: \.self) { path in
                    NotchRow(title: PathTools.name(of: path), path: path) { NotchController.open(path) }
                        .onDrag { NSItemProvider(object: URL(filePath: path) as NSURL) }
                }
                if paths.count > 4 {
                    Text("+ \(paths.count - 4) autres")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.accentColor, lineWidth: isTargeted ? 2 : 0)
                .padding(-6)
        )
    }
}

private struct EmptyShelf: View {
    let isTargeted: Bool

    var body: some View {
        Text("Glissez ici\ndes fichiers")
            .font(.system(size: 12))
            .multilineTextAlignment(.center)
            .foregroundStyle(isTargeted ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 100)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .help("Posez des fichiers ici pour les reprendre plus tard, ailleurs")
    }
}

/// Les dossiers qu'on a visités le plus récemment, ou le plus souvent.
private struct RecentsColumn: View {
    let paths: [String]

    var body: some View {
        NotchColumn(title: "Récents", symbol: "clock") {
            if paths.isEmpty {
                Text("Aucun dossier récent")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
            }
            ForEach(paths, id: \.self) { path in
                NotchRow(title: LocalizedName.of(path), path: path) { NotchController.open(path) }
            }
        }
    }
}

/// Le disque de démarrage : sa place, et deux raccourcis.
private struct DiskColumn: View {
    let volume: VolumeUsage?

    var body: some View {
        NotchColumn(title: "Disque", symbol: "internaldrive") {
            if let volume {
                Text(volume.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                UsageBar(fraction: volume.fraction)
                Text("\(Formatting.roughSize(volume.available)) libres sur \(Formatting.roughSize(volume.total))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("Utilisé : \(Formatting.roughSize(volume.used)) sur \(Formatting.roughSize(volume.total))")
                NotchButton(title: "Carte du disque", symbol: "chart.pie", action: NotchController.showDiskMap)
                    .padding(.top, 4)
                NotchButton(title: "Nouvelle fenêtre", symbol: "macwindow.badge.plus", action: NotchController.newWindow)
            } else {
                Text("Capacité indisponible")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Éléments

/// Une ligne cliquable, avec l'icône du fichier et un fond qui apparaît sous le pointeur.
private struct NotchRow: View {
    let title: String
    let path: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    .resizable()
                    .frame(width: 16, height: 16)
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(isHovered ? 0.14 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(path)
    }
}

private struct NotchButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(isHovered ? 0.2 : 0.09)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// La météo du lieu : la température actuelle, puis le minimum et le maximum du jour.
private struct WeatherColumn: View {
    let weather: WeatherModel

    var body: some View {
        NotchColumn(title: "Météo", symbol: "cloud.sun") {
            switch weather.state {
            case .loaded(let forecast):
                HStack(spacing: 8) {
                    Image(systemName: forecast.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 24))
                    Text("\(forecast.temperature) °")
                        .font(.system(size: 24, weight: .semibold))
                        .monospacedDigit()
                }
                Text(forecast.condition)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Text("Min \(forecast.minimum) ° · Max \(forecast.maximum) °")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            case .idle, .loading:
                Text("Chargement…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
            case .denied:
                Text("Position non autorisée")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
                NotchButton(title: "Réglages", symbol: "gearshape", action: WeatherModel.openLocationSettings)
            case .unavailable(let message):
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
                NotchButton(title: "Réessayer", symbol: "arrow.clockwise") { weather.refreshIfNeeded() }
            }
        }
    }
}

/// La part utilisée du disque ; elle passe à l'orange quand il se remplit.
private struct UsageBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule()
                    .fill(fraction > 0.9 ? Color.orange : Color.accentColor)
                    .frame(width: max(6, proxy.size.width * fraction))
            }
        }
        .frame(height: 6)
        .help("\(Int((fraction * 100).rounded())) % utilisé")
    }
}
