import Foundation

/// Resolve `[[links]]` exatamente como o Obsidian.
///
/// Porte de `MetadataCache.getLinkpathDest` do Obsidian 1.15.1:
/// 1. `[[]]` / `[[#Título]]` → a própria nota;
/// 2. procura pelo nome do arquivo (sem diferenciar maiúsculas) no vault inteiro; sem extensão, tenta `.md`;
/// 3. nome único → esse arquivo;
/// 4. caminho relativo (`./`, `../`) a partir da pasta da nota de origem;
/// 5. caminho exato a partir da raiz do vault;
/// 6. senão, os arquivos cujo caminho termina com o link: primeiro os que ficam dentro da pasta
///    da nota de origem, depois os outros; em cada grupo, o caminho mais curto ganha.
nonisolated struct LinkResolver: Sendable {
    /// Nome com extensão, em minúsculas → caminhos, em ordem alfabética.
    private let byName: [String: [String]]
    private let allPaths: Set<String>

    init(paths: [String]) {
        var map: [String: [String]] = [:]
        for path in paths.sorted() {
            map[VaultPath.name(path).lowercased(), default: []].append(path)
        }
        byName = map
        allPaths = Set(paths)
    }

    var isEmpty: Bool { allPaths.isEmpty }

    func contains(_ path: String) -> Bool { allPaths.contains(path) }

    /// O arquivo para onde o link leva, ou `nil` se ele não existe (o link aparece como "nota inexistente").
    func resolve(_ linkpath: String, from source: String) -> String? {
        candidates(linkpath, from: source).first
    }

    func candidates(_ linkpath: String, from source: String) -> [String] {
        if linkpath.isEmpty {
            return !source.isEmpty && allPaths.contains(source) ? [source] : []
        }
        var r = linkpath.lowercased()
        var n = VaultPath.name(r)
        var found: [String]?
        if n.contains(".") { found = byName[n] }
        if found == nil {
            r = (linkpath + ".md").lowercased()
            n = VaultPath.name(r)
            found = byName[n]
        }
        guard let files = found else { return [] }
        if n == r && files.count == 1 { return files }

        var s = VaultPath.folder(source).lowercased()
        if r.hasPrefix("./") || r.hasPrefix("../") {
            if r.hasPrefix("./../") { r = String(r.dropFirst(2)) }
            if r.hasPrefix("./") {
                if !s.isEmpty { s += "/" }
                r = s + r.dropFirst(2)
            } else {
                while r.hasPrefix("../") {
                    r = String(r.dropFirst(3))
                    s = VaultPath.folder(s)
                }
                if !s.isEmpty { s += "/" }
                r = s + r
            }
            if let exact = files.first(where: { $0.lowercased() == r }) { return [exact] }
        }
        if r.hasPrefix("/") { r.removeFirst() }
        if let exact = files.first(where: { $0.lowercased() == r }) { return [exact] }
        if linkpath.hasPrefix("/") { return [] }

        var inSourceFolder: [(Int, String)] = []
        var elsewhere: [(Int, String)] = []
        for (order, path) in files.enumerated() {
            let lower = path.lowercased()
            guard lower.hasSuffix(r) else { continue }
            if lower.hasPrefix(s) { inSourceFolder.append((order, path)) } else { elsewhere.append((order, path)) }
        }
        func byLength(_ items: [(Int, String)]) -> [String] {
            items.sorted { ($0.1.utf16.count, $0.0) < ($1.1.utf16.count, $1.0) }.map(\.1)
        }
        return byLength(inSourceFolder) + byLength(elsewhere)
    }
}

/// Acha a linha de `[[Nota#Título]]`, `[[Nota#H1#H2]]` e `[[Nota#^bloco]]` (porte de `resolveSubpath` do Obsidian).
nonisolated enum SubpathResolver {
    static func line(for subpath: String, in outline: MarkdownOutline) -> Int? {
        let parts = subpath.split(separator: "#").map(String.init).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        if parts.count == 1, parts[0].hasPrefix("^") {
            if let line = outline.blockIDs[String(parts[0].dropFirst()).lowercased()] { return line }
        }
        var matched = 0
        var level = 0
        for heading in outline.headings where heading.level > level {
            if strip(heading.text).lowercased() == strip(parts[matched]).lowercased() {
                matched += 1
                level = heading.level
                if matched == parts.count { return heading.line }
            }
        }
        return nil
    }

    /// `stripHeading` do Obsidian: pontuação vira espaço, espaços repetidos viram um.
    static func strip(_ text: String) -> String {
        let punctuation = Set("!\"#$%&()*+,.:;<=>?@^`{|}~/[]\\\r\n")
        let replaced = String(text.map { punctuation.contains($0) ? " " : $0 })
        return replaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
