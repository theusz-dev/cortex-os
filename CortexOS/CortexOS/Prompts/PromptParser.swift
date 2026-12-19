import Foundation

/// Um `{{NOME}}` do bloco do prompt: vira um campo do formulário antes de copiar.
nonisolated struct PromptVariable: Sendable, Equatable, Identifiable {
    let name: String
    /// Da seção `## 🔧 Variáveis / Substituições`, linha `` - `{{NOME}}` — descrição ``.
    let description: String?

    var id: String { name }
}

/// O prompt de uma nota: o conteúdo do bloco, sem as cercas, e as variáveis dele.
nonisolated struct PromptBlock: Sendable, Equatable {
    let text: String
    let variables: [PromptVariable]
    /// Sem cerca de fechamento: como no CommonMark (e no Obsidian), o bloco vai até o fim da nota.
    var isUnclosed = false

    /// Troca cada `{{NOME}}` pelo valor do campo. Um nome sem valor (ou com valor vazio) fica como está.
    func filled(_ values: [String: String]) -> String {
        PromptParser.replacingVariables(in: text) { values[$0] }
    }
}

/// Por que uma nota `type: prompt` não tem o que copiar.
nonisolated enum PromptProblem: Error, Sendable, Equatable {
    case noSection
    case noCodeBlock

    var message: String {
        switch self {
        case .noSection: "A nota não tem uma seção cujo título contém “📋 Prompt”."
        case .noCodeBlock: "A seção “📋 Prompt” não tem um bloco de código."
        }
    }
}

