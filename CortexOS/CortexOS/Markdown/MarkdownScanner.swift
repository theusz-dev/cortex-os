import Foundation

/// Um `[[wikilink]]` ou `![[embed]]` encontrado no texto.
nonisolated struct Wikilink: Sendable, Hashable {
    /// Intervalo em UTF-16 no texto analisado, de `[[` (ou `!`) até `]]`.
    let range: NSRange
    let isEmbed: Bool
    /// Parte que escolhe o arquivo: `Nome`, `Pasta/Nome`, `imagem.png`… Vazia em `[[#Título]]` (a própria nota).
    let linkpath: String
    /// O que vem depois do primeiro `#`: `Título`, `^bloco`, `H1#H2`.
    let subpath: String?
    let alias: String?
    /// Linha (a partir de 0) no texto analisado.
    let line: Int
}

nonisolated struct MarkdownHeading: Sendable, Hashable {
    let level: Int
    let text: String
    let line: Int
    /// A linha inteira, sem a quebra.
    let range: NSRange
}

/// O que o leitor e o índice precisam saber de um texto Markdown.
nonisolated struct MarkdownOutline: Sendable {
    var links: [Wikilink] = []
    var headings: [MarkdownHeading] = []
    /// `^id` (minúsculo) → linha.
    var blockIDs: [String: Int] = [:]
    /// Deslocamento UTF-16 do começo de cada linha.
    var lineStarts: [Int] = []
    /// Linhas dentro de blocos de código cercados (as cercas incluídas).
    var fencedLines = IndexSet()

    /// O primeiro `# H1`.
    var title: String? { headings.first { $0.level == 1 }?.text }
}

