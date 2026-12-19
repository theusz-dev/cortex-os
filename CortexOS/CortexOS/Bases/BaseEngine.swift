import Foundation

/// Valor de uma propriedade como as Bases o veem (o tipo vem do YAML: `true` sem aspas é verdadeiro,
/// `"true"` é texto).
nonisolated enum BaseValue: Sendable, Equatable {
    case missing
    case text(String)
    case number(Double, String)
    case bool(Bool)
    case list([String])
    case complex(String)

    init(_ entry: FrontmatterEntry) {
        switch entry.value {
        case .empty:
            self = .missing
        case .list(let items):
            self = .list(items)
        case .complex(let raw):
            self = .complex(raw)
        case .text(let text):
            guard entry.style == .plain else {
                self = .text(text)
                return
            }
            switch text {
            case "true", "True", "TRUE": self = .bool(true)
            case "false", "False", "FALSE": self = .bool(false)
            case "null", "Null", "NULL", "~": self = .missing
            default:
                if text.wholeMatch(of: /[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?/) != nil, let number = Double(text) {
                    self = .number(number, text)
                } else {
                    self = .text(text)
                }
            }
        }
    }

    var kindName: String {
        switch self {
        case .missing: "vazio"
        case .text: "texto"
        case .number: "número"
        case .bool: "verdadeiro/falso"
        case .list: "lista"
        case .complex: "valor complexo"
        }
    }

    /// Texto para a célula da tabela e o card.
    var display: String {
        switch self {
        case .missing: ""
        case .text(let text): Self.linkText(text)
        case .number(_, let raw): raw
        case .bool(let value): value ? "sim" : "não"
        case .list(let items): items.map(Self.linkText).joined(separator: ", ")
        case .complex(let raw): raw
        }
    }

    /// `[[Nota|Apelido]]` → `Apelido`; `[[Pasta/Nota]]` → `Nota`. O resto fica como está.
    static func linkText(_ text: String) -> String {
        guard text.hasPrefix("[["), text.hasSuffix("]]"), text.count > 4 else { return text }
        let inner = String(text.dropFirst(2).dropLast(2))
        if let bar = inner.firstIndex(of: "|") { return String(inner[inner.index(after: bar)...]) }
        let target = inner.split(separator: "#", maxSplits: 1).first.map(String.init) ?? inner
        return VaultPath.displayName(target)
    }

    /// O link `[[…]]` de um valor de texto, se houver (para abrir a nota a partir da célula).
    var linkTarget: String? {
        guard case .text(let text) = self, text.hasPrefix("[["), text.hasSuffix("]]"), text.count > 4 else { return nil }
        let inner = text.dropFirst(2).dropLast(2)
        return String(inner.split(separator: "|", maxSplits: 1).first ?? inner)
    }
}

/// Um arquivo do vault como as Bases o veem.
nonisolated struct BaseRecord: Sendable, Equatable, Identifiable {
    let path: String
    let properties: [String: BaseValue]
    /// Data de criação do arquivo (desempate do Base Board).
    let created: Date?

    var id: String { path }
    /// `file.name` das Bases: o nome com a extensão.
    var fileName: String { VaultPath.name(path) }
    var displayName: String { VaultPath.displayName(path) }

    init(path: String, properties: [String: BaseValue] = [:], created: Date? = nil) {
        self.path = path
        self.properties = properties
        self.created = created
    }

    func value(_ property: BaseProperty) -> BaseValue {
        switch property {
        case .fileName: .text(fileName)
        case .note(let name): properties[name] ?? .missing
        }
    }

    /// `tags` (ou `tag`) do frontmatter, sem o `#`, como o Base Board mostra nos cards.
    var tags: [String] {
        let value = properties["tags"] ?? properties["tag"] ?? .missing
        let raw: [String] = switch value {
        case .list(let items): items
        case .text(let text): text.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        default: []
        }
        return raw.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
    }
}

/// Resultado de um filtro para um arquivo. `unknown` quando o app não sabe dizer o que o Obsidian faria
/// (por exemplo, comparar uma lista com texto): a visão mostra o aviso, nunca um palpite.
nonisolated enum BaseTruth: Sendable, Equatable {
    case yes
    case no
    case unknown(Set<String>)
}

/// Uma visão calculada: as linhas na ordem da visão, ou só os avisos.
nonisolated struct BaseViewResult: Sendable, Equatable, Identifiable {
    let view: BaseViewDefinition
    let warnings: [String]
    let rows: [BaseRecord]

    var id: Int { view.index }
}

/// Coluna do kanban (Base Board).
nonisolated struct BaseColumn: Sendable, Equatable, Identifiable {
    let name: String
    /// O que gravar na propriedade ao soltar um card aqui (`nil` na coluna "(No value)").
    let value: FrontmatterValue?
    let cards: [BaseRecord]
    let collapsed: Bool

    var id: String { name }
}

nonisolated enum BaseEngine {
    static let noValueColumn = "(No value)"
    static let orderProperty = "kanban_order"

    // MARK: Leitura do vault

    /// Todos os arquivos do vault (como nas Bases do Obsidian, não só as notas), fora das pastas ocultas.
    /// Só os `.md` têm propriedades.
    /// Regra 13: cada nota é lida numa leitura coordenada (cerca de 0,5 ms a mais por nota). Coordenar a
    /// pasta inteira de uma vez não serviria: uma gravação num arquivo de dentro não espera por ela.
    static func loadRecords(vaultURL: URL) -> [BaseRecord] {
        let root = vaultURL.standardizedFileURL.path
        let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: vaultURL, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles]) else { return [] }
        var records: [BaseRecord] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(root + "/") else { continue }
            let path = String(full.dropFirst(root.count + 1)).precomposedStringWithCanonicalMapping
            var properties: [String: BaseValue] = [:]
            if path.lowercased().hasSuffix(".md"), let text = VaultFiles.text(url) {
                properties = Self.properties(of: text)
            }
            records.append(BaseRecord(path: path, properties: properties, created: values.creationDate))
        }
        return records
    }

    static func properties(of text: String) -> [String: BaseValue] {
        guard let frontmatter = NoteSource(text).frontmatter else { return [:] }
        var properties: [String: BaseValue] = [:]
        for entry in frontmatter.entries where properties[entry.key] == nil {
            properties[entry.key] = BaseValue(entry)
        }
        return properties
    }

    // MARK: Filtros

    static func evaluate(_ filter: BaseFilter, _ record: BaseRecord) -> BaseTruth {
        switch filter {
        case .all:
            return .yes
        case .inFolder(let folder):
            let folder = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if folder.isEmpty { return .yes }
            let own = VaultPath.folder(record.path)
            return own == folder || own.hasPrefix(folder + "/") ? .yes : .no
        case .and(let parts):
            var reasons: Set<String> = []
            for part in parts {
                switch evaluate(part, record) {
                case .no: return .no
                case .unknown(let why): reasons.formUnion(why)
                case .yes: continue
                }
            }
            return reasons.isEmpty ? .yes : .unknown(reasons)
        case .compare(let property, let equal, let literal):
            let same: Bool
            switch (record.value(property), literal) {
            case (.missing, _):
                same = false
            case (.text(let value), .text(let expected)):
                same = value == expected
            case (.bool(let value), .bool(let expected)):
                same = value == expected
            case (let value, _):
                let what = literal == .bool(true) || literal == .bool(false) ? "verdadeiro/falso" : "texto"
                return .unknown(["comparar \(property.id) (\(value.kindName)) com \(what)"])
            }
            return same == equal ? .yes : .no
        }
    }

    /// As visões de um `.base` sobre os arquivos do vault.
    static func run(_ base: BaseDefinition, records: [BaseRecord]) -> [BaseViewResult] {
        base.views.map { view in
            let declared = (base.unsupported + view.unsupported).map(BaseDefinition.warning)
            guard declared.isEmpty else { return BaseViewResult(view: view, warnings: declared, rows: []) }
            var rows: [BaseRecord] = []
            var reasons: Set<String> = []
            for record in records {
                switch evaluate(.and([base.filter, view.filter]), record) {
                case .yes: rows.append(record)
                case .no: continue
                case .unknown(let why): reasons.formUnion(why)
                }
            }
            if !reasons.isEmpty {
                return BaseViewResult(view: view, warnings: reasons.sorted().map(BaseDefinition.warning), rows: [])
            }
            return BaseViewResult(view: view, warnings: [], rows: sorted(rows, by: view.sort))
        }
    }

    // MARK: Ordem

    /// Ordena pelas chaves do `sort`; valores vazios vão para o fim nas duas direções; empate pelo nome.
    static func sorted(_ records: [BaseRecord], by sort: [BaseSort]) -> [BaseRecord] {
        records.sorted { a, b in
            for key in sort {
                let result = compare(a.value(key.property), b.value(key.property), ascending: key.ascending)
                if result != .orderedSame { return result == .orderedAscending }
            }
            let byName = a.fileName.localizedStandardCompare(b.fileName)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.path < b.path
        }
    }

    static func compare(_ a: BaseValue, _ b: BaseValue, ascending: Bool) -> ComparisonResult {
        switch (a, b) {
        case (.missing, .missing): return .orderedSame
        case (.missing, _): return .orderedDescending
        case (_, .missing): return .orderedAscending
        default: break
        }
        let result: ComparisonResult
        switch (a, b) {
        case (.number(let x, _), .number(let y, _)):
            result = x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame
        case (.bool(let x), .bool(let y)):
            result = x == y ? .orderedSame : (!x ? .orderedAscending : .orderedDescending)
        case (.text(let x), .text(let y)):
            result = x.localizedStandardCompare(y)
        default:
            let rankA = rank(a), rankB = rank(b)
            if rankA != rankB {
                result = rankA < rankB ? .orderedAscending : .orderedDescending
            } else {
                result = a.display.localizedStandardCompare(b.display)
            }
        }
        guard !ascending else { return result }
        switch result {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }

    private static func rank(_ value: BaseValue) -> Int {
        switch value {
        case .bool: 0
        case .number: 1
        case .text: 2
        case .list: 3
        case .complex: 4
        case .missing: 5
        }
    }

    // MARK: Kanban (Base Board 2.5.1)

    /// Nome da coluna de um valor, como o Base Board escreve o grupo (`String(valor)` em JavaScript).
    /// `nil` quando o app não sabe agrupar o valor (listas, valores complexos).
    static func columnName(_ value: BaseValue) -> String? {
        switch value {
        case .missing: noValueColumn
        case .text(let text): text.isEmpty ? noValueColumn : text
        case .bool(let value): value ? "true" : "false"
        case .number(let number, _):
            number.rounded() == number && abs(number) < 1e15 ? String(Int64(number)) : String(number)
        case .list, .complex: nil
        }
    }

    /// Colunas na ordem do `boardColumns`; valores que não estão lá entram no fim, na ordem do `groupBy`.
    /// Cards pela `kanban_order`, depois pela data de criação e pelo caminho.
    static func columns(for view: BaseViewDefinition, rows: [BaseRecord]) -> Result<[BaseColumn], BaseWarning> {
        guard let groupBy = view.groupBy else { return .failure(BaseWarning(BaseDefinition.warning("kanban sem groupBy"))) }
        var groups: [String: [BaseRecord]] = [:]
        var keyValues: [String: BaseValue] = [:]
        for row in rows {
            let value = row.value(groupBy)
            guard let name = columnName(value) else {
                return .failure(BaseWarning(BaseDefinition.warning("agrupar por \(groupBy.id) (\(value.kindName))")))
            }
            groups[name, default: []].append(row)
            if keyValues[name] == nil { keyValues[name] = value }
        }
        let stored = view.boardColumns.map { $0.isEmpty ? noValueColumn : $0 }
        var names = stored
        let dataNames = keyValues.keys.sorted { a, b in
            if a == noValueColumn || b == noValueColumn { return b == noValueColumn && a != noValueColumn }
            return compare(keyValues[a]!, keyValues[b]!, ascending: view.groupAscending) == .orderedAscending
        }
        for name in dataNames where !names.contains(name) { names.append(name) }
        var seen: Set<String> = []
        return .success(names.compactMap { name in
            guard seen.insert(name).inserted else { return nil }
            // O texto da coluna sem aspas: `true` volta a ser verdadeiro e `3` volta a ser número no YAML.
            return BaseColumn(name: name, value: name == noValueColumn ? nil : .text(name),
                              cards: orderedCards(groups[name] ?? []),
                              collapsed: view.collapsedColumns.contains(name))
        })
    }

    static func orderedCards(_ cards: [BaseRecord]) -> [BaseRecord] {
        cards.sorted { a, b in
            let order = compareOrder(orderValue(a), orderValue(b))
            if order != 0 { return order < 0 }
            let timeA = a.created?.timeIntervalSince1970 ?? 0, timeB = b.created?.timeIntervalSince1970 ?? 0
            if timeA != timeB { return timeA < timeB }
            return a.path.localizedCompare(b.path) == .orderedAscending
        }
    }

    private enum OrderValue: Equatable {
        case number(Double)
        case text(String)
    }

    private static func orderValue(_ record: BaseRecord) -> OrderValue? {
        switch record.properties[orderProperty] ?? .missing {
        case .text(let text) where !text.isEmpty: .text(text)
        case .number(let number, _) where number.isFinite: .number(number)
        default: nil
        }
    }

    /// `compareOrderValues` do Base Board: vazios no fim, números antes de texto, texto por unidade UTF-16.
    private static func compareOrder(_ a: OrderValue?, _ b: OrderValue?) -> Int {
        if a == b { return 0 }
        guard let a else { return 1 }
        guard let b else { return -1 }
        switch (a, b) {
        case (.number(let x), .number(let y)): return x < y ? -1 : x > y ? 1 : 0
        case (.text(let x), .text(let y)): return x.utf16.lexicographicallyPrecedes(y.utf16) ? -1 : 1
        case (.number, _): return -1
        default: return 1
        }
    }

    // MARK: Cores das tags (Base Board)

    /// Cor da tag: a do `tagColors` ou a cor fixa que o Base Board calcula pelo nome.
    static func tagColor(_ tag: String, custom: [String: String]) -> String {
        if let color = custom[tag], !color.isEmpty { return color }
        let palette = ["#f87168", "#fbbc04", "#fcc934", "#34a853", "#4285f4",
                       "#a142f4", "#f442a1", "#20c997", "#fd7e14", "#6f42c1"]
        // `hash = charCode + ((hash << 5) - hash)` com os números do JavaScript.
        var hash = 0.0
        for unit in tag.utf16 {
            let shifted = Double(Int32(truncatingIfNeeded: Int64(toInt32(hash)) << 5))
            hash = Double(unit) + (shifted - hash)
        }
        let index = Int(abs(hash).truncatingRemainder(dividingBy: Double(palette.count)))
        return palette[index]
    }

    /// `ToInt32` do JavaScript.
    private static func toInt32(_ value: Double) -> Int32 {
        guard value.isFinite else { return 0 }
        let truncated = value.rounded(.towardZero)
        let modulo = truncated.truncatingRemainder(dividingBy: 4_294_967_296)
        let positive = modulo < 0 ? modulo + 4_294_967_296 : modulo
        return Int32(truncatingIfNeeded: UInt32(positive))
    }
}

