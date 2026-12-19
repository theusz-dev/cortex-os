import Foundation

/// Nó do YAML de um `.base`.
nonisolated indirect enum YAMLNode: Sendable, Equatable {
    case null
    /// Escalar; `quoted` quando veio entre aspas (aí `true` é texto, não verdadeiro).
    case scalar(String, quoted: Bool)
    case list([YAMLNode])
    case map([YAMLPair])

    var text: String? {
        if case .scalar(let text, _) = self { return text }
        return nil
    }

    var pairs: [YAMLPair]? {
        if case .map(let pairs) = self { return pairs }
        if case .null = self { return [] }
        return nil
    }

    var items: [YAMLNode]? {
        if case .list(let items) = self { return items }
        if case .null = self { return [] }
        return nil
    }

    subscript(key: String) -> YAMLNode? { pairs?.first { $0.key == key }?.value }
}

nonisolated struct YAMLPair: Sendable, Equatable {
    let key: String
    let value: YAMLNode
}

nonisolated struct YAMLSyntaxError: Error, Equatable, CustomStringConvertible {
    let line: Int
    let reason: String
    var description: String { "sintaxe YAML na linha \(line) (\(reason))" }
}

/// O pedaço de YAML que os `.base` usam: mapas e listas em bloco, escalares simples ou entre aspas,
/// `{}`, `[]` e listas `[a, b]`. O resto (âncoras, blocos `|`, mapas em linha com conteúdo) é recusado
/// com a linha, e a Base mostra o aviso em vez de dados.
nonisolated enum BaseYAML {
    private struct Line {
        let number: Int
        let indent: Int
        let content: String
    }

    static func parse(_ text: String) throws -> YAMLNode {
        var lines: [Line] = []
        for (offset, raw) in text.components(separatedBy: "\n").enumerated() {
            var line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if offset == 0, line.hasPrefix("\u{FEFF}") { line.removeFirst() }
            let indent = line.prefix { $0 == " " }.count
            let rest = line.dropFirst(indent)
            if rest.first == "\t" { throw YAMLSyntaxError(line: offset + 1, reason: "tabulação no recuo") }
            let content = stripComment(String(rest))
            if content.isEmpty { continue }
            if content == "---" || content == "..." {
                throw YAMLSyntaxError(line: offset + 1, reason: "mais de um documento")
            }
            lines.append(Line(number: offset + 1, indent: indent, content: content))
        }
        guard let first = lines.first else { return .null }
        var index = 0
        let node = try parseBlock(lines, &index, indent: first.indent)
        if index < lines.count {
            throw YAMLSyntaxError(line: lines[index].number, reason: "recuo inesperado")
        }
        return node
    }

    // MARK: Blocos

    private static func isListItem(_ content: String) -> Bool {
        content == "-" || content.hasPrefix("- ")
    }

    private static func parseBlock(_ lines: [Line], _ index: inout Int, indent: Int) throws -> YAMLNode {
        if isListItem(lines[index].content) {
            return try parseList(lines, &index, indent: indent)
        }
        return try parseMap(lines, &index, indent: indent, firstContent: nil)
    }

    private static func parseList(_ lines: [Line], _ index: inout Int, indent: Int) throws -> YAMLNode {
        var items: [YAMLNode] = []
        while index < lines.count, lines[index].indent == indent, isListItem(lines[index].content) {
            let line = lines[index]
            let rest = String(line.content.dropFirst(1).drop { $0 == " " })
            index += 1
            if rest.isEmpty {
                items.append(try childBlock(lines, &index, parentIndent: indent, allowSameIndentList: false))
            } else if splitKey(rest) != nil, !rest.hasPrefix("\""), !rest.hasPrefix("'"), !rest.hasPrefix("[")
                        , !rest.hasPrefix("{") {
                // `- chave: valor` abre um mapa cujas chaves ficam alinhadas depois do `- `.
                let keyIndent = indent + (line.content.count - rest.count)
                items.append(try parseMap(lines, &index, indent: keyIndent, firstContent: (line.number, rest)))
            } else {
                items.append(try scalar(rest, line: line.number))
            }
        }
        return .list(items)
    }

    private static func parseMap(_ lines: [Line], _ index: inout Int, indent: Int,
                                 firstContent: (Int, String)?) throws -> YAMLNode {
        var pairs: [YAMLPair] = []
        var pending = firstContent
        while true {
            let number: Int
            let content: String
            if let first = pending {
                (number, content) = first
                pending = nil
            } else {
                guard index < lines.count, lines[index].indent == indent, !isListItem(lines[index].content) else { break }
                number = lines[index].number
                content = lines[index].content
                index += 1
            }
            guard let (key, rest) = splitKey(content) else {
                throw YAMLSyntaxError(line: number, reason: "esperava “chave: valor”")
            }
            if pairs.contains(where: { $0.key == key }) {
                throw YAMLSyntaxError(line: number, reason: "chave “\(key)” repetida")
            }
            let value: YAMLNode
            if rest.isEmpty {
                value = try childBlock(lines, &index, parentIndent: indent, allowSameIndentList: true)
            } else {
                value = try scalar(rest, line: number)
            }
            pairs.append(YAMLPair(key: key, value: value))
        }
        if index < lines.count, lines[index].indent > indent {
            throw YAMLSyntaxError(line: lines[index].number, reason: "recuo inesperado")
        }
        return .map(pairs)
    }

    /// Valor em bloco depois de `chave:` ou `-`: mais recuado, ou uma lista no mesmo recuo da chave.
    private static func childBlock(_ lines: [Line], _ index: inout Int, parentIndent: Int,
                                   allowSameIndentList: Bool) throws -> YAMLNode {
        guard index < lines.count else { return .null }
        let next = lines[index]
        if next.indent > parentIndent { return try parseBlock(lines, &index, indent: next.indent) }
        if allowSameIndentList, next.indent == parentIndent, isListItem(next.content) {
            return try parseList(lines, &index, indent: parentIndent)
        }
        return .null
    }

    // MARK: Linha

    /// `chave: resto` (a chave pode vir entre aspas).
    private static func splitKey(_ content: String) -> (String, String)? {
        if content.hasPrefix("\"") || content.hasPrefix("'") {
            guard let parsed = quotedPrefix(content), parsed.rest.hasPrefix(":") else { return nil }
            let after = parsed.rest.dropFirst()
            guard after.isEmpty || after.first == " " else { return nil }
            return (parsed.text, after.trimmingCharacters(in: .whitespaces))
        }
        var index = content.startIndex
        while index < content.endIndex {
            if content[index] == ":" {
                let next = content.index(after: index)
                if next == content.endIndex || content[next] == " " {
                    let key = content[..<index].trimmingCharacters(in: .whitespaces)
                    guard !key.isEmpty else { return nil }
                    return (key, content[next...].trimmingCharacters(in: .whitespaces))
                }
            }
            index = content.index(after: index)
        }
        return nil
    }

    private static func quotedPrefix(_ text: String) -> (text: String, rest: Substring)? {
        guard let quote = text.first, quote == "\"" || quote == "'" else { return nil }
        var result = ""
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let char = text[index]
            if quote == "\"" && char == "\\" {
                let next = text.index(after: index)
                guard next < text.endIndex else { return nil }
                switch text[next] {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                case "/": result.append("/")
                default: return nil
                }
                index = text.index(after: next)
                continue
            }
            if char == quote {
                let next = text.index(after: index)
                if quote == "'", next < text.endIndex, text[next] == "'" {
                    result.append("'")
                    index = text.index(after: next)
                    continue
                }
                return (result, text[next...])
            }
            result.append(char)
            index = text.index(after: index)
        }
        return nil
    }

    private static func scalar(_ text: String, line: Int) throws -> YAMLNode {
        if text.hasPrefix("\"") || text.hasPrefix("'") {
            guard let parsed = quotedPrefix(text), parsed.rest.allSatisfy({ $0 == " " }) else {
                throw YAMLSyntaxError(line: line, reason: "aspas sem fechar")
            }
            return .scalar(parsed.text, quoted: true)
        }
        if text == "{}" { return .map([]) }
        if text == "[]" { return .list([]) }
        if text.hasPrefix("[") {
            guard let (items, rest) = YAMLScalar.parseFlowList(text), rest.allSatisfy({ $0 == " " }) else {
                throw YAMLSyntaxError(line: line, reason: "lista em linha")
            }
            return .list(items.map { .scalar($0, quoted: false) })
        }
        if let first = text.first, "{|>&*!%@`".contains(first) {
            throw YAMLSyntaxError(line: line, reason: "“\(first)” não suportado")
        }
        if ["null", "Null", "NULL", "~"].contains(text) { return .null }
        return .scalar(text, quoted: false)
    }

    /// Tira `# comentário` (o `#` precisa de espaço antes e não pode estar entre aspas).
    private static func stripComment(_ text: String) -> String {
        var quote: Character?
        var previous: Character = " "
        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            if let open = quote {
                if char == open { quote = nil }
                if open == "\"" && char == "\\" {
                    index = text.index(after: index)
                    if index < text.endIndex { index = text.index(after: index) }
                    previous = " "
                    continue
                }
            } else if char == "\"" || char == "'" {
                if previous == " " || previous == "[" || previous == "," || previous == "{" || previous == ":"
                    || previous == "-" { quote = char }
            } else if char == "#" && (previous == " " || previous == "\t") {
                return String(text[..<index]).trimmingCharacters(in: .whitespaces)
            }
            previous = char
            index = text.index(after: index)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
