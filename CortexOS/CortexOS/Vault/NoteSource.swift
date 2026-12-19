import Foundation

/// O arquivo da nota separado byte a byte: BOM opcional, bloco de frontmatter (com as cercas) e corpo.
/// `joined()` devolve exatamente o texto original quando nada mudou: é a base do teste de ida e volta.
nonisolated struct NoteSource: Sendable, Equatable {
    var hasBOM: Bool
    var frontmatter: Frontmatter?
    var body: String

    init(hasBOM: Bool = false, frontmatter: Frontmatter?, body: String) {
        self.hasBOM = hasBOM
        self.frontmatter = frontmatter
        self.body = body
    }

    /// Mesma regra do índice (`NoteText`): a primeira linha é `---` e há outra linha `---` depois.
    init(_ raw: String) {
        var raw = raw
        hasBOM = raw.hasPrefix("\u{FEFF}")
        if hasBOM { raw.removeFirst() }
        // `components` corta no "\n" mesmo dentro de "\r\n" (o "\r" fica na linha): nada se perde.
        let lines = raw.components(separatedBy: "\n")
        guard let first = lines.first, Frontmatter.isFence(first),
              let closing = lines.indices.dropFirst().first(where: { Frontmatter.isFence(lines[$0]) })
        else {
            frontmatter = nil
            body = raw
            return
        }
        frontmatter = Frontmatter(opening: first,
                                  lines: Array(lines[1..<closing]),
                                  closing: lines[closing],
                                  endsWithNewline: closing + 1 < lines.count)
        body = closing + 1 < lines.count ? lines[(closing + 1)...].joined(separator: "\n") : ""
    }

    func joined() -> String {
        var out = hasBOM ? "\u{FEFF}" : ""
        if let frontmatter {
            out += frontmatter.text
            // Frontmatter terminado sem quebra de linha e corpo novo: a quebra é necessária.
            if !frontmatter.endsWithNewline && !body.isEmpty { out += "\n" }
        }
        return out + body
    }

    /// Linha do arquivo (a partir de 0) onde o corpo começa.
    var bodyStartLine: Int {
        guard let frontmatter else { return 0 }
        return frontmatter.lines.count + 2
    }
}

/// O bloco YAML entre as cercas `---`, guardado linha a linha como está no arquivo.
///
/// As edições são cirúrgicas (regra 4): mudar uma propriedade troca só as linhas daquela chave;
/// ordem, aspas, `[a, b]`, comentários e todas as outras linhas ficam byte a byte iguais.
nonisolated struct Frontmatter: Sendable, Equatable {
    var opening: String
    var lines: [String]
    var closing: String
    var endsWithNewline: Bool

    static func isFence(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines) == "---"
    }

    /// Bloco novo, no formato que o app grava (`---` + linhas + `---` + quebra de linha).
    init(lines: [String]) {
        self.init(opening: "---", lines: lines, closing: "---", endsWithNewline: true)
    }

    init(opening: String, lines: [String], closing: String, endsWithNewline: Bool) {
        self.opening = opening
        self.lines = lines
        self.closing = closing
        self.endsWithNewline = endsWithNewline
    }

    var text: String {
        ([opening] + lines + [closing]).joined(separator: "\n") + (endsWithNewline ? "\n" : "")
    }

    var entries: [FrontmatterEntry] { FrontmatterEntry.parse(lines) }

    func entry(_ key: String) -> FrontmatterEntry? { entries.first { $0.key == key } }

    func value(_ key: String) -> FrontmatterValue? { entry(key)?.value }

    /// Texto de uma propriedade simples (`nil` se faltar, for lista ou for complexa).
    func text(_ key: String) -> String? {
        if case .text(let value) = self.value(key) { return value }
        return nil
    }

    /// Troca o valor de uma chave (só as linhas dela) ou acrescenta a chave no fim do bloco.
    /// Valores complexos (mapas, blocos `|`) não são editáveis: a chamada é ignorada.
    mutating func set(_ key: String, to value: FrontmatterValue) {
        if let entry = entry(key) {
            // Mesmo valor: nada é reescrito (nem aspas, nem espaços).
            guard entry.value != value, let replacement = entry.rendered(value) else { return }
            lines.replaceSubrange(entry.lineRange, with: replacement)
        } else {
            let ending = lines.first?.hasSuffix("\r") == true ? "\r" : ""
            lines.append(contentsOf: FrontmatterEntry.renderNew(key: key, value: value).map { $0 + ending })
        }
    }

    /// Apaga a chave (todas as linhas dela). Nada muda se ela não existe.
    mutating func remove(_ key: String) {
        guard let entry = entry(key) else { return }
        lines.removeSubrange(entry.lineRange)
    }

    /// Regra 5: ao salvar uma mudança, `updated` vira a data de hoje, se a nota já tiver o campo.
    /// Devolve `true` se mudou algo.
    @discardableResult
    mutating func touchUpdated(today: String) -> Bool {
        guard let entry = entry("updated") else { return false }
        switch entry.value {
        case .text(let current) where current == today: return false
        case .text, .empty:
            set("updated", to: .text(today))
            return true
        case .list, .complex:
            return false
        }
    }
}

