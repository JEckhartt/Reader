import SwiftUI
import UIKit

enum ReaderTheme: String, CaseIterable, Codable, Identifiable {
    case paper, sepia, sage, dusk, night
    var id: String { rawValue }

    var name: String {
        switch self {
        case .paper: return "Paper"
        case .sepia: return "Sepia"
        case .sage: return "Sage"
        case .dusk: return "Dusk"
        case .night: return "Night"
        }
    }

    var bgHex: UInt32 {
        switch self {
        case .paper: return 0xFBF8F2
        case .sepia: return 0xF1E5CF
        case .sage: return 0xE5EBE0
        case .dusk: return 0x2A2724
        case .night: return 0x000000
        }
    }

    var fgHex: UInt32 {
        switch self {
        case .paper: return 0x2B2622
        case .sepia: return 0x46372A
        case .sage: return 0x2D392C
        case .dusk: return 0xE3DACE
        case .night: return 0xB8B1A7
        }
    }

    var secondaryHex: UInt32 {
        switch self {
        case .paper: return 0x9A9086
        case .sepia: return 0x9A8264
        case .sage: return 0x7C8978
        case .dusk: return 0x8E857B
        case .night: return 0x6B655F
        }
    }

    var accentHex: UInt32 {
        switch self {
        case .paper: return 0xB9623F
        case .sepia: return 0xA0522D
        case .sage: return 0x5B7B54
        case .dusk: return 0xE38B67
        case .night: return 0xC77B5A
        }
    }

    var isDark: Bool { self == .dusk || self == .night }
    var background: Color { Color(hex: bgHex) }
    var foreground: Color { Color(hex: fgHex) }
    var secondary: Color { Color(hex: secondaryHex) }
    var accent: Color { Color(hex: accentHex) }
    var colorScheme: ColorScheme { isDark ? .dark : .light }

    static func css(_ hex: UInt32) -> String { String(format: "#%06X", hex) }
}

enum ReaderFont: String, CaseIterable, Codable, Identifiable {
    case original, newYork, charter, iowan, georgia, palatino, avenir, system
    var id: String { rawValue }

    var name: String {
        switch self {
        case .original: return "Original"
        case .newYork: return "New York"
        case .charter: return "Charter"
        case .iowan: return "Iowan"
        case .georgia: return "Georgia"
        case .palatino: return "Palatino"
        case .avenir: return "Avenir Next"
        case .system: return "San Francisco"
        }
    }

    var cssFamily: String? {
        switch self {
        case .original: return nil
        case .newYork: return "ui-serif, 'New York', Georgia, serif"
        case .charter: return "Charter, 'Bitstream Charter', Georgia, serif"
        case .iowan: return "'Iowan Old Style', Georgia, serif"
        case .georgia: return "Georgia, serif"
        case .palatino: return "Palatino, 'Palatino Linotype', serif"
        case .avenir: return "'Avenir Next', Avenir, sans-serif"
        case .system: return "-apple-system, system-ui, sans-serif"
        }
    }

    func preview(_ size: CGFloat) -> Font {
        switch self {
        case .original, .newYork: return .system(size: size, design: .serif)
        case .charter: return .custom("Charter-Roman", size: size)
        case .iowan: return .custom("IowanOldStyle-Roman", size: size)
        case .georgia: return .custom("Georgia", size: size)
        case .palatino: return .custom("Palatino-Roman", size: size)
        case .avenir: return .custom("AvenirNext-Regular", size: size)
        case .system: return .system(size: size)
        }
    }
}

struct ReaderPrefs: Codable, Equatable {
    var theme: ReaderTheme = .paper
    var font: ReaderFont = .newYork
    var fontSize: Double = 19
    var lineHeight: Double = 1.6
    var margin: Double = 26
    var justify: Bool = true
    var hyphenate: Bool = true
    var paginated: Bool = true
    var pageAnimation: Bool = true
    var boldText: Bool = false
    var tapLeftGoesBack: Bool = true
    var keepAwake: Bool = true
    var invertPDFInDark: Bool = true

    func css() -> String {
        let t = theme
        let fg = ReaderTheme.css(t.fgHex)
        let accent = ReaderTheme.css(t.accentHex)
        let a: Double = t.isDark ? 0.34 : 0.42
        let family = font.cssFamily.map { "font-family: \($0) !important;" } ?? ""
        let familyInherit = font.cssFamily == nil ? "" : """
        body p, body div, body span, body li, body blockquote, body td, body th, body dd, body dt, body em, body i, body strong, body b, body h1, body h2, body h3, body h4, body h5, body h6, body section, body article { font-family: inherit !important; }
        """
        return """
        html { -webkit-text-size-adjust: 100% !important; text-size-adjust: 100% !important; background: transparent !important; color-scheme: \(t.isDark ? "dark" : "light"); }
        body { background: transparent !important; color: \(fg) !important; font-size: \(Int(fontSize))px !important; line-height: \(lineHeight) !important; text-align: \(justify ? "justify" : "start") !important; -webkit-hyphens: \(hyphenate ? "auto" : "manual") !important; hyphens: \(hyphenate ? "auto" : "manual") !important; overflow-wrap: break-word; -webkit-font-smoothing: antialiased; \(family) \(boldText ? "font-weight: 600 !important;" : "") }
        body *:not(mark):not(a) { color: inherit !important; background-color: transparent !important; }
        p, li, blockquote, dd, dt { line-height: inherit !important; }
        \(familyInherit)
        a, a * { color: \(accent) !important; text-decoration: none !important; }
        img { max-width: 100% !important; height: auto; }
        pre, code { white-space: pre-wrap !important; }
        table { max-width: 100% !important; }
        ::selection { background: \(accent)55; }
        mark.hl, mark.hl-flash { color: inherit !important; border-radius: 3px; -webkit-box-decoration-break: clone; box-decoration-break: clone; }
        mark.hl-yellow { background: rgba(245, 200, 76, \(a)) !important; }
        mark.hl-green { background: rgba(140, 192, 132, \(a)) !important; }
        mark.hl-blue { background: rgba(127, 174, 224, \(a)) !important; }
        mark.hl-pink { background: rgba(238, 143, 168, \(a)) !important; }
        mark.hl-underline { background: transparent !important; border-bottom: 2px solid \(accent); border-radius: 0; }
        mark.has-note { text-decoration: underline dotted \(accent) !important; text-underline-offset: 3px; }
        mark.hl-flash { background: rgba(255, 149, 0, 0.45) !important; }
        """
    }
}

@MainActor
final class ReaderSettings: ObservableObject {
    static let shared = ReaderSettings()
    private static let key = "readerPrefs.v1"

    @Published var prefs: ReaderPrefs {
        didSet {
            if let data = try? JSONEncoder().encode(prefs) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let p = try? JSONDecoder().decode(ReaderPrefs.self, from: data) {
            prefs = p
        } else {
            prefs = ReaderPrefs()
        }
    }

    static var secondsPerPage: Double {
        get {
            let v = UserDefaults.standard.double(forKey: "secondsPerPage")
            return v > 0 ? v : 45
        }
        set { UserDefaults.standard.set(newValue, forKey: "secondsPerPage") }
    }
}
