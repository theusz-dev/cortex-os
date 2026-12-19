import AppKit
import Foundation

/// Um card da galeria: uma nota `type: prompt` da pasta de prompts.
nonisolated struct PromptItem: Sendable, Equatable, Identifiable {
    let path: String
    let category: String?
    let useCase: String?
    let status: String?
    let isFavorite: Bool
    let prompt: Result<PromptBlock, PromptProblem>

    var id: String { path }

    /// O nome do arquivo sem o "Prompt - " da frente (todos os cards da galeria são prompts).
    var title: String {
        let name = VaultPath.displayName(path)
        let prefix = "Prompt - "
        guard name.hasPrefix(prefix), name.count > prefix.count else { return name }
        return String(name.dropFirst(prefix.count))
    }

    var block: PromptBlock? { try? prompt.get() }
}

nonisolated struct PromptWarning: Error, LocalizedError, Sendable, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A galeria de prompts (seção 3 da especificação).
nonisolated enum PromptLibrary {
    /// O mesmo filtro do `Prompts.base`: `file.inFolder(...)` e `type == "prompt"`.
    static let folder = "3. Recursos/Ferramentas/Prompts"
    static let type = "prompt"
    static let favoriteProperty = "favorito"
    /// Destino da galeria no histórico de navegação: não é um arquivo do vault.
    static let galleryPath = "cortex:prompts"

    static func isGallery(_ path: String?) -> Bool { path == galleryPath }

    static func isCandidate(_ path: String) -> Bool {
        path.hasPrefix(folder + "/") && VaultItemKind(path: path) == .note
    }

    // MARK: Ler

    static func item(path: String, text: String) -> PromptItem? {
        let properties = BaseEngine.properties(of: text)
        guard properties["type"] == .text(type) else { return nil }
        func string(_ key: String) -> String? {
            guard case .text(let value) = properties[key] ?? .missing, !value.isEmpty else { return nil }
            return value
        }
        return PromptItem(path: path, category: string("category"), useCase: string("use_case"),
                          status: string("status"), isFavorite: properties[favoriteProperty] == .bool(true),
                          prompt: PromptParser.extract(fromBody: NoteSource(text).body))
    }

    /// Lê do disco as notas da pasta de prompts (`paths` vem do índice).
    static func load(vaultURL: URL, paths: [String]) -> [PromptItem] {
        paths.filter(isCandidate).compactMap { path in
            guard let text = VaultFiles.text(vaultURL.appending(path: path)) else { return nil }
            return item(path: path, text: text)
        }
    }

    // MARK: Galeria

    /// Favoritos primeiro, depois pelo título; filtro por categoria e busca (todas as palavras, sem
    /// diferenciar maiúsculas e acentos, no título, na categoria, no `use_case` e no texto do prompt).
    static func arranged(_ items: [PromptItem], category: String? = nil, search: String = "") -> [PromptItem] {
        let words = fold(search).split(whereSeparator: \.isWhitespace)
        return items
            .filter { category == nil || $0.category == category }
            .filter { item in
                guard !words.isEmpty else { return true }
                let haystack = fold([item.title, item.category ?? "", item.useCase ?? "", item.block?.text ?? ""]
                    .joined(separator: "\n"))
                return words.allSatisfy { haystack.contains($0) }
            }
            .sorted { a, b in
                if a.isFavorite != b.isFavorite { return a.isFavorite }
                let order = a.title.localizedStandardCompare(b.title)
                return order == .orderedSame ? a.path < b.path : order == .orderedAscending
            }
    }

    static func categories(_ items: [PromptItem]) -> [String] {
        Set(items.compactMap(\.category)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    // MARK: Gravar

    /// Marca ou desmarca `favorito` mexendo só nessa linha (regra 4) e no `updated` (regra 5).
    /// Devolve `nil` se a nota já está assim.
    static func settingFavorite(_ text: String, to favorite: Bool, today: String) throws -> String? {
        var source = NoteSource(text)
        var block = source.frontmatter ?? Frontmatter(lines: [])
        if let entry = block.entry(favoriteProperty) {
            switch entry.style {
            case .complex:
                throw PromptWarning("“\(favoriteProperty)” tem um valor que o app não edita.")
            case .doubleQuoted, .singleQuoted:
                // Entre aspas é texto, não verdadeiro/falso: o Obsidian e o Prompts.base não o leem como favorito.
                throw PromptWarning("“\(favoriteProperty)” está entre aspas (é texto). Tire as aspas no Obsidian para marcar pelo app.")
            default:
                break
            }
        }
        let before = block
        block.set(favoriteProperty, to: .text(favorite ? "true" : "false"))
        guard block != before else { return nil }
        block.touchUpdated(today: today)
        source.frontmatter = block
        return source.joined()
    }

    // MARK: Copiar

    /// Põe o texto na área de transferência. O app nunca lê o que já estava nela.
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
