import SwiftUI
import OrizuruCore

extension Color {
    static let canvas = Color(light: 0xF2F2F4, dark: 0x0E0E10)
    static let panel = Color(light: 0xFFFFFF, dark: 0x161619)
    static let raised = Color(light: 0xFFFFFF, dark: 0x232327)
    static let ink = Color(light: 0x1B1B1F, dark: 0xEEEEF1)
    static let ink2 = Color(light: 0x5E5E68, dark: 0xA3A3AD)
    static let ink3 = Color(light: 0x777782, dark: 0x82828D)
    static let accent = Color(light: 0x1D5FC4, dark: 0x7DB4FF)
    static let coral = Color(light: 0xCF4A26, dark: 0xF5865F)
    static let ochre = Color(light: 0xA96F0C, dark: 0xEBB452)
    static let leaf = Color(light: 0x24814A, dark: 0x62C98B)
    /// The off-white used for words on the painted sky.
    static let paper = Color(light: 0xF6F4EE, dark: 0xF6F4EE)

    static let line = Color.primary.opacity(0.08)
    static let hover = Color.primary.opacity(0.045)
    static let picked = Color.primary.opacity(0.075)

    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        })
    }
}

extension Font {
    /// Figtree, for titles, notes and the few big words. Everything else is the system face.
    static func brand(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> Font {
        Font(NSFont.brand(size, weight))
    }
}

extension NSFont {
    static func brand(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let traits = [NSFontDescriptor.TraitKey.weight: weight]
        let descriptor = NSFontDescriptor(fontAttributes: [.family: "Figtree", .traits: traits])
        return NSFont(descriptor: descriptor, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }
}

enum Wording {
    static func count(_ n: Int, _ noun: String, _ plural: String? = nil) -> String { "\(n.formatted()) \(n == 1 ? noun : plural ?? noun + "s")" }

    /// How long ago, in steps that make sensible headings.
    static func moment(_ ms: Int64) -> String {
        let (date, calendar) = (Date(ms: ms), Calendar.current)
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDate(date, equalTo: .now, toGranularity: .weekOfYear) { return "This week" }
        if calendar.isDate(date, equalTo: .now, toGranularity: .month) { return "This month" }
        return calendar.isDate(date, equalTo: .now, toGranularity: .year) ? date.formatted(.dateTime.month(.wide)) : date.formatted(.dateTime.month(.wide).year())
    }
}

extension Ink {
    var color: Color {
        switch self {
        case .yellow: Color(light: 0xF2C230, dark: 0xF2C230)
        case .green: Color(light: 0x63B96B, dark: 0x63B96B)
        case .blue: Color(light: 0x55A6E8, dark: 0x55A6E8)
        case .pink: Color(light: 0xF0788C, dark: 0xF0788C)
        case .purple: Color(light: 0xA585E6, dark: 0xA585E6)
        }
    }
}

// MARK: Controls

struct Pill: ButtonStyle {
    enum Kind { case primary, plain, onSky }
    var kind = Kind.plain
    var height: CGFloat = 28
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .font(.system(size: height > 34 ? 14 : 13, weight: .medium))
                .foregroundStyle(kind == .primary ? Color.panel : kind == .onSky ? Color(light: 0x143A75, dark: 0x143A75) : .ink)
                .padding(.horizontal, height * 0.46)
                .frame(height: height)
                .background(kind == .primary ? Color.ink.opacity(hovering ? 0.86 : 1) : kind == .onSky ? .paper.opacity(hovering ? 1 : 0.94) : hovering ? .picked : .hover, in: .capsule)
                .contentShape(.capsule)
                .opacity(enabled ? 1 : 0.35)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

/// Words that do something.
struct TextPress: ButtonStyle {
    var color = Color.accent

    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label.font(.system(size: 12.5, weight: .medium)).foregroundStyle(hovering && color == .ink3 ? Color.ink : color)
                .underline(hovering && color != .ink3).opacity(configuration.isPressed ? 0.6 : 1).contentShape(.rect)
        }
    }
}

/// A bare icon that shows its shape on hover.
struct IconPress: ButtonStyle {
    var size: CGFloat = 28
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label.labelStyle(.iconOnly)
                .font(.system(size: size * 0.48, weight: .medium)).foregroundStyle(hovering ? Color.ink : .ink2)
                .frame(width: size, height: size)
                .background(configuration.isPressed ? Color.picked : hovering ? .hover : .clear, in: .rect(cornerRadius: size * 0.25))
                .contentShape(.rect).opacity(enabled ? 1 : 0.35)
        }
    }
}

