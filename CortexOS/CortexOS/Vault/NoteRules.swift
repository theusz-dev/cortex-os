import Foundation

/// Datas no formato do vault (`AAAA-MM-DD`, fuso do Mac).
nonisolated enum VaultDate {
    static func string(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        MomentFormat.format("YYYY-MM-DD", date: date, timeZone: timeZone)
    }

    static func parse(_ text: String) -> Date? {
        let parts = text.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, let year = Int(parts[0]), let month = Int(parts[1]),
              let day = Int(parts[2]), (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        var components = DateComponents(year: year, month: month, day: day, hour: 12)
        components.timeZone = .current
        return Calendar(identifier: .gregorian).date(from: components)
    }
}

/// Regra 7 (do AGENTS.md do vault): Unicode NFC, sem `? : * " < > |` e sem emoji no nome.
nonisolated enum FileNameRules {
    static let forbidden: Set<Character> = ["?", ":", "*", "\"", "<", ">", "|", "/", "\\", "#", "^", "[", "]"]

    /// Nome limpo (NFC, sem espaços nas pontas) ou o motivo da recusa.
    static func validate(_ title: String) -> Result<String, FileNameError> {
        let name = VaultPath.nfc(title.trimmingCharacters(in: .whitespacesAndNewlines))
        if name.isEmpty { return .failure(.empty) }
        if name.hasPrefix(".") { return .failure(.leadingDot) }
        let bad = name.filter { forbidden.contains($0) }
        if !bad.isEmpty {
            let listed = Set(bad).sorted().map { String($0) }.joined(separator: " ")
            return .failure(.forbiddenCharacters(listed))
        }
        if name.contains(where: { $0.isNewline }) { return .failure(.forbiddenCharacters("quebra de linha")) }
        if containsEmoji(name) { return .failure(.emoji) }
        if name.utf8.count > 240 { return .failure(.tooLong) }
        return .success(name)
    }

    static func containsEmoji(_ text: String) -> Bool {
        for char in text {
            let scalars = char.unicodeScalars
            if scalars.contains(where: { $0.properties.isEmojiPresentation }) { return true }
            if scalars.contains(where: { $0.value == 0xFE0F }) && scalars.contains(where: { $0.properties.isEmoji }) {
                return true
            }
            if scalars.contains(where: { (0x1F000...0x1FAFF).contains($0.value) || (0x2600...0x27BF).contains($0.value) }) {
                return true
            }
        }
        return false
    }
}

nonisolated enum FileNameError: Error, Equatable, LocalizedError {
    case empty, leadingDot, emoji, tooLong
    case forbiddenCharacters(String)

    var errorDescription: String? {
        switch self {
        case .empty: "Dê um nome à nota."
        case .leadingDot: "O nome não pode começar com ponto."
        case .emoji: "Sem emoji no nome do arquivo: ele pode ir no título # dentro da nota."
        case .tooLong: "O nome está longo demais."
        case .forbiddenCharacters(let chars): "O nome não pode ter \(chars). (? : * \" < > | / \\ # ^ [ ] ficam de fora)"
        }
    }
}

/// Regra 6: no template, só `{{title}}`, `{{date}}` e `{{date:FORMATO}}` são trocados.
/// Qualquer outra chave (`{{VARIAVEL}}`, `{{time}}`…) fica intacta.
nonisolated enum TemplateRenderer {
    static func render(_ template: String, title: String, date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            out += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].range(of: "}}") else {
                rest = rest[open.lowerBound...]
                break
            }
            let inner = rest[open.upperBound..<close.lowerBound]
            if let replacement = replacement(for: String(inner), title: title, date: date, timeZone: timeZone) {
                out += replacement
            } else {
                out += rest[open.lowerBound..<close.upperBound]
            }
            rest = rest[close.upperBound...]
        }
        return out + rest
    }

    private static func replacement(for inner: String, title: String, date: Date, timeZone: TimeZone) -> String? {
        let trimmed = inner.trimmingCharacters(in: .whitespaces)
        if trimmed == "title" { return title }
        if trimmed == "date" { return MomentFormat.format("YYYY-MM-DD", date: date, timeZone: timeZone) }
        if trimmed.hasPrefix("date:") {
            let format = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            return MomentFormat.format(format.isEmpty ? "YYYY-MM-DD" : format, date: date, timeZone: timeZone)
        }
        return nil
    }
}

