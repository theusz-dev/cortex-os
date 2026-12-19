import Foundation

/// O arquivo da nota separado em frontmatter e corpo. O corpo é o que o leitor mostra.
nonisolated struct NoteText: Sendable {
    /// O YAML entre as cercas `---`, sem elas. `nil` se a nota não tem frontmatter.
    let frontmatter: String?
    let body: String
    /// Linha do arquivo (a partir de 0) onde o corpo começa.
    let bodyStartLine: Int

    init(_ raw: String) {
        var raw = raw
        if raw.hasPrefix("\u{FEFF}") { raw.removeFirst() }
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        func isFence(_ line: Substring) -> Bool {
            line.trimmingCharacters(in: .whitespacesAndNewlines) == "---"
        }
        guard let first = lines.first, isFence(first),
              let closing = lines.indices.dropFirst().first(where: { isFence(lines[$0]) })
        else {
            frontmatter = nil
            body = raw
            bodyStartLine = 0
            return
        }
        frontmatter = lines[1..<closing].joined(separator: "\n")
        body = closing + 1 < lines.count ? lines[(closing + 1)...].joined(separator: "\n") : ""
        bodyStartLine = closing + 1
    }
}

/// Link escrito numa propriedade do frontmatter (por exemplo `project: "[[Cortex OS]]"`).
/// O Obsidian conta esses links nos backlinks.
nonisolated struct FrontmatterLink: Sendable, Hashable {
    let link: Wikilink
    /// A linha do YAML onde ele está.
    let context: String
}

nonisolated struct ParsedNote: Sendable {
    let text: NoteText
    /// Estrutura do corpo (sem o frontmatter).
    let outline: MarkdownOutline
    let frontmatterLinks: [FrontmatterLink]

    /// Linha do corpo onde está o link, encurtada para caber no painel de backlinks.
    func context(for link: Wikilink, maxLength: Int = 280) -> String {
        let body = text.body as NSString
        let starts = outline.lineStarts
        guard link.line < starts.count else { return "" }
        let start = starts[link.line]
        var end = link.line + 1 < starts.count ? starts[link.line + 1] : body.length
        while end > start, let scalar = Unicode.Scalar(body.character(at: end - 1)),
              CharacterSet.newlines.contains(scalar) {
            end -= 1
        }
        guard end - start > maxLength else {
            return body.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespaces)
        }
        // Linha longa: uma janela em volta do link.
        let windowStart = max(start, min(link.range.location - maxLength / 3, end - maxLength))
        let windowEnd = min(end, windowStart + maxLength)
        let range = body.rangeOfComposedCharacterSequences(for: NSRange(location: windowStart,
                                                                         length: windowEnd - windowStart))
        let snippet = body.substring(with: range).trimmingCharacters(in: .whitespaces)
        return (windowStart > start ? "…" : "") + snippet + (windowEnd < end ? "…" : "")
    }

    /// Texto fora dos blocos de código: o que entra na busca de um desenho do Excalidraw
    /// (o desenho em si fica num bloco `compressed-json`).
    func proseOutsideFences() -> String {
        let body = text.body as NSString
        let starts = outline.lineStarts
        var lines: [String] = []
        for (line, start) in starts.enumerated() where !outline.fencedLines.contains(line) {
            let end = line + 1 < starts.count ? starts[line + 1] : body.length
            lines.append(body.substring(with: NSRange(location: start, length: end - start)))
        }
        return lines.joined()
    }
}

nonisolated enum NoteParser {
    static func parse(_ raw: String) -> ParsedNote {
        let text = NoteText(raw)
        let outline = MarkdownScanner.scan(text.body)
        var frontmatterLinks: [FrontmatterLink] = []
        if let yaml = text.frontmatter, yaml.contains("[[") {
            let yamlLines = yaml.split(separator: "\n", omittingEmptySubsequences: false)
            for link in MarkdownScanner.scan(yaml).links {
                let line = link.line < yamlLines.count ? String(yamlLines[link.line]) : ""
                frontmatterLinks.append(FrontmatterLink(link: link,
                                                        context: line.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        return ParsedNote(text: text, outline: outline, frontmatterLinks: frontmatterLinks)
    }
}

nonisolated enum NoteFile {
    /// Lê o arquivo como UTF-8 (leitura coordenada, regra 13); bytes inválidos viram "�" em vez de falhar.
    static func read(_ url: URL) throws -> String {
        guard let data = try FileCoordination.contents(of: url)?.data else { throw CocoaError(.fileReadNoSuchFile) }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(decoding: data, as: UTF8.self)
    }
}