extension View {
    /// Like a tap, but it also counts on the click that brings the window forward, which macOS otherwise keeps to itself.
    /// Links and buttons inside still win.
    func onPress(_ action: @escaping () -> Void) -> some View {
        gesture(DragGesture(minimumDistance: 0).onEnded { if hypot($0.translation.width, $0.translation.height) < 5 { action() } }).allowsWindowActivationEvents(true)
    }

    /// Gives a text field the keyboard. SwiftUI forgets about it when the field isn't there yet, which depends on how
    /// quick the Mac is, so this asks until it's true.
    func takesKeyboard(_ focus: FocusState<Bool>.Binding, each time: Int = 0) -> some View {
        task(id: time) {
            guard !focus.wrappedValue else { return }
            let before = NSApp.keyWindow?.fieldWithKeyboard
            for _ in 0..<40 {
                focus.wrappedValue = true
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
                // Notes are no field. They can get the keyboard in between, when nothing else has it.
                if let window = NSApp.keyWindow, (window.firstResponder as? NSText)?.isFieldEditor == true, window.fieldWithKeyboard !== before { return }
                focus.wrappedValue = false
                await Task.yield()
            }
        }
    }

    /// Clicking the empty space around a text stops editing it.
    func clickAwayToFinish() -> some View {
        contentShape(.rect).onPress { NSApp.windows.first { $0.firstResponder is NSTextView }?.makeFirstResponder(nil) }
    }
}

extension NSWindow {
    /// The text that's being edited. All fields in a window share one editor, which works for one of them at a time.
    var fieldWithKeyboard: NSObject? {
        guard let text = firstResponder as? NSText else { return nil }
        return text.isFieldEditor ? text.delegate as? NSObject ?? text : text
    }
}

struct Hover<Content: View>: View {
    @ViewBuilder var content: (Bool) -> Content
    @State private var hovering = false
    var body: some View { content(hovering).onHover { hovering = $0 } }
}

struct Segments<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, name in
                Button { withAnimation(.snappy(duration: 0.2)) { selection = value } } label: {
                    Hover { Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(selection == value || $0 ? Color.ink : .ink2).padding(.horizontal, 12).frame(height: 24).contentShape(.capsule) }
                        .background { if selection == value { Capsule().fill(Color(light: 0xFFFFFF, dark: 0x3C3C43)).shadow(color: .black.opacity(0.12), radius: 2, y: 1).matchedGeometryEffect(id: 0, in: space) } }
                }
                .buttonStyle(.plain).accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(2).background(Color.picked, in: .capsule)
    }
}

struct Keys: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 11, weight: .medium)).opacity(0.55) }
}

/// How far you are with a paper: dashed when unread, filling up while reading, ticked when done.
struct Mark: View {
    let stage: Stage
    var progress = 0.0
    var size: CGFloat = 14

    init(_ paper: Paper) { (stage, progress) = (paper.stage, paper.progress) }
    init(stage: Stage, progress: Double = 0.5) { (self.stage, self.progress) = (stage, progress) }

