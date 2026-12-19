import Foundation

/// Tipos de arquivo que o app reconhece no vault.
nonisolated enum VaultItemKind: String, Sendable, Hashable {
    case note        // .md
    case excalidraw  // .excalidraw.md
    case canvas      // .canvas
    case base        // .base
    case attachment  // imagens, PDF, áudio e vídeo (alvos de ![[embeds]])
    case other       // o resto (.yaml, .json, .py…): fica fora da barra lateral, como no Obsidian

    init(path: String) {
        let lower = path.lowercased()
        if lower.hasSuffix(".excalidraw.md") {
            self = .excalidraw
        } else if lower.hasSuffix(".md") {
            self = .note
        } else if lower.hasSuffix(".canvas") {
            self = .canvas
        } else if lower.hasSuffix(".base") {
            self = .base
        } else if Self.attachmentExtensions.contains((lower as NSString).pathExtension) {
            self = .attachment
        } else {
            self = .other
        }
    }

    static let attachmentExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "heic", "avif", "pdf",
        "mp3", "m4a", "wav", "ogg", "flac", "mp4", "mov", "webm", "mkv",
    ]

    /// Arquivos Markdown que o índice lê por dentro (links e texto).
    var isMarkdown: Bool { self == .note || self == .excalidraw }

    /// Desenhos e canvas abrem no Obsidian (as Bases abrem no app desde o M3).
    var opensInObsidian: Bool { self == .excalidraw || self == .canvas }

    var appearsInSidebar: Bool { self != .other }

    var systemImage: String {
        switch self {
        case .note: "doc.text"
        case .excalidraw: "scribble.variable"
        case .canvas: "rectangle.3.group"
        case .base: "tablecells"
        case .attachment: "photo"
        case .other: "doc"
        }
    }

    var label: String {
        switch self {
        case .note: "Nota"
        case .excalidraw: "Desenho do Excalidraw"
        case .canvas: "Canvas"
        case .base: "Base"
        case .attachment: "Anexo"
        case .other: "Arquivo"
        }
    }
}

/// Regras de caminho do vault. Os caminhos são relativos à raiz do vault, com "/" e em Unicode NFC.
nonisolated enum VaultPath {
    /// Último componente, com extensão.
    static func name(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    /// Pasta que contém o arquivo ("" na raiz).
    static func folder(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// Nome de uma Base sem o ".base" (como o Obsidian mostra nas abas).
    static func baseName(_ path: String) -> String {
        let name = name(path)
        if name.lowercased().hasSuffix(".base") { return String(name.dropLast(5)) }
        return name
    }

    /// Nome mostrado: tira só o ".md", como o Obsidian.
    static func displayName(_ path: String) -> String {
        let name = name(path)
        if name.lowercased().hasSuffix(".md") { return String(name.dropLast(3)) }
        return name
    }

    /// Nunca aparecem (nem na barra lateral nem na busca): pastas e arquivos ocultos
    /// (`.obsidian/`, `.trash/`, `.git/`…) e a pasta de anexos `Images/` da raiz.
    static func isAlwaysHidden(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        if parts.contains(where: { $0.hasPrefix(".") }) { return true }
        return parts.count > 1 && parts[0] == "Images"
    }

    /// Escondidos por padrão, com a opção "Mostrar arquivo": `4. Arquivo/` e `3. Recursos/Templates/`.
    static func isArchived(_ path: String) -> Bool {
        path.hasPrefix("4. Arquivo/") || path.hasPrefix("3. Recursos/Templates/")
    }

    static func nfc(_ string: String) -> String {
        string.precomposedStringWithCanonicalMapping
    }
}

/// "Abrir no Obsidian": `obsidian://open?vault=<nome da pasta do vault>&file=<caminho>`.
nonisolated enum ObsidianLink {
    /// Só letras e números ASCII e `-._~` ficam sem codificar: `&`, `/`, `#`, espaços e acentos viram `%XX`.
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func url(vaultName: String, filePath: String) -> URL? {
        guard let vault = vaultName.addingPercentEncoding(withAllowedCharacters: unreserved),
              let file = filePath.addingPercentEncoding(withAllowedCharacters: unreserved)
        else { return nil }
        return URL(string: "obsidian://open?vault=\(vault)&file=\(file)")
    }
}
