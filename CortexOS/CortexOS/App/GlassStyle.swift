import AppKit
import SwiftUI

/// O "vidro" do app fica nas bordas (barra lateral, painel direito, faixas e avisos); o texto das notas
/// fica num fundo liso (o papel do tema, `cortexPage()`), que cansa menos a vista.
extension View {
    /// Faixa translúcida sobre o conteúdo (abas das Bases, filtros dos prompts).
    func cortexStrip() -> some View {
        background(.ultraThinMaterial)
    }

    /// Aviso flutuante de vidro, levemente tingido (laranja para conflitos e problemas).
    func cortexBanner(tint: Color = .orange) -> some View {
        font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .glassEffect(.regular.tint(tint.opacity(0.22)), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 14)
            .padding(.top, 8)
    }

    /// Cápsula de vidro pequena, flutuando sobre o texto (barra de estado do editor).
    func cortexPill() -> some View {
        font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: Capsule())
    }
}

/// Fundo translúcido da janela inteira (o vidro do macOS, desfocando o que está atrás da janela).
/// Fica ativo mesmo com a janela em segundo plano, para o visual não "apagar" ao trocar de app.
struct WindowGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// O fundo da janela: o vidro com um véu de cor bem leve por cima, nas cores do tema,
/// para as bordas terem cor própria mesmo quando a janela não está em primeiro plano.
struct WindowBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(CortexTheme.storageKey) private var themeID = CortexTheme.fallback.rawValue

    var body: some View {
        let theme = CortexTheme(rawValue: themeID) ?? .fallback
        ZStack {
            WindowGlass()
            LinearGradient(colors: zip(theme.wash, theme.washStrength(dark: scheme == .dark)).map { $0.opacity($1) },
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .animation(.easeInOut(duration: 0.3), value: themeID)
        }
        .ignoresSafeArea()
    }
}

/// O papel da página, no tema escolhido (lido aqui para a página mudar junto com o tema).
private struct PagePaper: ViewModifier {
    @AppStorage(CortexTheme.storageKey) private var themeID = CortexTheme.fallback.rawValue

    func body(content: Content) -> some View {
        content.background(Color(nsColor: (CortexTheme(rawValue: themeID) ?? .fallback).paper))
    }
}

/// Cores dos ícones da barra lateral: tons suaves, puxados para o cinza, que combinam com o vidro.
/// As Bases usam a cor de destaque do tema (apagada); as pastas, um tom por área do PARA.
enum SidebarTint {
    /// Mistura a cor com um cinza (mais claro no escuro, mais escuro no claro): fica suave nos dois modos.
    static func muted(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, amount: CGFloat = 0.45) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let gray: CGFloat = appearance.isDark ? 0.64 : 0.46
            return NSColor(srgbRed: r + (gray - r) * amount, green: g + (gray - g) * amount,
                           blue: b + (gray - b) * amount, alpha: 1)
        })
    }

    static func muted(_ color: NSColor, amount: CGFloat = 0.45) -> Color {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return muted(rgb.redComponent, rgb.greenComponent, rgb.blueComponent, amount: amount)
    }

    static func base(_ theme: CortexTheme) -> Color { muted(theme.accentColor(dark: false), amount: 0.4) }
    static let gallery = muted(0.66, 0.52, 0.76)
    /// Prompt favorito: azul-aço frio, discreto ao lado do cinza.
    static let favorite = muted(0.46, 0.62, 0.80, amount: 0.35)

    static func folder(_ path: String) -> Color {
        let top = path.split(separator: "/").first.map(String.init) ?? path
        switch top.prefix(2) {
        case "1.": return muted(0.40, 0.58, 0.82)   // Projetos: azul empoeirado
        case "2.": return muted(0.44, 0.68, 0.52)   // Áreas: verde-sálvia
        case "3.": return muted(0.84, 0.64, 0.40)   // Recursos: areia
        default: return muted(0.56, 0.58, 0.62, amount: 0.2)  // Inbox, Arquivo e o resto: cinza
        }
    }

    static func file(_ kind: VaultItemKind?, theme: CortexTheme) -> Color {
        switch kind {
        case .base: base(theme)
        case .excalidraw, .canvas: muted(0.84, 0.50, 0.60)
        case .attachment: gallery
        default: .secondary
        }
    }
}

extension View {
    /// A página do texto: papel liso com cantos arredondados, flutuando sobre o vidro da janela.
    func cortexPage() -> some View {
        modifier(PagePaper())
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 10)
    }
}