/// Extração do prompt (seção 3 da especificação), lendo o Markdown linha a linha como o CommonMark:
/// - o prompt é o primeiro bloco de código cercado dentro da seção cujo título contém `📋 Prompt`;
/// - a seção vai até o próximo título do mesmo nível ou acima; títulos dentro de blocos de código não contam;
/// - o bloco fecha numa cerca do mesmo caractere com pelo menos o mesmo tamanho da abertura, sem mais nada
///   na linha, então blocos internos com cercas menores ficam dentro do prompt;
/// - sem cerca de fechamento, o bloco vai até o fim da nota (e o app avisa).
///
/// Só os títulos `#` (ATX) contam; os sublinhados com `===`/`---` (setext) ficam de fora.
nonisolated enum PromptParser {
    static let sectionMarker = "📋 Prompt"

    static func extract(fromBody body: String) -> Result<PromptBlock, PromptProblem> {
        let lines = body.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        let headings = self.headings(in: lines)
        guard let section = headings.firstIndex(where: { normalized($0.text).contains(sectionMarker) }) else {
            return .failure(.noSection)
        }
        let start = headings[section].line + 1
        let end = sectionEnd(after: section, headings: headings, lineCount: lines.count)
        var index = start
        while index < end {
            guard let fence = Fence(opening: lines[index]) else {
                index += 1
                continue
            }
            var content: [String] = []
            var line = index + 1
            // A quebra de linha no fim do arquivo não é uma linha a mais do bloco.
            let lastLine = lines.last == "" ? lines.count - 1 : lines.count
            var closed = false
            while line < lastLine {
                if fence.isClosed(by: lines[line]) {
                    closed = true
                    break
                }
                content.append(fence.stripIndent(lines[line]))
                line += 1
            }
            let text = content.joined(separator: "\n")
            let descriptions = self.descriptions(lines: lines, headings: headings)
            return .success(PromptBlock(text: text, variables: variables(in: text).map {
                PromptVariable(name: $0, description: descriptions[$0])
            }, isUnclosed: !closed))
        }
        return .failure(.noCodeBlock)
    }

    // MARK: Variáveis

    /// Nomes dos `{{NOME}}` do texto, na ordem em que aparecem, sem repetir.
    static func variables(in text: String) -> [String] {
        var names: [String] = []
        var seen: Set<String> = []
        forEachPlaceholder(in: text) { name, _ in
            if seen.insert(name).inserted { names.append(name) }
        }
        return names
    }

    static func replacingVariables(in text: String, with value: (String) -> String?) -> String {
        var out = ""
        var last = text.startIndex
        forEachPlaceholder(in: text) { name, range in
            guard let replacement = value(name) else { return }
            out += text[last..<range.lowerBound]
            out += replacement
            last = range.upperBound
        }
        return out + text[last...]
    }

    /// `{{` + nome + `}}`, o nome sem chaves nem quebra de linha; espaços nas pontas não contam.
    private static func forEachPlaceholder(in text: String, _ body: (String, Range<String.Index>) -> Void) {
        var search = text.startIndex
        while let open = text.range(of: "{{", range: search..<text.endIndex) {
            guard let close = text.range(of: "}}", range: open.upperBound..<text.endIndex) else { return }
            let inner = text[open.upperBound..<close.lowerBound]
            if inner.contains(where: { $0 == "{" || $0 == "}" || $0.isNewline }) {
                // `{{{X}}` e afins: a variável começa na última abertura antes do fechamento.
                search = text.index(after: open.lowerBound)
                continue
            }
            let name = inner.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { body(name, open.lowerBound..<close.upperBound) }
            search = close.upperBound
        }
    }

    /// Descrições da seção de variáveis: título com “Variáveis” (com ou sem acento e emoji).
    static func descriptions(lines: [String], headings: [Heading]) -> [String: String] {
        guard let section = headings.firstIndex(where: {
            normalized($0.text).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .contains("variaveis")
        }) else { return [:] }
        var result: [String: String] = [:]
        var fence: Fence?
        for line in lines[(headings[section].line + 1)..<sectionEnd(after: section, headings: headings, lineCount: lines.count)] {
            if let open = fence {
                if open.isClosed(by: line) { fence = nil }
                continue
            }
            if let opening = Fence(opening: line) {
                fence = opening
                continue
            }
            if let (name, description) = descriptionLine(line), result[name] == nil {
                result[name] = description
            }
        }
        return result
    }

    /// `` - `{{NOME}}` — descrição `` (também com `–`, `-` ou `:`, e com `*` ou `+` no lugar do `-`).
    static func descriptionLine(_ line: String) -> (String, String?)? {
        var rest = line.drop { $0 == " " || $0 == "\t" }
        guard let bullet = rest.first, "-*+".contains(bullet) else { return nil }
        rest = rest.dropFirst()
        guard rest.first == " " || rest.first == "\t" else { return nil }
        rest = rest.drop { $0 == " " || $0 == "\t" }
        guard rest.hasPrefix("`{{"), let close = rest.range(of: "}}`") else { return nil }
        let name = rest[rest.index(rest.startIndex, offsetBy: 3)..<close.lowerBound].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains(where: { "{}`".contains($0) }) else { return nil }
        var description = rest[close.upperBound...].trimmingCharacters(in: .whitespaces)
        if let dash = description.first, "—–-:".contains(dash) {
            description = String(description.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return (name, description.isEmpty ? nil : description)
    }

    // MARK: Títulos e cercas

    struct Heading: Equatable {
        let line: Int
        let level: Int
        let text: String
    }

    /// Títulos ATX fora dos blocos de código cercados.
    static func headings(in lines: [String]) -> [Heading] {
        var result: [Heading] = []
        var fence: Fence?
        for (index, line) in lines.enumerated() {
            if let open = fence {
                if open.isClosed(by: line) { fence = nil }
                continue
            }
            if let opening = Fence(opening: line) {
                fence = opening
                continue
            }
            if let heading = heading(line, at: index) { result.append(heading) }
        }
        return result
    }

    private static func heading(_ line: String, at index: Int) -> Heading? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        let level = rest.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let after = rest.dropFirst(level)
        guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
        var text = after.trimmingCharacters(in: .whitespaces)
        // `## Título ##`: a sequência final de # sai, se vier depois de um espaço.
        let closing = text.reversed().prefix { $0 == "#" }.count
        if closing > 0 {
            let head = text.dropLast(closing)
            if head.isEmpty || head.last == " " || head.last == "\t" {
                text = head.trimmingCharacters(in: .whitespaces)
            }
        }
        return Heading(line: index, level: level, text: text)
    }

    private static func sectionEnd(after section: Int, headings: [Heading], lineCount: Int) -> Int {
        let level = headings[section].level
        return headings[(section + 1)...].first { $0.level <= level }?.line ?? lineCount
    }

    /// NFC e sem o seletor de variação do emoji (`📋️`), para comparar títulos.
    private static func normalized(_ text: String) -> String {
        // Por escalar: o seletor faz parte do mesmo caractere do emoji, e a busca por texto não o acharia.
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.precomposedStringWithCanonicalMapping.unicodeScalars.filter { $0 != "\u{FE0F}" })
        return String(scalars)
    }

    /// Cerca de bloco de código do CommonMark: até 3 espaços, 3 ou mais `` ` `` ou `~`.
    struct Fence: Equatable {
        let character: Character
        let length: Int
        let indent: Int

        init?(opening line: String) {
            let indent = line.prefix { $0 == " " }.count
            guard indent <= 3 else { return nil }
            let rest = line.dropFirst(indent)
            guard let character = rest.first, character == "`" || character == "~" else { return nil }
            let length = rest.prefix { $0 == character }.count
            guard length >= 3 else { return nil }
            // A informação depois da cerca de crases não pode ter crase (seria código na linha).
            if character == "`" && rest.dropFirst(length).contains("`") { return nil }
            self.character = character
            self.length = length
            self.indent = indent
        }

        func isClosed(by line: String) -> Bool {
            let indent = line.prefix { $0 == " " }.count
            guard indent <= 3 else { return false }
            let rest = line.dropFirst(indent)
            let length = rest.prefix { $0 == character }.count
            return length >= self.length && rest.dropFirst(length).allSatisfy { $0 == " " || $0 == "\t" }
        }

        /// Uma cerca recuada tira o mesmo recuo (no máximo) de cada linha do conteúdo.
        func stripIndent(_ line: String) -> String {
            String(line.dropFirst(min(indent, line.prefix { $0 == " " }.count)))
        }
    }
}
