import AppKit
import SwiftUI

/// Temas de cores prontos. Cada um muda três coisas, no modo claro e no escuro:
/// - a cor de destaque (links, tags, pontos das listas, barras das citações, tarefas feitas e os controles do app);
/// - o véu de cor sobre o vidro das bordas da janela;
/// - o papel atrás do texto da nota.
/// A escolha fica nos ajustes do app (`UserDefaults`, chave `tema`), nunca no vault.
nonisolated enum CortexTheme: String, CaseIterable, Identifiable, Sendable {
    case ceu, oceano, floresta, areia, aurora, grafite

    static let storageKey = "tema"
    static let fallback = CortexTheme.ceu

    var id: String { rawValue }

    /// O tema escolhido agora. Lido a cada uso: as cores dinâmicas do editor o consultam ao desenhar.
    static var current: CortexTheme {
        UserDefaults.standard.string(forKey: storageKey).flatMap(CortexTheme.init(rawValue:)) ?? fallback
    }

    var name: String {
        switch self {
        case .ceu: "Céu"
        case .oceano: "Oceano"
        case .floresta: "Floresta"
        case .areia: "Areia"
        case .aurora: "Aurora"
        case .grafite: "Grafite"
        }
    }

    var summary: String {
        switch self {
        case .ceu: "Azul e violeta, o padrão"
        case .oceano: "Verde-água e azul"
        case .floresta: "Verdes calmos"
        case .areia: "Papel creme e âmbar, tipo livro"
        case .aurora: "Rosa e lilás"
        case .grafite: "Neutro, sem cor nas bordas"
        }
    }

    // MARK: Cores

    private var accentRGB: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .ceu: (0.04, 0.47, 0.98)
        case .oceano: (0.0, 0.58, 0.66)
        case .floresta: (0.18, 0.58, 0.36)
        case .areia: (0.78, 0.46, 0.13)
        case .aurora: (0.80, 0.29, 0.62)
        case .grafite: (0.38, 0.45, 0.55)
        }
    }

    private func paperRGB(dark: Bool) -> (CGFloat, CGFloat, CGFloat) {
        switch (self, dark) {
        case (.ceu, false): (0.992, 0.988, 0.976)
        case (.ceu, true): (0.118, 0.118, 0.129)
        case (.oceano, false): (0.976, 0.988, 0.992)
        case (.oceano, true): (0.098, 0.122, 0.137)
        case (.floresta, false): (0.980, 0.988, 0.976)
        case (.floresta, true): (0.102, 0.125, 0.110)
        case (.areia, false): (0.984, 0.965, 0.922)
        case (.areia, true): (0.141, 0.125, 0.106)
        case (.aurora, false): (0.992, 0.976, 0.988)
        case (.aurora, true): (0.129, 0.110, 0.137)
        case (.grafite, false): (0.980, 0.980, 0.980)
        case (.grafite, true): (0.110, 0.110, 0.114)
        }
    }

    func accentColor(dark: Bool) -> NSColor {
        let (r, g, b) = accentRGB
        let base = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        // No escuro um pouco mais claro, para ler bem sobre o papel grafite.
        return dark ? base.blended(withFraction: 0.18, of: .white) ?? base : base
    }

    func paperColor(dark: Bool) -> NSColor {
        let (r, g, b) = paperRGB(dark: dark)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    /// Destaque que segue o modo claro/escuro de quem o desenha.
    var accent: NSColor {
        NSColor(name: nil) { self.accentColor(dark: $0.isDark) }
    }

    var paper: NSColor {
        NSColor(name: nil) { self.paperColor(dark: $0.isDark) }
    }

    /// As três cores do véu sobre o vidro (do canto de cima à esquerda ao de baixo à direita).
    var wash: [Color] {
        switch self {
        case .ceu: [.blue, .indigo, .purple]
        case .oceano: [.teal, .cyan, .blue]
        case .floresta: [.green, .mint, .teal]
        case .areia: [.orange, Color(red: 0.80, green: 0.62, blue: 0.32), Color(red: 0.70, green: 0.40, blue: 0.22)]
        case .aurora: [.pink, .purple, .indigo]
        case .grafite: [.gray, .gray, .gray]
        }
    }

    /// Quanto o véu aparece: o Grafite quase nada.
    func washStrength(dark: Bool) -> [Double] {
        let base: [Double] = dark ? [0.16, 0.08, 0.12] : [0.10, 0.05, 0.08]
        return self == .grafite ? base.map { $0 * 0.35 } : base
    }
}

nonisolated extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

extension Notification.Name {
    /// O tema mudou: o editor redesenha o texto com as cores novas.
    static let cortexThemeChanged = Notification.Name("cortexThemeChanged")
}

/// Escolha do tema: cartões com uma prévia de cada um. Muda na hora, sem fechar nada.
struct ThemePicker: View {
    @AppStorage(CortexTheme.storageKey) private var themeID = CortexTheme.fallback.rawValue
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tema de cores").font(.headline)
            LazyVGrid(columns: [GridItem(.fixed(150), spacing: 10), GridItem(.fixed(150), spacing: 10)], spacing: 10) {
                ForEach(CortexTheme.allCases) { theme in
                    Button { CortexTheme.select(theme) } label: { card(theme) }
                        .buttonStyle(.plain)
                        .help(theme.summary)
                }
            }
        }
        .padding(14)
    }

    private func card(_ theme: CortexTheme) -> some View {
        let dark = scheme == .dark
        let selected = theme.rawValue == themeID
        let accent = Color(nsColor: theme.accentColor(dark: dark))
        let strength = theme.washStrength(dark: dark)
        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: zip(theme.wash, strength).map { $0.opacity($1 * 3) },
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                // Uma "página" em miniatura: título, linhas de texto, um link e um ponto de lista.
                VStack(alignment: .leading, spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.75)).frame(width: 46, height: 5)
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.25)).frame(width: 70, height: 3)
                    HStack(spacing: 4) {
                        Circle().fill(accent).frame(width: 4, height: 4)
                        RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 30, height: 3)
                        RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.25)).frame(width: 24, height: 3)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: theme.paperColor(dark: dark)), in: RoundedRectangle(cornerRadius: 6))
                .padding(EdgeInsets(top: 10, leading: 14, bottom: 0, trailing: 10))
            }
            .frame(height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? accent : Color.primary.opacity(0.12), lineWidth: selected ? 2.5 : 1))
            HStack(spacing: 5) {
                Text(theme.name).font(.callout.weight(selected ? .semibold : .regular))
                if selected { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(accent) }
            }
        }
        .contentShape(Rectangle())
    }
}

extension CortexTheme {
    /// Grava a escolha e avisa o editor para redesenhar.
    @MainActor static func select(_ theme: CortexTheme) {
        UserDefaults.standard.set(theme.rawValue, forKey: storageKey)
        NotificationCenter.default.post(name: .cortexThemeChanged, object: nil)
    }
}