nonisolated struct BaseWarning: LocalizedError, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Gravar ao arrastar um card

/// O que gravar numa nota ao soltar um card.
nonisolated struct CardWrite: Sendable, Equatable {
    enum Group: Sendable, Equatable {
        /// O card ficou na mesma coluna: a propriedade do `groupBy` não muda.
        case keep
        case set(FrontmatterValue)
        /// Coluna "(No value)": a chave sai da nota, como no Base Board.
        case remove
    }

    let path: String
    let group: Group
    let order: String
}

nonisolated extension BaseEngine {
    /// A chave do `kanban_order` de um card, se for uma chave que o Base Board aceita.
    static func orderKey(_ record: BaseRecord) -> String? {
        guard case .text(let text) = record.properties[orderProperty] ?? .missing, OrderKey.isValid(text) else {
            return nil
        }
        return text
    }

    /// Soltar o card `path` na coluna `target`, na posição `index` entre os outros cards dela.
    /// É o `handleCardDrop` + `writeCardOrder` do Base Board 2.5.1 para um card:
    /// - a propriedade do `groupBy` muda só se o card trocou de coluna;
    /// - o `kanban_order` do card fica entre o dos vizinhos;
    /// - se algum outro card da coluna não tem uma chave válida, todos os cards da coluna recebem chaves novas.
    /// Soltar na mesma coluna e na mesma posição não grava nada.
    static func drop(_ path: String, into target: BaseColumn, at index: Int, columns: [BaseColumn]) throws
        -> [CardWrite] {
        let source = columns.first { $0.cards.contains { $0.path == path } }
        let others = target.cards.filter { $0.path != path }
        let index = min(max(index, 0), others.count)
        var ordered = others.map(\.path)
        ordered.insert(path, at: index)
        if source?.name == target.name && ordered == target.cards.map(\.path) { return [] }
        let group: CardWrite.Group = source?.name == target.name ? .keep : (target.value.map { .set($0) } ?? .remove)
        do {
            if others.contains(where: { orderKey($0) == nil }) {
                let keys = try OrderKey.keys(between: nil, nil, count: ordered.count)
                return zip(ordered, keys).map { CardWrite(path: $0, group: $0 == path ? group : .keep, order: $1) }
            }
            let previous = index > 0 ? orderKey(others[index - 1]) : nil
            let next = index < others.count ? orderKey(others[index]) : nil
            return [CardWrite(path: path, group: group, order: try OrderKey.between(previous, next))]
        } catch let error as OrderKey.Nonsense {
            throw BaseWarning("Os cards vizinhos têm kanban_order com caracteres que o Base Board não sabe ordenar "
                              + "(\(error)). O app não grava essa chave; arrume as chaves vizinhas no Obsidian.")
        } catch {
            throw BaseWarning("Não deu para calcular o kanban_order entre os cards vizinhos (\(error)). "
                              + "O Base Board também não consegue pôr um card entre duas chaves iguais.")
        }
    }

    /// Texto da nota depois de soltar o card: só as linhas da propriedade do `groupBy` e do `kanban_order`
    /// (regra 4) e o `updated`, se a nota já o tem (regra 5). Devolve `nil` se nada muda.
    static func movingCard(_ text: String, property: String, write: CardWrite, today: String) throws -> String? {
        var source = NoteSource(text)
        var block = source.frontmatter ?? Frontmatter(lines: [])
        for key in [property, orderProperty] {
            if let entry = block.entry(key), case .complex = entry.value {
                throw BaseWarning("“\(key)” tem um valor que o app não edita.")
            }
        }
        // Uma chave que o YAML leria como outra coisa (por exemplo `True`) mudaria a ordem no Obsidian.
        guard properties(of: "---\n\(orderProperty): \(write.order)\n---\n")[orderProperty] == .text(write.order) else {
            throw BaseWarning("A nova posição daria o kanban_order “\(write.order)”, que o YAML não lê como texto.")
        }
        let before = block
        switch write.group {
        case .keep: break
        case .set(let value): block.set(property, to: value)
        case .remove: block.remove(property)
        }
        block.set(orderProperty, to: .text(write.order))
        guard block != before else { return nil }
        block.touchUpdated(today: today)
        source.frontmatter = block
        return source.joined()
    }
}
