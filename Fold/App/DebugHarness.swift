#if DEBUG
import AppKit
import FoldCore
import Quartz
import SwiftUI

/// Banc d'essai : rejoue un scénario dans une fenêtre en arrière-plan et la photographie.
/// Actif seulement si `FOLD_SCRIPT` désigne un fichier de commandes. Absent des versions livrées.
enum DebugHarness {
    static private(set) var isRunning = false
    private static var window: MainWindowController?
    private static let output = ProcessInfo.processInfo.environment["FOLD_OUTPUT"] ?? NSTemporaryDirectory()

    static func start(openWindow: @escaping (SavedWindow) -> MainWindowController) -> Bool {
        guard let path = ProcessInfo.processInfo.environment["FOLD_SCRIPT"], let script = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        isRunning = true
        NSApp.setActivationPolicy(.accessory)
        // Les essais ne touchent ni au presse-papiers ni à la corbeille de l'utilisateur.
        FileClipboard.shared.pasteboard = NSPasteboard(name: NSPasteboard.Name("fr.fold.essais"))
        FileClipboard.shared.pasteboard.clearContents()
        let trash = output + "/corbeille"
        try? FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
        OperationCenter.shared.environment = OperationRunner.Environment { path in
            let target = PathTools.join(trash, UUID().uuidString.prefix(8) + " " + PathTools.name(of: path))
            try FileManager.default.moveItem(atPath: path, toPath: target)
            return target
        }
        Task {
            for line in script.split(separator: "\n").map(String.init) where !line.hasPrefix("#") {
                let words = line.split(separator: " ", maxSplits: 1).map(String.init)
                guard let command = words.first else { continue }
                await run(command, words.count > 1 ? words[1] : "", openWindow)
            }
            fflush(stdout)
            exit(0)
        }
        return true
    }