/// O subconjunto dos formatos do moment.js (usado pelos templates do Obsidian) que faz sentido em nomes e datas.
nonisolated enum MomentFormat {
    private static let tokens = ["YYYY", "YY", "MMMM", "MMM", "MM", "M", "DD", "D", "dddd", "ddd",
                                 "HH", "H", "hh", "h", "mm", "m", "ss", "s", "A", "a"]

    static func format(_ format: String, date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: date)
        let locale = Locale(identifier: "pt_BR")
        func name(_ pattern: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateFormat = pattern
            return formatter.string(from: date)
        }
        func pad(_ value: Int?, _ width: Int) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        var out = ""
        var index = format.startIndex
        while index < format.endIndex {
            if format[index] == "[", let close = format[index...].firstIndex(of: "]") {
                out += format[format.index(after: index)..<close]
                index = format.index(after: close)
                continue
            }
            guard let token = tokens.first(where: { format[index...].hasPrefix($0) }) else {
                out.append(format[index])
                index = format.index(after: index)
                continue
            }
            let hour = c.hour ?? 0
            let piece: String = switch token {
            case "YYYY": pad(c.year, 4)
            case "YY": String(pad(c.year, 4).suffix(2))
            case "MMMM": name("MMMM")
            case "MMM": name("MMM")
            case "MM": pad(c.month, 2)
            case "M": String(c.month ?? 0)
            case "DD": pad(c.day, 2)
            case "D": String(c.day ?? 0)
            case "dddd": name("EEEE")
            case "ddd": name("EEE")
            case "HH": pad(hour, 2)
            case "H": String(hour)
            case "hh": pad(hour % 12 == 0 ? 12 : hour % 12, 2)
            case "h": String(hour % 12 == 0 ? 12 : hour % 12)
            case "mm": pad(c.minute, 2)
            case "m": String(c.minute ?? 0)
            case "ss": pad(c.second, 2)
            case "s": String(c.second ?? 0)
            case "A": hour < 12 ? "AM" : "PM"
            default: hour < 12 ? "am" : "pm"
            }
            out += piece
            index = format.index(index, offsetBy: token.count)
        }
        return out
    }
}

/// Contrato do vault (seção 🧾 da especificação; fonte: `scripts/validate_cortex.py`).
nonisolated enum VaultContract {
    static let types = ["diary", "study", "study_week", "book", "project", "task", "idea", "prompt", "moc",
                        "area", "tool", "inbox", "guide"]
    /// Existem no vault, fora da lista: o app só avisa.
    static let toleratedTypes = ["instruction", "reference"]

    static let genericStatus = ["seed", "active", "paused", "done", "archived"]

    /// Valores fechados de uma chave para o tipo da nota (`nil`: texto livre).
    static func allowedValues(key: String, type: String?, path: String) -> [String]? {
        switch key {
        case "type":
            return types
        case "status":
            switch type {
            case "project": return ["active", "paused", "planned", "done", "archived"]
            case "idea": return ["seed", "shaping", "validated", "promoted", "dropped"]
            case "task": return ["To Do", "In Progress", "To review", "Done"]
            case "prompt": return genericStatus + ["promoted"]
            case "diary": return nil
            default: return genericStatus
            }
        case "priority":
            return type == "project" || type == "task" ? ["p1", "p2", "p3"] : nil
        case "category":
            return type == "idea" ? ["product", "lab", "tool", "portfolio"] : nil
        case "effort":
            return type == "idea" ? ["s", "m", "l"] : nil
        case "impact":
            return type == "idea" ? ["low", "med", "high"] : nil
        case "origem":
            return type == "study" ? ["proprio", "ipad", "livro", "video", "referencia_ia"] : nil
        case "dominio_pessoal":
            return type == "study" ? ["referencia", "em_estudo", "praticado", "validado"] : nil
        default:
            return nil
        }
    }

    /// Campos que o tipo exige (além do próprio `type`).
    static func requiredKeys(type: String?, path: String) -> [String] {
        guard let type, types.contains(type), type != "diary" else { return [] }
        var keys = ["status"]
        switch type {
        case "idea": keys += ["category", "effort", "impact"]
        case "task": keys += ["project"]
        case "study" where path.hasPrefix("3. Recursos/"): keys += ["origem", "dominio_pessoal"]
        default: break
        }
        return keys
    }

    /// Regra 11: avisos do painel. Nunca impedem o salvamento.
    static func warnings(for frontmatter: Frontmatter, path: String) -> [String] {
        let type = frontmatter.text("type")
        var warnings: [String] = []
        if path.hasPrefix("2. Areas/Diary/") { return [] }  // o Diário tem schema próprio: sem validação na v1
        switch type {
        case nil:
            warnings.append("Falta o campo type.")
        case let type? where toleratedTypes.contains(type):
            warnings.append("type: \(type) não está na lista do contrato.")
        case let type? where !types.contains(type):
            warnings.append("type: \(type) não é um tipo válido.")
        default:
            break
        }
        for key in requiredKeys(type: type, path: path) {
            switch frontmatter.value(key) {
            case nil: warnings.append("Falta o campo \(key).")
            case .empty?: warnings.append("O campo \(key) está vazio.")
            case .text(let value)? where value.trimmingCharacters(in: .whitespaces).isEmpty:
                warnings.append("O campo \(key) está vazio.")
            default: break
            }
        }
        for entry in frontmatter.entries where entry.key != "type" {
            guard case .text(let value) = entry.value,
                  let allowed = allowedValues(key: entry.key, type: type, path: path), !allowed.contains(value)
            else { continue }
            warnings.append("\(entry.key): \(value) está fora da lista (\(allowed.joined(separator: ", "))).")
        }
        return warnings
    }

    /// `type` sugerido pela pasta, para "Adicionar propriedades".
    static func suggestedType(for path: String) -> String? {
        if path.hasPrefix("0. Inbox/") { return "inbox" }
        if path.hasPrefix("1. Projetos/Tasks/") { return "task" }
        if path.hasPrefix("1. Projetos/_Ideias/") { return "idea" }
        if path.hasPrefix("3. Recursos/Ferramentas/Prompts/") { return "prompt" }
        if path.hasPrefix("3. Recursos/") { return "study" }
        if path.hasPrefix("2. Areas/Diary/") { return "diary" }
        return nil
    }

    /// Template preferido de cada tipo, quando há mais de um.
    static let preferredTemplate = ["study": "Estudo - Conceito.md", "diary": "Diary - Dia.md"]
}
