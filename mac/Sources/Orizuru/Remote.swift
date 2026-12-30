#if REMOTE
import AppKit
import ApplicationServices
import OrizuruCore
import PDFKit

/// Lets the UI tests use this app. It's only in builds made for them, and listens to a socket they name. Clicks and keys go
/// into the app's own queue, so they take the same path as yours without taking your mouse, keyboard or screen.
@MainActor
enum Remote {
    struct Order: Decodable, Sendable {
        enum Act: String, Decodable { case look, front, focus, size, press, type, key, menu, bring, words, export, picture, quit }
        var act: Act
        var text: String?
        var number: Int?
        /// From the top left of the window.
        var x, y, toX, toY: Double?
    }
    struct Element: Encodable, Sendable { var window: Int; var role, label: String; var value: String?; var enabled: Bool; var x, y, width, height: Double }
    struct Reply: Encodable, Sendable { var problem: String?; var text: String?; var elements: [Element]? }

    private static var awake: Any?
    private static var clicks = 1000
    private static weak var pressed: NSWindow?
    private static let probe = 77
    private static var probes: [CGPoint] = []

    static func start(_ model: AppModel) {
        guard awake == nil, let path = ProcessInfo.processInfo.environment["ORIZURU_REMOTE"] else { return }
        // Behind other windows it would doze off, and events would wait for the next one.
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Being tested")
        Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated { if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) } }
        }
        // Menus, text fields and buttons care about being in front, which would take your screen. So this only says it is.
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        for (type, name) in [(NSWindow.self, "isKeyWindow"), (NSWindow.self, "isMainWindow"), (NSApplication.self, "isActive")] as [(AnyClass, String)] { class_replaceMethod(type, NSSelectorFromString(name), imp_implementationWithBlock(yes), "B@:") }
        let key: @convention(block) (AnyObject) -> AnyObject? = { _ in MainActor.assumeIsolated { shown.first } }
        for name in ["keyWindow", "mainWindow"] { class_replaceMethod(NSApplication.self, NSSelectorFromString(name), imp_implementationWithBlock(key), "@@:") }
        NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            guard event.eventNumber == probe else { return event }
            MainActor.assumeIsolated { probes.append(event.locationInWindow) }
            return nil
        }
        do {
            try Wire.listen(at: path) { wire in
                while let message = wire.next() {
                    let done = DispatchSemaphore(value: 0)
                    nonisolated(unsafe) var reply = Reply()
                    switch Result(catching: { try JSONDecoder().decode(Order.self, from: message) }) {
                    case .failure(let error): reply.problem = "\(error)"
                    case .success(let order):
                        if order.act == .look { wake() }
                        Task { @MainActor in reply = await run(order, model); done.signal() }
                        done.wait()
                    }
                    if let data = try? JSONEncoder().encode(reply) { wire.send(data) }
                }
            }
        } catch { NSLog("The tests can't reach Orizuru: %@", "\(error)") }
    }

    // MARK: Looking

    /// SwiftUI only describes itself once somebody asks, which has to come from outside or at least from another thread.
    /// An app may ask about itself without your permission.
    private nonisolated static func wake() { var role: CFTypeRef?; AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXRoleAttribute as CFString, &role) }

    /// Everything in the windows, the way VoiceOver finds it.
    private static func look() -> [Element] {
        var found: [Element] = []
        for (i, window) in shown.enumerated() {
            let corner = CGPoint(x: window.frame.minX, y: window.frame.maxY)
            func walk(_ thing: AnyObject, _ depth: Int) {
                guard depth < 100 else { return }
                let box = thing.accessibilityFrame?() ?? .zero, value = thing.accessibilityValue?() as Any?
                let label = [thing.accessibilityLabel?(), thing.accessibilityTitle?(), thing.accessibilityPlaceholderValue?()].lazy.compactMap { $0 as String? }.first { !$0.isEmpty } ?? ""
                let role = (thing.accessibilityRole?() as NSAccessibility.Role?)?.rawValue ?? ""
                found.append(Element(window: i, role: String(role.dropFirst(2)), label: label, value: value as? String ?? (value as? NSNumber)?.stringValue, enabled: thing.isAccessibilityEnabled?() ?? true, x: box.minX - corner.x, y: corner.y - box.maxY, width: box.width, height: box.height))
                for child in (thing.accessibilityChildren?() as [Any]?) ?? [] { walk(child as AnyObject, depth + 1) }
            }
            walk(window, 0)
        }
        return found
    }

    // MARK: Doing

    /// From front to back.
    private static var shown: [NSWindow] { NSApp.orderedWindows.filter { $0.isVisible && $0.styleMask.contains(.titled) } }

    private static func run(_ order: Order, _ model: AppModel) async -> Reply {
        // Keys go where the last click went, as they would for you.
        if order.act == .press { pressed = shown.dropFirst(order.number ?? 0).first }
        guard let window = pressed.flatMap({ $0.isVisible ? $0 : nil }) ?? shown.first else { return Reply(problem: "There's no window.") }
        switch order.act {
        case .look: return Reply(elements: look())
        case .front:
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        // The field the keys go to, by its label or the words in it while it's empty.
        case .focus:
            let field = window.fieldWithKeyboard as AnyObject?, words = [field?.accessibilityLabel?(), field?.accessibilityPlaceholderValue?()].lazy.compactMap { $0 as String? }.first { !$0.isEmpty }
            return Reply(text: words ?? window.firstResponder.map { "\(type(of: $0))" } ?? "nothing")
        case .size: window.setContentSize(NSSize(width: order.x ?? 1180, height: order.y ?? 740))
        case .press:
            guard let x = order.x, let y = order.y else { return Reply(problem: "Where?") }
            guard await press(CGPoint(x: x, y: y), CGPoint(x: order.toX ?? x, y: order.toY ?? y), in: window) else { return Reply(problem: "Clicks don't arrive.") }
        case .type: for sign in order.text ?? "" { key(String(sign), 0, [], window) }
        case .key:
            var parts = (order.text ?? "").split(separator: "+").map(String.init)
            let name = parts.popLast() ?? "", codes: [String: (String, UInt16)] = ["Escape": ("\u{1b}", 53), "Return": ("\r", 36), "Delete": ("\u{7f}", 51), "Up": ("\u{F700}", 126), "Down": ("\u{F701}", 125)]
            let flags = parts.reduce(into: NSEvent.ModifierFlags()) { $0.insert(["Cmd": .command, "Shift": .shift, "Alt": .option][$1] ?? []) }
            let (text, code) = codes[name] ?? (name, 0)
            key(text, code, flags, window)
        case .menu:
            for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
                menu.update()
                guard let item = menu.items.first(where: { $0.title == order.text }) else { continue }
                guard item.isEnabled else { return Reply(problem: "“\(item.title)” is greyed out.") }
                menu.performActionForItem(at: menu.index(of: item))
                return Reply()
            }
            return Reply(problem: "There's no menu item “\(order.text ?? "")”.")
        case .bring: model.bringIn((order.text ?? "").split(separator: "\n").map { URL(filePath: String($0)) })
        case .words:
            guard let view = model.reader?.view, let found = view.document?.findString(order.text ?? "", withOptions: []).dropFirst(order.number ?? 0).first, let page = found.pages.first else { return Reply(problem: "The PDF doesn't say “\(order.text ?? "")”.") }
            view.go(to: found)
            try? await Task.sleep(for: .milliseconds(300))
            let box = view.convert(view.convert(found.bounds(for: page), from: page), to: nil), high = window.contentView?.superview?.bounds.height ?? 0
            return Reply(elements: [Element(window: 0, role: "Words", label: order.text ?? "", enabled: true, x: box.minX, y: high - box.maxY, width: box.width, height: box.height)])
        case .export:
            guard let folder = order.text.map({ URL(filePath: $0) }) else { return Reply(problem: "Where to?") }
            model.export(model.exports(model.currentPaper.map { [$0.id] } ?? []).map { ($0, folder.appending(path: $0.name)) })
        case .picture:
            guard let view = window.contentView?.superview, let place = order.text, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return Reply(problem: "No picture") }
            view.cacheDisplay(in: view.bounds, to: picture)
            try? picture.representation(using: .png, properties: [:])?.write(to: URL(filePath: place))
        case .quit: Task { NSApp.terminate(nil) }
        }
        // So what it caused has started by the time there's an answer.
        try? await Task.sleep(for: .milliseconds(80))
        return Reply()
    }

    private static func press(_ from: CGPoint, _ to: CGPoint, in window: NSWindow) async -> Bool {
        let high = window.contentView?.superview?.bounds.height ?? 0
        func post(_ type: NSEvent.EventType, _ point: CGPoint, _ number: Int) {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0)
            if let event { NSApp.postEvent(event, atStart: false) }
        }
        // On some displays events arrive elsewhere than they were sent, so two harmless ones show where this one has to go.
        probes = []
        for point in [CGPoint.zero, CGPoint(x: 100, y: 100)] { post(.mouseMoved, point, probe) }
        for _ in 0..<500 where probes.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        guard probes.count > 1, probes[0].x != probes[1].x, probes[0].y != probes[1].y else { return false }
        let (zero, hundred) = (probes[0], probes[1])
        func aimed(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - zero.x) * 100 / (hundred.x - zero.x), y: (high - point.y - zero.y) * 100 / (hundred.y - zero.y)) }
        clicks += 1
        // The window stays in the background, where a click would otherwise only bring it forward.
        let always: @convention(block) (AnyObject, AnyObject?) -> Bool = { _, _ in true }
        var view = window.contentView?.superview?.hitTest(CGPoint(x: from.x, y: high - from.y))
        while let here = view { class_replaceMethod(object_getClass(here), #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(always), "B@:@"); view = here.superview }
        post(.leftMouseDown, aimed(from), clicks)
        if from != to { for i in 1...6 { post(.leftMouseDragged, aimed(CGPoint(x: from.x + (to.x - from.x) * Double(i) / 6, y: from.y + (to.y - from.y) * Double(i) / 6)), clicks) } }
        try? await Task.sleep(for: .milliseconds(50))
        post(.leftMouseUp, aimed(to), clicks)
        try? await Task.sleep(for: .milliseconds(50))
        return true
    }

    private static func key(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags, _ window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            if let event { NSApp.postEvent(event, atStart: false) }
        }
    }
}
#endif