/// Valor de uma propriedade, do jeito que o painel mostra e edita.
nonisolated enum FrontmatterValue: Sendable, Equatable {
    /// `chave:` sem valor.
    case empty
    /// Texto, data, número ou verdadeiro/falso (sem as aspas).
    case text(String)
    /// `[a, b]` ou itens `- a` nas linhas seguintes.
    case list([String])
    /// Mapas, blocos `|`/`>` e o que mais o app não edita: mostrado como texto e preservado.
    case complex(String)

    var isEditable: Bool {
        if case .complex = self { return false }
        return true
    }
}

/// Uma chave do frontmatter e as linhas que ela ocupa.
nonisolated struct FrontmatterEntry: Sendable, Equatable {
    enum Style: Sendable, Equatable {
        case plain, doubleQuoted, singleQuoted, flowList, blockList, empty, complex
    }

    let key: String
    let lineRange: Range<Int>
    let value: FrontmatterValue
    let style: Style
    /// `chave:` exatamente como está escrito.
    let keyPrefix: String
    /// Espaços entre os dois-pontos e o valor.
    let separator: String
    /// O que vem depois do valor na linha da chave (espaços e `# comentário`).
    let trailing: String
    /// Começo de cada item de lista em bloco (`  - `).
    let itemPrefix: String
    /// `"\r"` se a linha terminava em CRLF.
    let lineEnding: String

    // MARK: Leitura

    static func parse(_ lines: [String]) -> [FrontmatterEntry] {
        var entries: [FrontmatterEntry] = []
        var index = 0
        while index < lines.count {
            guard let (key, prefix, rest) = keyLine(lines[index]) else {
                index += 1
                continue
            }
            var end = index + 1
            while end < lines.count, isContinuation(lines[end]) { end += 1 }
            entries.append(make(key: key, prefix: prefix, rest: rest, lines: lines, range: index..<end))
            index = end
        }
        return entries
    }

    /// `chave: resto` no começo da linha (sem recuo, sem `#` nem `-`).
    private static func keyLine(_ line: String) -> (String, String, String)? {
        guard let first = line.first, first != " ", first != "\t", first != "#", first != "-" else { return nil }
        var index = line.startIndex
        while index < line.endIndex {
            if line[index] == ":" {
                let next = line.index(after: index)
                if next == line.endIndex || line[next] == " " || line[next] == "\t" || line[next] == "\r" {
                    let key = line[..<index].trimmingCharacters(in: .whitespaces)
                    guard !key.isEmpty else { return nil }
                    return (key, String(line[...index]), String(line[next...]))
                }
            }
            index = line.index(after: index)
        }
        return nil
    }

    private static func isContinuation(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        if first == " " || first == "\t" { return !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return line == "-" || line == "-\r" || line.hasPrefix("- ")
    }

    private static func make(key: String, prefix: String, rest: String, lines: [String],
                             range: Range<Int>) -> FrontmatterEntry {
        var rest = rest
        let lineEnding = rest.hasSuffix("\r") ? "\r" : ""
        if !lineEnding.isEmpty { rest.removeLast() }
        let separator = String(rest.prefix { $0 == " " || $0 == "\t" })
        let valueText = String(rest.dropFirst(separator.count))
        let continuation = lines[range].dropFirst().map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }

        func entry(_ value: FrontmatterValue, _ style: Style, trailing: String = "", itemPrefix: String = "- ")
            -> FrontmatterEntry {
            FrontmatterEntry(key: key, lineRange: range, value: value, style: style, keyPrefix: prefix,
                             separator: separator, trailing: trailing, itemPrefix: itemPrefix,
                             lineEnding: lineEnding)
        }
        let complex = entry(.complex(lines[range].joined(separator: "\n")), .complex)

        if !continuation.isEmpty {
            // Lista em bloco: só itens `- valor` simples.
            guard splitComment(valueText).value.isEmpty else { return complex }
            var items: [String] = []
            var itemPrefix: String?
            for line in continuation {
                let indent = line.prefix { $0 == " " || $0 == "\t" }
                let afterIndent = line.dropFirst(indent.count)
                guard afterIndent == "-" || afterIndent.hasPrefix("- ") else { return complex }
                let itemText = afterIndent.dropFirst(1).drop { $0 == " " }
                if itemPrefix == nil { itemPrefix = String(line.prefix(line.count - itemText.count)) }
                guard let item = YAMLScalar.parse(String(itemText)), !item.isComplex else { return complex }
                items.append(item.text)
            }
            return entry(.list(items), .blockList, trailing: splitComment(valueText).trailing,
                         itemPrefix: itemPrefix ?? "- ")
        }

        if valueText.isEmpty { return entry(.empty, .empty) }
        if valueText.hasPrefix("[") {
            guard let (items, trailing) = YAMLScalar.parseFlowList(valueText) else { return complex }
            return entry(.list(items), .flowList, trailing: trailing)
        }
        guard let scalar = YAMLScalar.parse(valueText), !scalar.isComplex else { return complex }
        if scalar.text.isEmpty && scalar.style == .plain { return entry(.empty, .empty, trailing: scalar.trailing) }
        let style: Style = switch scalar.style {
        case .plain: .plain
        case .doubleQuoted: .doubleQuoted
        case .singleQuoted: .singleQuoted
        }
        return entry(.text(scalar.text), style, trailing: scalar.trailing)
    }

    /// Separa `valor  # comentário` (o `#` precisa de espaço antes).
    static func splitComment(_ text: String) -> (value: String, trailing: String) {
        var previousIsSpace = false
        for index in text.indices {
            let char = text[index]
            if char == "#" && previousIsSpace {
                var valueEnd = index
                while valueEnd > text.startIndex, text[text.index(before: valueEnd)] == " " ||
                        text[text.index(before: valueEnd)] == "\t" {
                    valueEnd = text.index(before: valueEnd)
                }
                return (String(text[..<valueEnd]), String(text[valueEnd...]))
            }
            previousIsSpace = char == " " || char == "\t"
        }
        let trimmed = text.replacingOccurrences(of: "[ \t]+$", with: "", options: .regularExpression)
        return (trimmed, String(text.dropFirst(trimmed.count)))
    }

    // MARK: Escrita

    /// Linhas novas desta chave com o valor trocado, no estilo que ela já tinha.
    func rendered(_ newValue: FrontmatterValue) -> [String]? {
        guard style != .complex else { return nil }
        let sep = separator.isEmpty ? " " : separator
        switch newValue {
        case .complex:
            return nil
        case .empty:
            let quoted = style == .doubleQuoted ? "\"\"" : style == .singleQuoted ? "''" : ""
            if quoted.isEmpty && trailing.isEmpty { return [keyPrefix + lineEnding] }
            return [keyPrefix + sep + quoted + trailing + lineEnding]
        case .text(let text):
            let scalar: String = switch style {
            case .doubleQuoted: YAMLScalar.doubleQuoted(text)
            case .singleQuoted: YAMLScalar.singleQuoted(text)
            default: YAMLScalar.plainOrQuoted(text, flow: false)
            }
            if text.isEmpty && style != .doubleQuoted && style != .singleQuoted {
                return rendered(.empty)
            }
            return [keyPrefix + sep + scalar + trailing + lineEnding]
        case .list(let items):
            if style == .blockList && !items.isEmpty {
                let head = keyPrefix + (trailing.isEmpty ? "" : trailing) + lineEnding
                return [head] + items.map { itemPrefix + YAMLScalar.plainOrQuoted($0, flow: false) + lineEnding }
            }
            return [keyPrefix + sep + YAMLScalar.flowList(items) + trailing + lineEnding]
        }
    }

    /// Chave que ainda não existe: `chave: valor` (listas como `[a, b]`).
    static func renderNew(key: String, value: FrontmatterValue) -> [String] {
        switch value {
        case .empty, .complex: ["\(key):"]
        case .text(let text): text.isEmpty ? ["\(key):"] : ["\(key): " + YAMLScalar.plainOrQuoted(text, flow: false)]
        case .list(let items): ["\(key): " + YAMLScalar.flowList(items)]
        }
    }
}