/// Varredura linha a linha do Markdown: wikilinks, títulos, `^blocos` e blocos de código.
/// Links dentro de blocos de código e de `código em linha` não contam, como no Obsidian.
nonisolated enum MarkdownScanner {
    private static let newline: UInt16 = 10, carriageReturn: UInt16 = 13, space: UInt16 = 32, tab: UInt16 = 9
    private static let backtick: UInt16 = 96, tilde: UInt16 = 126, hash: UInt16 = 35, caret: UInt16 = 94
    private static let open: UInt16 = 91, close: UInt16 = 93, bang: UInt16 = 33

    static func scan(_ text: String) -> MarkdownOutline {
        let u = Array(text.utf16)
        var out = MarkdownOutline()
        var fence: (char: UInt16, count: Int)?
        var start = 0
        var line = 0
        while true {
            var end = start
            while end < u.count && u[end] != newline { end += 1 }
            var contentEnd = end
            if contentEnd > start && u[contentEnd - 1] == carriageReturn { contentEnd -= 1 }
            out.lineStarts.append(start)
            scanLine(u, start, contentEnd, line, &fence, &out)
            if end >= u.count { break }
            start = end + 1
            line += 1
        }
        return out
    }

    /// Separa o miolo de um `[[...]]` em caminho, subcaminho e apelido.
    /// `\|` (usado dentro de tabelas) também separa o apelido.
    static func parseInner(_ inner: String) -> (linkpath: String, subpath: String?, alias: String?) {
        var target = Substring(inner)
        var alias: String?
        if let bar = target.firstIndex(of: "|") {
            alias = String(target[target.index(after: bar)...]).trimmingCharacters(in: .whitespaces)
            target = target[..<bar]
        }
        if target.hasSuffix("\\") { target = target.dropLast() }
        var linkpath = target
        var subpath: Substring?
        if let hashIndex = target.firstIndex(of: "#") {
            linkpath = target[..<hashIndex]
            subpath = target[target.index(after: hashIndex)...]
        }
        let cleanAlias = alias.flatMap { $0.isEmpty ? nil : $0 }
        let cleanSubpath = subpath.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        return (linkpath.trimmingCharacters(in: .whitespaces), cleanSubpath, cleanAlias)
    }

    // MARK: - Linha

    private static func scanLine(_ u: [UInt16], _ s: Int, _ e: Int, _ line: Int,
                                 _ fence: inout (char: UInt16, count: Int)?, _ out: inout MarkdownOutline) {
        var i = s
        while i < e && (u[i] == space || u[i] == tab) { i += 1 }

        // Cercas de código: ``` ou ~~~ (aceita recuo, para blocos dentro de listas).
        if i < e && (u[i] == backtick || u[i] == tilde) {
            let c = u[i]
            var j = i
            while j < e && u[j] == c { j += 1 }
            let run = j - i
            if let current = fence {
                if c == current.char && run >= current.count && isBlank(u, j, e) {
                    fence = nil
                    out.fencedLines.insert(line)
                    return
                }
            } else if run >= 3 && !(c == backtick && contains(u, backtick, j, e)) {
                fence = (c, run)
                out.fencedLines.insert(line)
                return
            }
        }
        if fence != nil {
            out.fencedLines.insert(line)
            return
        }

        // Título ATX: até 3 espaços de recuo, 1 a 6 #, espaço ou fim de linha.
        if i - s <= 3 && i < e && u[i] == hash {
            var j = i
            while j < e && u[j] == hash { j += 1 }
            let level = j - i
            if level <= 6 && (j == e || u[j] == space || u[j] == tab) {
                var text = string(u, j, e).trimmingCharacters(in: .whitespaces)
                if let closing = text.range(of: #"(^|\s+)#+$"#, options: .regularExpression) {
                    text.removeSubrange(closing)
                }
                out.headings.append(MarkdownHeading(level: level, text: text, line: line,
                                                    range: NSRange(location: s, length: e - s)))
            }
        }

        // ID de bloco: "^id" no fim da linha.
        var k = e
        while k > s && (u[k - 1] == space || u[k - 1] == tab) { k -= 1 }
        let idEnd = k
        while k > s && isBlockIDChar(u[k - 1]) { k -= 1 }
        if idEnd > k && k > s && u[k - 1] == caret && (k - 1 == s || u[k - 2] == space || u[k - 2] == tab) {
            out.blockIDs[string(u, k, idEnd).lowercased()] = line
        }

        scanLinks(u, s, e, line, &out)
    }

    private static func scanLinks(_ u: [UInt16], _ s: Int, _ e: Int, _ line: Int, _ out: inout MarkdownOutline) {
        var i = s
        while i < e {
            let c = u[i]
            if c == backtick {
                // Código em linha: pula até uma sequência com o mesmo número de crases.
                var j = i
                while j < e && u[j] == backtick { j += 1 }
                let run = j - i
                var k = j
                var after = -1
                while k < e {
                    if u[k] == backtick {
                        var m = k
                        while m < e && u[m] == backtick { m += 1 }
                        if m - k == run { after = m; break }
                        k = m
                    } else {
                        k += 1
                    }
                }
                i = after >= 0 ? after : j
                continue
            }
            if c == open && i + 1 < e && u[i + 1] == open {
                var lastOpen = i
                var closeAt = -1
                var k = i + 2
                while k + 1 < e {
                    if u[k] == close && u[k + 1] == close { closeAt = k; break }
                    if u[k] == open && u[k + 1] == open { lastOpen = k }
                    k += 1
                }
                guard closeAt >= 0 else { return }
                let innerStart = lastOpen + 2
                let inner = string(u, innerStart, closeAt)
                if !inner.trimmingCharacters(in: .whitespaces).isEmpty {
                    let isEmbed = lastOpen > s && u[lastOpen - 1] == bang
                    let parts = parseInner(inner)
                    let location = isEmbed ? lastOpen - 1 : lastOpen
                    out.links.append(Wikilink(range: NSRange(location: location, length: closeAt + 2 - location),
                                              isEmbed: isEmbed, linkpath: parts.linkpath,
                                              subpath: parts.subpath, alias: parts.alias, line: line))
                }
                i = closeAt + 2
                continue
            }
            i += 1
        }
    }

    // MARK: - Utilidades

    private static func string(_ u: [UInt16], _ from: Int, _ to: Int) -> String {
        String(decoding: u[from..<to], as: UTF16.self)
    }

    private static func isBlank(_ u: [UInt16], _ from: Int, _ to: Int) -> Bool {
        var i = from
        while i < to {
            if u[i] != space && u[i] != tab { return false }
            i += 1
        }
        return true
    }

    private static func contains(_ u: [UInt16], _ c: UInt16, _ from: Int, _ to: Int) -> Bool {
        var i = from
        while i < to {
            if u[i] == c { return true }
            i += 1
        }
        return false
    }

    private static func isBlockIDChar(_ c: UInt16) -> Bool {
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45
    }
}