    var body: some View {
        ZStack {
            switch stage {
            case .unread: Circle().strokeBorder(Color.ink3, style: StrokeStyle(lineWidth: 1.5, dash: [2.2, 2]))
            case .reading:
                Circle().strokeBorder(Color.ochre, lineWidth: 1.5)
                Wedge(fraction: progress).fill(Color.ochre).padding(3)
            case .read:
                Circle().fill(Color.accent)
                Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .heavy)).foregroundStyle(Color.panel)
            }
        }
        .frame(width: size, height: size).help(stage.name).accessibilityLabel(stage.name)
    }

    private struct Wedge: Shape {
        var fraction: Double
        func path(in rect: CGRect) -> Path {
            var path = Path()
            let center = CGPoint(x: rect.midX, y: rect.midY)
            path.move(to: center)
            path.addArc(center: center, radius: rect.width / 2, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * max(0.06, fraction)), clockwise: false)
            path.closeSubpath()
            return path
        }
    }
}

/// The painted sky, with something else going on for each moment.
struct Sky: View {
    enum Scene: String {
        case welcome, reading, waiting, done
        /// How much of a picture's width is painted. Left of that there's only more sky, for wide windows.
        var painted: CGFloat { self == .welcome ? 1 : 0.5 }
    }
    let scene: Scene
    private static let pictures = NSCache<NSString, NSImage>()

    private var picture: NSImage? {
        if let known = Self.pictures.object(forKey: scene.rawValue as NSString) { return known }
        guard let url = Bundle.main.url(forResource: scene.rawValue, withExtension: "jpg"), let image = NSImage(contentsOf: url) else { return nil }
        Self.pictures.setObject(image, forKey: scene.rawValue as NSString)
        return image
    }

    var body: some View {
        GeometryReader { box in
            if let picture {
                let scale = max(box.size.height / picture.size.height, box.size.width / picture.size.width), width = picture.size.width * scale
                // In a narrow window the right side goes rather than the left, where the words are.
                Image(nsImage: picture).resizable().frame(width: width, height: picture.size.height * scale)
                    .frame(width: max(box.size.width, width * scene.painted), alignment: scene == .welcome ? .center : .trailing)
                    .frame(width: box.size.width, height: box.size.height, alignment: scene == .welcome ? .center : .leading).clipped()
            } else {
                Color(light: 0x1F5FA8, dark: 0x1F5FA8)
            }
        }
        // Clipping hides what sticks out, but it would still catch clicks meant for the sidebar.
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Lets the desktop glow through the sidebar, as native Mac sidebars do.
struct Vibrancy: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        (view.material, view.blendingMode, view.state) = (.sidebar, .behindWindow, .followsWindowActiveState)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct FloatingPanel: ViewModifier {
    var radius: CGFloat = 16
    func body(content: Content) -> some View {
        content
            // Not glass: that picks light or dark by what's behind it, and flips when a card passes underneath.
            .background(Color.raised.opacity(0.84), in: .rect(cornerRadius: radius))
            .background { RoundedRectangle(cornerRadius: radius).fill(.regularMaterial) }
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Color.line) }
            .shadow(color: .black.opacity(0.18), radius: 32, y: 14)
    }
}

extension AttributedString {
    /// From the few tags citations use.
    init(citation html: String, size: CGFloat) {
        var out = AttributedString()
        var open: [String] = []
        for part in html.matches(of: /<(\/?)([a-z]+)([^>]*)>|[^<]+|</) {
            guard let tag = part.output.2 else {
                var run = AttributedString(String(part.0).replacing("&#38;", with: "&").replacing("&amp;", with: "&").replacing("&#60;", with: "<").replacing("&lt;", with: "<").replacing("&#62;", with: ">").replacing("&gt;", with: ">"))
                var font = Font.system(size: open.contains("sup") || open.contains("sub") ? size * 0.75 : size)
                if open.contains("i") { font = font.italic() }
                if open.contains("b") { font = font.bold() }
                if open.contains("caps") { font = font.smallCaps() }
                run.font = font
                if open.contains("sup") { run.baselineOffset = size * 0.35 }
                out += run
                continue
            }
            if part.output.1 == "/" { _ = open.popLast() } else { open.append(part.output.3?.contains("small-caps") == true ? "caps" : String(tag)) }
        }
        self = out
    }
}