    private static func run(_ command: String, _ argument: String, _ openWindow: (SavedWindow) -> MainWindowController) async {
        let numbers = argument.split(separator: " ").compactMap { Double($0) }
        switch command {
        case "window":
            window = openWindow(.folder(argument))
            window?.window?.orderBack(nil)
        case "dark": NSApp.appearance = NSAppearance(named: argument == "0" ? .aqua : .darkAqua)
        case "size": window?.window?.setContentSize(NSSize(width: numbers[0], height: numbers[1]))
        case "open": pane?.open(path: argument)
        case "wait": try? await Task.sleep(for: .milliseconds(Int(argument) ?? 200))
        case "type": for character in argument { key(String(character), code: 0, []) }
        case "key": press(argument)
        case "do": perform(argument)
        case "select": pane?.model.selection = Set(argument.split(separator: "|").map { PathTools.join(pane!.model.path, String($0)) }); pane?.selectionDidChange()
        case "click": click(NSPoint(x: numbers[0], y: numbers[1]), count: numbers.count > 2 ? Int(numbers[2]) : 1)
        case "shot": shoot(target, argument)
        case "preview":
            // L'app n'est pas active : on fait à la main ce que le panneau demande à la fenêtre active.
            guard let pane, let panel = QLPreviewPanel.shared() else { break }
            pane.beginPreviewPanelControl(panel)
            panel.reloadData()
            panel.orderFront(nil)
            print("aperçu:", (0..<pane.numberOfPreviewItems(in: panel)).map { pane.previewPanel(panel, previewItemAt: $0)?.previewItemURL?.lastPathComponent ?? "rien" })
            try? await Task.sleep(for: .seconds(2))
            shoot(panel, argument)
            pane.endPreviewPanelControl(panel)
            panel.orderOut(nil)
        case "front":
            previous = NSWorkspace.shared.frontmostApplication
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            window?.window?.makeKeyAndOrderFront(nil)
        case "back":
            previous?.activate()
            NSApp.setActivationPolicy(.accessory)
        case "active": print("active:", NSApp.isActive, "| fenêtre clé:", NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "aucune", "| réponse:", NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "aucune")
        case "realkey":
            // Par le vrai chemin : menu principal d'abord, puis la fenêtre active.
            isReal = true
            press(argument)
            isReal = false
        case "shotall": shootAll(argument)
        case "ax":
            // Ce que VoiceOver rencontre : les éléments actionnables sans nom sont des défauts.
            var named = 0, mute: [String] = []
            func visit(_ element: Any, _ depth: Int) {
                guard depth < 40, let node = element as? any NSAccessibilityProtocol else { return }
                let role = node.accessibilityRole()
                if let role, [.button, .popUpButton, .radioButton, .textField, .menuButton, .checkBox].contains(role) {
                    let name = [node.accessibilityLabel(), node.accessibilityTitle(), node.accessibilityValue() as? String, node.accessibilityPlaceholderValue()].compactMap { $0 }.first { !$0.isEmpty }
                    if name == nil { mute.append("\(role.rawValue) \(type(of: element)) \(node.accessibilityFrame().size)") } else { named += 1 }
                    if argument == "tout" { print("  ", role.rawValue, "|", name ?? "—") }
                }
                (node.accessibilityChildren() ?? []).forEach { visit($0, depth + 1) }
            }
            if let target { visit(target, 0) }
            print("accessibilité : \(named) éléments nommés, \(mute.count) sans nom", mute.isEmpty ? "" : "\n  " + Set(mute).sorted().joined(separator: "\n  "))
        case "livetrash": OperationCenter.shared.environment = .live
        case "scope": pane?.pillDidChangeScope(PaneModel.Scope(rawValue: Int(argument) ?? 0) ?? .here)
        case "hw":
            // Comme une vraie touche : code matériel, puis traduction par le clavier de l'utilisateur.
            var parts = argument.split(separator: "+").map(String.init)
            guard let code = CGKeyCode(parts.removeLast()), let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { break }
            let flags: [String: CGEventFlags] = ["cmd": .maskCommand, "shift": .maskShift, "alt": .maskAlternate, "ctrl": .maskControl]
            event.flags = CGEventFlags(parts.compactMap { flags[$0] })
            guard let key = NSEvent(cgEvent: event) else { break }
            print("touche", argument, "=", key.charactersIgnoringModifiers?.debugDescription ?? "?", terminator: " ")
            if NSApp.keyWindow?.performKeyEquivalent(with: key) == true { print("→ fenêtre") }
            else if NSApp.mainMenu?.performKeyEquivalent(with: key) == true { print("→ menu") }
            else { print("→ personne") }
        case "menukey":
            // Qui prendrait ce raccourci, et la commande est-elle active ?
            guard let menu = NSApp.mainMenu else { break }
            for item in menu.items.flatMap({ $0.submenu?.items ?? [] }) where item.keyEquivalent == argument {
                item.menu?.update()
                let target = item.action.flatMap { NSApp.target(forAction: $0, to: item.target, from: item) }
                print("menukey:", item.title, "| modificateurs", item.keyEquivalentModifierMask.rawValue >> 17, "| actif", item.isEnabled, "| cible", target.map { String(describing: type(of: $0)) } ?? "aucune")
            }
        case "drop":
            // « drop source|source > destination [copy|move|link] » : un glisser simulé, décision puis exécution.
            let parts = argument.components(separatedBy: " > ")
            let masks: [String: NSDragOperation] = ["copy": .copy, "move": .move, "link": .link]
            let tail = parts[1].split(separator: "|").map(String.init)
            let drag = FakeDrag(parts[0].split(separator: "|").map(String.init), tail.count > 1 ? masks[tail[1]]! : [.copy, .move, .link, .generic], window?.window)
            let names: [UInt: String] = [0: "refusé", 1: "copier", 2: "alias", 4: "générique", 16: "déplacer"]
            let operation = DropLogic.operation(for: drag, into: tail[0])
            print("glisser vers", PathTools.name(of: tail[0]), ":", names[operation.rawValue] ?? "\(operation.rawValue)")
            if operation != [] {
                DropLogic.perform(drag, into: tail[0]) { print("  arrivé :", $0.map(PathTools.name(of:)).sorted()) }
                try? await Task.sleep(for: .milliseconds(400))
            }
        case "menu": if let pane { list(pane.contextMenu(onBackground: argument == "fond"), 0) }
        case "bar": NSApp.mainMenu.map { list($0, 0) }
        case "notice": print("message:", OperationCenter.shared.notice.map { "\($0.text) [\($0.tone)] annulable=\($0.canUndo)" } ?? "aucun", "| en cours:", OperationCenter.shared.running.count, "| feuille:", window?.window?.attachedSheet != nil)
        case "ls": print(((try? FileManager.default.subpathsOfDirectory(atPath: argument)) ?? []).sorted().joined(separator: "\n"))
        case "sort": if let key = SortKey(rawValue: argument) { pane?.model.setSort(key) }
        case "settings":
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.orderBack(nil)
            try? await Task.sleep(for: .milliseconds(600))
            shoot(window, argument)
            window.close()
        case "tree": if let view = window?.workspace.view { tree(view, 0, Int(argument) ?? 4) }
        case "alltree": if let view = window?.window?.contentView { tree(view, 0, Int(argument) ?? 4) }
        case "dump": dump()
        case "scroll":
            // « scroll 60 90 » : 90 images à 60 points par image, comme un geste rapide.
            guard let clip = scrollView(pane?.content?.view)?.contentView else { break }
            for _ in 0..<Int(numbers[1]) {
                clip.scroll(to: NSPoint(x: 0, y: min(clip.documentRect.height - clip.bounds.height, clip.bounds.minY + numbers[0])))
                (clip.superview as? NSScrollView)?.reflectScrolledClipView(clip)
                try? await Task.sleep(for: .microseconds(8300))
            }
        case "count": print("lignes:", pane?.model.rows.count ?? 0, "| état:", pane.map { "\($0.model.state)" } ?? "?")
        case "stall": argument == "start" ? Stall.start() : Stall.stop(argument)
        case "say": print(argument)
        case "notch": notch(argument)
        case "mapmove", "mapclick": mapEvent(command == "mapclick", numbers)
        case "scan": DiskScanStore.shared.start()
        case "meteo": NotchController.showSampleWeather(Forecast(temperature: 7, minimum: 3, maximum: 10, code: 61))
        case "focus": print("focus:", target?.firstResponder.map { String(describing: type(of: $0)) } ?? "aucun")
        default: print("commande inconnue :", command)
        }
        fflush(stdout)
    }

