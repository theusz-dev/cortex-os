import Foundation

nonisolated struct IndexedFile: Sendable, Hashable, Identifiable {
    let path: String
    let kind: VaultItemKind
    /// Primeiro `# H1` da nota.
    let title: String?
    let isArchived: Bool
    let isHidden: Bool

    var id: String { path }
    var name: String { VaultPath.name(path) }
    var displayName: String { VaultPath.displayName(path) }
    var folder: String { VaultPath.folder(path) }
}

nonisolated struct Backlink: Sendable, Hashable, Identifiable {
    let sourcePath: String
    /// Linha no corpo da nota de origem; -1 quando o link está numa propriedade.
    let line: Int
    let context: String
    let isEmbed: Bool
    let order: Int

    var inFrontmatter: Bool { line < 0 }
    var id: String { "\(sourcePath)\u{0}\(order)" }
}

nonisolated struct SearchHit: Sendable, Hashable, Identifiable {
    let path: String
    let kind: VaultItemKind
    let title: String?
    /// Trecho do texto completo; o termo encontrado fica entre `\u{1}` e `\u{2}`.
    let snippet: String?

    var id: String { path }
    var displayName: String { VaultPath.displayName(path) }
}

nonisolated struct SearchResults: Sendable {
    /// Nome do arquivo ou `# H1`: aparecem primeiro.
    var titleHits: [SearchHit] = []
    /// Texto completo (FTS5).
    var textHits: [SearchHit] = []

    var all: [SearchHit] { titleHits + textHits }
}

nonisolated struct SyncReport: Sendable {
    var added: Set<String> = []
    var changed: Set<String> = []
    var removed: Set<String> = []

    var isEmpty: Bool { added.isEmpty && changed.isEmpty && removed.isEmpty }
    var touched: Set<String> { added.union(changed).union(removed) }
    /// Arquivos entraram ou saíram: links de outras notas podem ter mudado de destino.
    var fileSetChanged: Bool { !added.isEmpty || !removed.isEmpty }
}

nonisolated enum VaultIndexError: Error, CustomStringConvertible {
    case blocked(URL)
    var description: String {
        switch self {
        case .blocked(let url): "O índice recusa o vault real no modo protótipo: \(url.path)"
        }
    }
}

