import AppKit
import SwiftUI

/// Fontes e cores do editor: texto serifado (New York) sobre um fundo liso de papel.
nonisolated enum EditorTheme {
    nonisolated(unsafe) static let bodyFont = serif(16)
    nonisolated(unsafe) static let tableFont = serif(14.5)
    nonisolated(unsafe) static let monoFont = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
    nonisolated(unsafe) static let headingFonts: [NSFont] = [28, 23, 19.5, 17.5, 16, 16].enumerated().map { level, size in
        serif(size, weight: level < 2 ? .bold : .semibold)
    }

    /// Fonte serifada do sistema (New York) no tamanho e peso pedidos.
    static func serif(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = system.fontDescriptor.withDesign(.serif) else { return system }
        return NSFont(descriptor: descriptor, size: size) ?? system
    }

    /// Fundo do texto: o papel do tema escolhido (claro ou escuro, conforme o sistema).
    nonisolated(unsafe) static let paper = NSColor(name: "cortexPaper") { appearance in
        CortexTheme.current.paperColor(dark: appearance.isDark)
    }

    /// Cor de destaque do tema: links, tags, pontos das listas, barras das citações e tarefas.
    /// Dinâmica: o texto já realçado troca de cor quando o tema muda, sem realçar de novo.
    nonisolated(unsafe) static let accent = NSColor(name: "cortexAccent") { appearance in
        CortexTheme.current.accentColor(dark: appearance.isDark)
    }
}

nonisolated extension EditorTheme {
    /// Caixa dos blocos de código e pílula do código em linha.
    nonisolated(unsafe) static let codeFill = NSColor(name: "cortexCodeFill") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.065) : NSColor(srgbRed: 0.35, green: 0.3, blue: 0.2, alpha: 0.07)
    }
    nonisolated(unsafe) static let codeStroke = NSColor(name: "cortexCodeStroke") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.06)
    }
    /// Cabeçalho das tabelas.
    nonisolated(unsafe) static let tableHeaderFill = NSColor(name: "cortexTableHeader") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.045)
    }
}


