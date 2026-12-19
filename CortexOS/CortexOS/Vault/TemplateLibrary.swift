import Foundation

/// Um template de `3. Recursos/Templates/`.
nonisolated struct NoteTemplate: Sendable, Identifiable, Hashable {
    let path: String
    let raw: String
    /// `type:` do frontmatter do template.
    let type: String?
    var id: String { path }
    var name: String { VaultPath.displayName(path) }
}

/// Templates do vault: nova nota (regra 6) e "Adicionar propriedades".
nonisolated enum TemplateLibrary {
    static let folder = "3. Recursos/Templates/"

    static func load(vaultURL: URL, paths: [String]) -> [NoteTemplate] {
        paths.filter { $0.hasPrefix(folder) && VaultItemKind(path: $0) == .note }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .compactMap { path in
                guard let raw = try? NoteFile.read(vaultURL.appending(path: path)) else { return nil }
                return NoteTemplate(path: path, raw: raw, type: NoteSource(raw).frontmatter?.text("type"))
            }
    }

    /// O template de um tipo (o preferido, se houver mais de um).
    static func template(for type: String, in templates: [NoteTemplate]) -> NoteTemplate? {
        let candidates = templates.filter { $0.type == type }
        if let preferred = VaultContract.preferredTemplate[type],
           let match = candidates.first(where: { VaultPath.name($0.path) == preferred }) {
            return match
        }
        return candidates.first
    }

    /// Frontmatter para uma nota sem propriedades: o bloco do template do tipo, com as datas
    /// trocadas e os campos obrigatórios vazios para o usuário escolher.
    static func frontmatter(type: String, notePath: String, templates: [NoteTemplate], date: Date = Date()) -> Frontmatter {
        var block: Frontmatter
        if let template = template(for: type, in: templates),
           let fromTemplate = NoteSource(TemplateRenderer.render(template.raw, title: VaultPath.displayName(notePath),
                                                                 date: date)).frontmatter {
            block = Frontmatter(lines: fromTemplate.lines)
        } else {
            let today = VaultDate.string(date)
            block = Frontmatter(lines: ["type: \(type)", "status:", "created: \(today)", "updated: \(today)", "tags: []"])
        }
        block.set("type", to: .text(type))
        for key in VaultContract.requiredKeys(type: type, path: notePath) {
            block.set(key, to: .empty)
        }
        return block
    }
}