/// Índice SQLite + FTS5 do vault, fora do vault, descartável: se o esquema ou o vault mudam,
/// o arquivo é apagado e montado de novo. Só lê o vault; nunca grava nele.
actor VaultIndex {
    static let schemaVersion = "1"

    nonisolated let vaultURL: URL
    nonisolated let databaseURL: URL
    private let db: SQLiteDatabase
    private var resolver = LinkResolver(paths: [])
    private var fileList: [IndexedFile] = []
    private var searchEntries: [(file: IndexedFile, name: String, title: String)] = []
    private var cacheLoaded = false

    static var defaultDatabaseURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "CortexOS/indice.sqlite")
    }

    private let cloud: any CloudFiles
    private let isInCloud: Bool

    init(vaultURL: URL, databaseURL: URL = VaultIndex.defaultDatabaseURL, cloud: any CloudFiles = SystemCloud()) throws {
        if VaultLocation.isBlocked(vaultURL) { throw VaultIndexError.blocked(vaultURL) }
        let root = vaultURL.standardizedFileURL.resolvingSymlinksInPath()
        self.vaultURL = root
        self.databaseURL = databaseURL
        self.cloud = cloud
        isInCloud = cloud.isInCloud(root)
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        self.db = try Self.openDatabase(at: databaseURL, vaultPath: root.path)
    }

    // MARK: - Consultas

    func files() throws -> [IndexedFile] {
        try loadCachesIfNeeded()
        return fileList
    }

    func currentResolver() throws -> LinkResolver {
        try loadCachesIfNeeded()
        return resolver
    }

    /// Notas que apontam para `path`, com a linha de contexto. Links da nota para ela mesma ficam de fora.
    func backlinks(to path: String) throws -> [Backlink] {
        let sql = """
            SELECT f.path, l.line, l.context, l.is_embed, l.rowid FROM links l
            JOIN files f ON f.id = l.source_id
            WHERE l.target_path = ? AND f.path <> ?
            ORDER BY f.path, l.in_frontmatter DESC, l.line, l.rowid
            """
        let key = VaultPath.nfc(path)
        return try db.query(sql, [.text(key), .text(key)]) { row in
            Backlink(sourcePath: row.string(0), line: Int(row.int(1)), context: row.string(2),
                     isEmbed: row.int(3) != 0, order: Int(row.int(4)))
        }
    }

    /// Busca do ⌘K: nome do arquivo e `# H1` primeiro, depois texto completo.
    func search(_ query: String, includeArchived: Bool, limit: Int = 40) throws -> SearchResults {
        try loadCachesIfNeeded()
        let folded = Self.fold(query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folded.isEmpty else { return SearchResults() }
        let tokens = folded.split(whereSeparator: \.isWhitespace).map(String.init)

        // 1. Nome e título.
        var scored: [(score: Int, file: IndexedFile)] = []
        for entry in searchEntries where includeArchived || !entry.file.isArchived {
            let haystack = entry.name + "\n" + entry.title
            guard tokens.allSatisfy({ haystack.contains($0) }) else { continue }
            let score: Int
            if entry.name == folded { score = 0 }
            else if entry.name.hasPrefix(folded) { score = 1 }
            else if entry.title == folded { score = 2 }
            else if entry.title.hasPrefix(folded) { score = 3 }
            else if Self.hasWordPrefix(entry.name, tokens[0]) || Self.hasWordPrefix(entry.title, tokens[0]) { score = 4 }
            else { score = 5 }
            scored.append((score, entry.file))
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score < b.score }
            if a.file.displayName.count != b.file.displayName.count {
                return a.file.displayName.count < b.file.displayName.count
            }
            return a.file.path < b.file.path
        }
        let titleHits = scored.prefix(limit / 2).map {
            SearchHit(path: $0.file.path, kind: $0.file.kind, title: $0.file.title, snippet: nil)
        }

        // 2. Texto completo.
        let terms = tokens.filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
        var textHits: [SearchHit] = []
        if !terms.isEmpty {
            let sql = """
                SELECT f.path, f.kind, f.title, snippet(fts, 2, ?1, ?2, '…', 14) FROM fts
                JOIN files f ON f.id = fts.rowid
                WHERE fts MATCH ?3 AND f.hidden = 0 AND (?4 = 1 OR f.archived = 0)
                ORDER BY bm25(fts, 6.0, 4.0, 1.0)
                LIMIT ?5
                """
            let seen = Set(titleHits.map(\.path))
            let rows = (try? db.query(sql, [.text("\u{1}"), .text("\u{2}"), .text(terms.joined(separator: " ")),
                                             .int(includeArchived ? 1 : 0), .int(Int64(limit))]) { row in
                SearchHit(path: row.string(0), kind: VaultItemKind(rawValue: row.string(1)) ?? .note,
                          title: row.optionalString(2), snippet: Self.cleanSnippet(row.string(3)))
            }) ?? []
            textHits = rows.filter { !seen.contains($0.path) }
        }
        return SearchResults(titleHits: Array(titleHits), textHits: textHits)
    }

    // MARK: - Sincronização com a pasta

    /// Compara a pasta com o índice (data de modificação + tamanho) e reindexa só o que mudou.
    @discardableResult
    func sync() throws -> SyncReport {
        let onDisk = scanDisk()
        var known: [String: (id: Int64, mtime: Double, size: Int64)] = [:]
        for row in try db.query("SELECT id, path, mtime, size FROM files", [], { row in
            (row.int(0), row.string(1), row.double(2), row.int(3))
        }) {
            known[row.1] = (row.0, row.2, row.3)
        }

        var report = SyncReport()
        try db.transaction {
            for (path, meta) in onDisk {
                if let old = known[path] {
                    if old.mtime != meta.mtime || old.size != meta.size {
                        try indexFile(path, meta, replacing: old.id)
                        report.changed.insert(path)
                    }
                } else {
                    try indexFile(path, meta, replacing: nil)
                    report.added.insert(path)
                }
            }
            for (path, old) in known where onDisk[path] == nil {
                try removeFile(id: old.id)
                report.removed.insert(path)
            }
            if !report.isEmpty {
                try loadCaches()
                try resolveAllLinks()
            }
        }
        try loadCachesIfNeeded()
        return report
    }

    // MARK: - Interno

    private struct DiskMeta {
        let mtime: Double
        let size: Int64
    }

    private func scanDisk() -> [String: DiskMeta] {
        // Caminhos relativos direto do enumerador: não dependem de /var ↔ /private/var nem de links simbólicos.
        guard let enumerator = FileManager.default.enumerator(atPath: vaultURL.path) else { return [:] }
        var result: [String: DiskMeta] = [:]
        while let relative = enumerator.nextObject() as? String {
            let type = enumerator.fileAttributes?[.type] as? FileAttributeType
            // Pastas e arquivos ocultos ficam de fora: .obsidian/, .trash/, .git/, .DS_Store.
            if VaultPath.name(relative).hasPrefix(".") {
                if type == .typeDirectory { enumerator.skipDescendants() }
                continue
            }
            guard type == .typeRegular, let attributes = enumerator.fileAttributes else { continue }
            let mtime = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            result[VaultPath.nfc(relative)] = DiskMeta(mtime: mtime, size: size)
        }
        return result
    }

    private func indexFile(_ path: String, _ meta: DiskMeta, replacing oldID: Int64?) throws {
        let kind = VaultItemKind(path: path)
        var meta = meta
        var parsed: ParsedNote?
        let url = vaultURL.appending(path: path)
        if kind.isMarkdown, isInCloud, cloud.state(of: url) == .notDownloaded {
            // Regra 13: nota só na nuvem. O download fica pedido; a data -1 faz a próxima sincronização
            // (o FSEvents avisa quando o conteúdo chega) ler a nota de novo.
            try? cloud.startDownloading(url)
            meta = DiskMeta(mtime: -1, size: meta.size)
        } else if kind.isMarkdown, let raw = try? NoteFile.read(url) {
            parsed = NoteParser.parse(raw)
        }
        let title: SQLiteValue = parsed?.outline.title.map { .text($0) } ?? .null
        let archived: Int64 = VaultPath.isArchived(path) ? 1 : 0
        let hidden: Int64 = VaultPath.isAlwaysHidden(path) ? 1 : 0

        let id: Int64
        if let oldID {
            try db.run("UPDATE files SET kind = ?, mtime = ?, size = ?, title = ?, archived = ?, hidden = ? WHERE id = ?",
                       [.text(kind.rawValue), .double(meta.mtime), .int(meta.size), title,
                        .int(archived), .int(hidden), .int(oldID)])
            try db.run("DELETE FROM links WHERE source_id = ?", [.int(oldID)])
            try db.run("DELETE FROM fts WHERE rowid = ?", [.int(oldID)])
            id = oldID
        } else {
            try db.run("INSERT INTO files (path, kind, mtime, size, title, archived, hidden) VALUES (?, ?, ?, ?, ?, ?, ?)",
                       [.text(path), .text(kind.rawValue), .double(meta.mtime), .int(meta.size), title,
                        .int(archived), .int(hidden)])
            id = db.lastInsertRowID
        }

        guard let parsed else { return }
        let body = kind == .excalidraw ? parsed.proseOutsideFences() : parsed.text.body
        try db.run("INSERT INTO fts (rowid, name, title, body) VALUES (?, ?, ?, ?)",
                   [.int(id), .text(VaultPath.displayName(path)), title, .text(body)])

        let insert = "INSERT INTO links (source_id, linkpath, subpath, is_embed, in_frontmatter, line, context) VALUES (?, ?, ?, ?, ?, ?, ?)"
        for item in parsed.frontmatterLinks {
            try db.run(insert, [.int(id), .text(item.link.linkpath), item.link.subpath.map { .text($0) } ?? .null,
                                .int(item.link.isEmbed ? 1 : 0), .int(1), .int(-1), .text(item.context)])
        }
        for link in parsed.outline.links {
            try db.run(insert, [.int(id), .text(link.linkpath), link.subpath.map { .text($0) } ?? .null,
                                .int(link.isEmbed ? 1 : 0), .int(0), .int(Int64(link.line)),
                                .text(parsed.context(for: link))])
        }
    }

    private func removeFile(id: Int64) throws {
        try db.run("DELETE FROM links WHERE source_id = ?", [.int(id)])
        try db.run("DELETE FROM fts WHERE rowid = ?", [.int(id)])
        try db.run("DELETE FROM files WHERE id = ?", [.int(id)])
    }

    /// Resolve de novo todos os links (são poucos milhares: leva milissegundos).
    private func resolveAllLinks() throws {
        let rows = try db.query("SELECT l.rowid, l.linkpath, f.path FROM links l JOIN files f ON f.id = l.source_id") {
            ($0.int(0), $0.string(1), $0.string(2))
        }
        for (rowid, linkpath, source) in rows {
            let target: SQLiteValue = resolver.resolve(linkpath, from: source).map { .text($0) } ?? .null
            try db.run("UPDATE links SET target_path = ? WHERE rowid = ?", [target, .int(rowid)])
        }
    }

    private func loadCachesIfNeeded() throws {
        if !cacheLoaded { try loadCaches() }
    }

    private func loadCaches() throws {
        fileList = try db.query("SELECT path, kind, title, archived, hidden FROM files ORDER BY path") { row in
            IndexedFile(path: row.string(0), kind: VaultItemKind(rawValue: row.string(1)) ?? .other,
                        title: row.optionalString(2), isArchived: row.int(3) != 0, isHidden: row.int(4) != 0)
        }
        resolver = LinkResolver(paths: fileList.map(\.path))
        searchEntries = fileList
            .filter { !$0.isHidden && $0.kind != .other && $0.kind != .attachment }
            .map { ($0, Self.fold($0.displayName), Self.fold($0.title ?? "")) }
        cacheLoaded = true
    }

    private static func openDatabase(at url: URL, vaultPath: String) throws -> SQLiteDatabase {
        do {
            let existing = try SQLiteDatabase(path: url.path)
            let meta = try existing.query("SELECT key, value FROM meta") { ($0.string(0), $0.string(1)) }
            let values = Dictionary(meta, uniquingKeysWith: { a, _ in a })
            if values["schema"] == schemaVersion && values["vault"] == vaultPath {
                try existing.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
                return existing
            }
        } catch {
            // Arquivo ausente, corrompido ou de outro esquema: o índice é descartável.
        }
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
        let db = try SQLiteDatabase(path: url.path)
        try db.execute("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE files (
                id INTEGER PRIMARY KEY,
                path TEXT NOT NULL UNIQUE,
                kind TEXT NOT NULL,
                mtime REAL NOT NULL,
                size INTEGER NOT NULL,
                title TEXT,
                archived INTEGER NOT NULL,
                hidden INTEGER NOT NULL
            );
            CREATE TABLE links (
                source_id INTEGER NOT NULL,
                linkpath TEXT NOT NULL,
                subpath TEXT,
                is_embed INTEGER NOT NULL,
                in_frontmatter INTEGER NOT NULL,
                line INTEGER NOT NULL,
                context TEXT NOT NULL,
                target_path TEXT
            );
            CREATE INDEX links_target ON links (target_path);
            CREATE INDEX links_source ON links (source_id);
            CREATE VIRTUAL TABLE fts USING fts5 (name, title, body, tokenize = 'unicode61 remove_diacritics 2');
            """)
        try db.run("INSERT INTO meta (key, value) VALUES ('schema', ?), ('vault', ?)",
                   [.text(schemaVersion), .text(vaultPath)])
        return db
    }

    // MARK: - Texto

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func hasWordPrefix(_ text: String, _ prefix: String) -> Bool {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(prefix) }
    }

    private static func cleanSnippet(_ snippet: String) -> String {
        snippet.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}