/// O pedaço de YAML que o frontmatter do vault usa: escalares simples, com aspas e listas `[a, b]`.
nonisolated enum YAMLScalar {
    enum Style: Sendable { case plain, doubleQuoted, singleQuoted }

    struct Parsed {
        var text: String
        var style: Style
        var trailing: String
        var isComplex = false
    }

    /// Um escalar seguido, talvez, de comentário. `nil` se as aspas não fecham.
    static func parse(_ text: String) -> Parsed? {
        if text.hasPrefix("\"") {
            var result = ""
            var index = text.index(after: text.startIndex)
            while index < text.endIndex {
                let char = text[index]
                if char == "\\" {
                    let next = text.index(after: index)
                    guard next < text.endIndex else { return nil }
                    switch text[next] {
                    case "n": result.append("\n")
                    case "t": result.append("\t")
                    case "\"": result.append("\"")
                    case "\\": result.append("\\")
                    case "/": result.append("/")
                    default: result.append("\\"); result.append(text[next])
                    }
                    index = text.index(after: next)
                } else if char == "\"" {
                    let rest = String(text[text.index(after: index)...])
                    guard rest.allSatisfy({ $0 == " " || $0 == "\t" }) || isComment(rest) else { return nil }
                    return Parsed(text: result, style: .doubleQuoted, trailing: rest)
                } else {
                    result.append(char)
                    index = text.index(after: index)
                }
            }
            return nil
        }
        if text.hasPrefix("'") {
            var result = ""
            var index = text.index(after: text.startIndex)
            while index < text.endIndex {
                let char = text[index]
                if char == "'" {
                    let next = text.index(after: index)
                    if next < text.endIndex && text[next] == "'" {
                        result.append("'")
                        index = text.index(after: next)
                        continue
                    }
                    let rest = String(text[next...])
                    guard rest.allSatisfy({ $0 == " " || $0 == "\t" }) || isComment(rest) else { return nil }
                    return Parsed(text: result, style: .singleQuoted, trailing: rest)
                }
                result.append(char)
                index = text.index(after: index)
            }
            return nil
        }
        let (value, trailing) = FrontmatterEntry.splitComment(text)
        let complex = value.hasPrefix("{") || value.hasPrefix("[") || value.hasPrefix("|") || value.hasPrefix(">")
            || value.hasPrefix("&") || value.hasPrefix("*") || value.hasPrefix("!")
        return Parsed(text: value, style: .plain, trailing: trailing, isComplex: complex)
    }

    private static func isComment(_ rest: String) -> Bool {
        let trimmed = rest.drop { $0 == " " || $0 == "\t" }
        return trimmed.hasPrefix("#") && trimmed.count < rest.count
    }

    /// `[a, "b, c", 'd']` → itens e o que sobra depois do `]`. `nil` se não for uma lista simples.
    static func parseFlowList(_ text: String) -> ([String], String)? {
        var items: [String] = []
        var current = ""
        var quote: Character?
        var index = text.index(after: text.startIndex)
        var sawContent = false
        func finishItem() -> Bool {
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            current = ""
            if trimmed.isEmpty { return !sawContent }
            guard let parsed = parse(trimmed), !parsed.isComplex, parsed.trailing.isEmpty || parsed.style != .plain
            else { return false }
            items.append(parsed.text)
            return true
        }
        while index < text.endIndex {
            let char = text[index]
            if let open = quote {
                current.append(char)
                if char == open {
                    let next = text.index(after: index)
                    if open == "'" && next < text.endIndex && text[next] == "'" {
                        current.append("'")
                        index = text.index(after: next)
                        continue
                    }
                    quote = nil
                } else if char == "\\" && open == "\"" {
                    let next = text.index(after: index)
                    if next < text.endIndex { current.append(text[next]); index = text.index(after: next); continue }
                }
            } else if char == "\"" || char == "'" {
                quote = char
                current.append(char)
                sawContent = true
            } else if char == "[" || char == "{" {
                return nil  // listas e mapas aninhados: complexo
            } else if char == "," {
                guard finishItem() else { return nil }
                sawContent = true
            } else if char == "]" {
                if !current.trimmingCharacters(in: .whitespaces).isEmpty { sawContent = true }
                guard finishItem() else { return nil }
                let rest = String(text[text.index(after: index)...])
                guard rest.allSatisfy({ $0 == " " || $0 == "\t" }) || isComment(rest) else { return nil }
                return (items, rest)
            } else {
                current.append(char)
                if char != " " && char != "\t" { sawContent = true }
            }
            index = text.index(after: index)
        }
        return nil
    }

    static func doubleQuoted(_ text: String) -> String {
        var out = "\""
        for char in text {
            switch char {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            default: out.append(char)
            }
        }
        return out + "\""
    }

    static func singleQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// Sem aspas quando o YAML lê o texto igual; com aspas duplas quando precisa.
    static func plainOrQuoted(_ text: String, flow: Bool) -> String {
        needsQuotes(text, flow: flow) ? doubleQuoted(text) : text
    }

    static func needsQuotes(_ text: String, flow: Bool) -> Bool {
        guard let first = text.first, let last = text.last else { return true }
        if first == " " || last == " " || first == "\t" || last == "\t" { return true }
        if "-?:,[]{}#&*!|>'\"%@`".contains(first) {
            // `-1`, `-x`: só um traço seguido de espaço vira item de lista.
            if first == "-", text.count > 1, text.dropFirst().first != " " { } else { return true }
        }
        if text.contains(": ") || text.contains(" #") || last == ":" || text.contains("\n") || text.contains("\t") {
            return true
        }
        if flow && text.contains(where: { ",[]{}".contains($0) }) { return true }
        return false
    }

    static func flowList(_ items: [String]) -> String {
        "[" + items.map { plainOrQuoted($0, flow: true) }.joined(separator: ", ") + "]"
    }
}