    private static var pane: PaneController? { window?.workspace.activePane }

    /// Fenêtre au premier plan de l'app : palette ou feuille si elle est ouverte, sinon la principale.
    private static var target: NSWindow? {
        guard let main = window?.window else { return nil }
        return main.attachedSheet ?? main.childWindows?.last { $0.isVisible && $0.canBecomeKey } ?? main
    }

    private static var previous: NSRunningApplication?
    private static var isReal = false

    private static func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags) {
        guard let window = isReal ? NSApp.keyWindow ?? target : target, let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) else { return }
        if isReal {
            // Une touche fabriquée n'a pas de code matériel cohérent avec le clavier : le menu
            // est interrogé directement, comme AppKit le fait avant la fenêtre.
            if modifiers.contains(.command) || modifiers.contains(.control) {
                if window.performKeyEquivalent(with: event) { return print("  traité par la fenêtre") }
                if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return print("  traité par le menu") }
                print("  personne n'a pris", characters.debugDescription)
            }
            return NSApp.sendEvent(event)
        }
        if modifiers.contains(.command), window.performKeyEquivalent(with: event) { return }
        window.sendEvent(event)
    }

    private static func press(_ name: String) {
        var parts = name.split(separator: "+").map(String.init)
        let last = parts.removeLast()
        var modifiers: NSEvent.ModifierFlags = []
        for part in parts {
            switch part {
            case "cmd": modifiers.insert(.command)
            case "shift": modifiers.insert(.shift)
            case "alt": modifiers.insert(.option)
            case "ctrl": modifiers.insert(.control)
            default: break
            }
        }
        let special: [String: (NSEvent.SpecialKey, UInt16)] = [
            "up": (.upArrow, 126), "down": (.downArrow, 125), "left": (.leftArrow, 123), "right": (.rightArrow, 124),
            "home": (.home, 115), "end": (.end, 119), "pageup": (.pageUp, 116), "pagedown": (.pageDown, 121),
        ]
        if let (key, code) = special[last] { return self.key(String(Character(key.unicodeScalar)), code: code, modifiers.union([.function, .numericPad])) }
        let plain: [String: (String, UInt16)] = ["return": ("\r", 36), "esc": ("\u{1B}", 53), "tab": ("\t", 48), "space": (" ", 49), "delete": ("\u{7F}", 51)]
        let (characters, code) = plain[last] ?? (last, 0)
        key(characters, code: code, modifiers)
    }

    /// Le pointeur entre dans la zone de l'encoche, ou en sort : l'événement que la zone de suivi recevrait.
    private static func notch(_ argument: String) {
        guard let panel = NSApp.windows.compactMap({ $0 as? NotchPanel }).first, let surface = panel.contentView else {
            return print("pas de zone d'encoche")
        }
        let leaving = argument == "leave"
        guard let event = NSEvent.enterExitEvent(
            with: leaving ? .mouseExited : .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ) else { return print("événement impossible") }
        if leaving { surface.mouseExited(with: event) } else { surface.mouseEntered(with: event) }
        print("zone:", panel.frame, "| zones de suivi:", surface.trackingAreas.map { "\($0.rect) \($0.options.rawValue)" })
    }

    /// Pointeur ou clic sur la carte du disque, en coordonnées de la carte.
    private static func mapEvent(_ isClick: Bool, _ numbers: [Double]) {
        guard numbers.count >= 2, let root = DiskMapController.shared.window?.contentView else { return print("pas de carte") }
        func find(_ view: NSView) -> TreemapView? {
            if let map = view as? TreemapView { return map }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let map = find(root), let window = map.window else { return print("carte introuvable") }
        let location = map.convert(NSPoint(x: numbers[0], y: numbers[1]), to: nil)
        let timestamp = ProcessInfo.processInfo.systemUptime
        if isClick {
            guard let event = NSEvent.mouseEvent(
                with: .leftMouseDown, location: location, modifierFlags: [], timestamp: timestamp,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: numbers.count > 2 ? Int(numbers[2]) : 1, pressure: 1
            ) else { return }
            map.mouseDown(with: event)
        } else {
            guard let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: location, modifierFlags: [], timestamp: timestamp,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ) else { return }
            map.mouseMoved(with: event)
        }
        print("carte:", map.frame, "| fenêtre:", window.title)
    }

    private static func perform(_ name: String) {
        let action = Selector(name)
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
        if let responder = target?.firstResponder, responder.tryToPerform(action, with: item) { return }
        if let target = window?.supplementalTarget(forAction: action, sender: nil) as? NSObject { target.perform(action, with: item); return }
        print("personne ne répond à", name)
    }

    /// Coordonnées depuis le coin haut gauche de la fenêtre.
    private static func click(_ point: NSPoint, count: Int) {
        guard let window = target, let content = window.contentView else { return }
        let location = NSPoint(x: point.x, y: content.frame.height - point.y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1
            ) else { continue }
            // Le suivi de la souris attend le relâchement : on le dépose d'avance dans la file.
            if type == .leftMouseDown, let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 0
            ) {
                NSApp.postEvent(up, atStart: false)
                window.sendEvent(event)
            }
        }
    }

    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    static func shoot(_ window: NSWindow?, _ name: String) {
        guard let window, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        window.displayIfNeeded()
        CATransaction.flush()
        let capture = unsafeBitCast(symbol, to: Capture.self)
        guard let image = capture(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue() else { return print("photo impossible") }
        let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try? data?.write(to: URL(filePath: output).appending(path: name + ".png"))
    }

    /// Toutes les fenêtres de Fold ensemble, et elles seules : le verre se voit sur son vrai fond.
    private static func shootAll(_ name: String) {
        typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return }
        let ordered = (NSWindow.windowNumbers(options: []) ?? []).map(\.intValue).filter { NSApp.window(withWindowNumber: $0)?.isVisible == true }
        var numbers = ordered.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let array = CFArrayCreate(nil, &numbers, numbers.count, nil)!
        guard let image = unsafeBitCast(symbol, to: Capture.self)(.null, array, 1 << 0)?.takeRetainedValue() else { return print("photo impossible") }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: output).appending(path: name + ".png"))
    }

    private static func tree(_ view: NSView, _ depth: Int, _ limit: Int) {
        guard depth <= limit else { return }
        print(String(repeating: "  ", count: depth) + "\(type(of: view)) \(view.frame) caché=\(view.isHidden) alpha=\(view.alphaValue) couche=\(view.layer?.opacity ?? -1)/\(view.layer?.frame ?? .zero)")
        view.subviews.forEach { tree($0, depth + 1, limit) }
    }

    private final class FakeDrag: NSObject, NSDraggingInfo {
        private static var counter = 0
        let draggingDestinationWindow: NSWindow?
        let draggingSourceOperationMask: NSDragOperation
        let draggingPasteboard: NSPasteboard
        let draggingSequenceNumber: Int
        let draggingLocation = NSPoint.zero
        let draggedImageLocation = NSPoint.zero
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingFormation = NSDraggingFormation.default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        init(_ paths: [String], _ mask: NSDragOperation, _ window: NSWindow?) {
            Self.counter += 1
            draggingSequenceNumber = 100_000 + Self.counter
            draggingSourceOperationMask = mask
            draggingDestinationWindow = window
            draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("fr.fold.essais.glisser"))
            draggingPasteboard.clearContents()
            draggingPasteboard.writeObjects(paths.map { URL(filePath: $0) as NSURL })
        }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        func resetSpringLoading() {}
    }

    /// Mesure le temps que met le fil principal à répondre : ce que l'on ressent comme une saccade.
    private enum Stall {
        private static var timer: DispatchSourceTimer?
        private static var delays: [Double] = []

        static func start() {
            delays = []
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
            timer.schedule(deadline: .now(), repeating: .milliseconds(4))
            timer.setEventHandler { @Sendable in
                let sent = DispatchTime.now().uptimeNanoseconds
                DispatchQueue.main.async { delays.append(Double(DispatchTime.now().uptimeNanoseconds - sent) / 1e6) }
            }
            timer.resume()
            self.timer = timer
        }

        static func stop(_ name: String) {
            timer?.cancel()
            let sorted = delays.sorted()
            guard !sorted.isEmpty else { return }
            let late = sorted.count { $0 > 16.7 }
            print(String(format: "%@ : médiane %.1f ms, 99 %% %.1f ms, pire %.0f ms, mesures au-delà d'une image %d/%d", name, sorted[sorted.count / 2], sorted[sorted.count * 99 / 100], sorted.last!, late, sorted.count))
        }
    }

    private static func list(_ menu: NSMenu, _ depth: Int) {
        menu.update()
        for item in menu.items where !item.isSeparatorItem {
            let mark = item.state == .on ? "✓" : " "
            print(String(repeating: "    ", count: depth) + "\(mark) \(item.isEnabled || item.hasSubmenu ? "" : "(grisé) ")\(item.title)  \(item.keyEquivalent.isEmpty ? "" : "\(item.keyEquivalentModifierMask.rawValue >> 17):\(item.keyEquivalent)")")
            if let submenu = item.submenu { list(submenu, depth + 1) }
        }
    }

    private static func scrollView(_ view: NSView?) -> NSScrollView? {
        (view as? NSScrollView) ?? view?.subviews.lazy.compactMap { scrollView($0) }.first
    }

    private static func dump() {
        guard let model = pane?.model else { return }
        print("dossier:", model.path, "| état:", model.state, "| lignes:", model.rows.count, "| sélection:", model.selection.map(PathTools.name(of:)).sorted())
        for row in model.rows.prefix(40) { print(String(repeating: "  ", count: row.depth) + "- " + row.item.name) }
    }
}
#endif
