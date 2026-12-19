import Foundation

/// Coluna ou propriedade usada num `.base`: `file.name` ou uma propriedade do YAML (`status`, `note.status`).
nonisolated enum BaseProperty: Sendable, Hashable {
    case fileName
    case note(String)

    /// `file.name`, `status`, `note.status`. Devolve `nil` para o que o app não suporta
    /// (`formula.x`, `file.mtime`, `this.…`).
    init?(id: String) {
        let id = id.trimmingCharacters(in: .whitespaces)
        if id == "file.name" {
            self = .fileName
        } else if id.hasPrefix("note.") {
            let name = String(id.dropFirst("note.".count))
            guard !name.isEmpty else { return nil }
            self = .note(name)
        } else if id.hasPrefix("file.") || id.hasPrefix("formula.") || id.hasPrefix("this.") || id.isEmpty {
            return nil
        } else {
            self = .note(id)
        }
    }

    var id: String {
        switch self {
        case .fileName: "file.name"
        case .note(let name): name
        }
    }

    /// Título da coluna.
    var title: String {
        switch self {
        case .fileName: "Nome"
        case .note(let name): name
        }
    }
}

/// Literal do lado direito de `==`/`!=`.
nonisolated enum BaseLiteral: Sendable, Equatable {
    case text(String)
    case bool(Bool)

    var source: String {
        switch self {
        case .text(let text): "\"\(text)\""
        case .bool(let value): value ? "true" : "false"
        }
    }
}

/// Filtro de um `.base`, só com o que o vault usa (seção 2 da especificação).
nonisolated indirect enum BaseFilter: Sendable, Equatable {
    case all
    case and([BaseFilter])
    case inFolder(String)
    case compare(BaseProperty, equal: Bool, BaseLiteral)
}

nonisolated struct BaseSort: Sendable, Equatable {
    var property: BaseProperty
    var ascending: Bool
}

nonisolated struct BaseViewDefinition: Sendable, Equatable, Identifiable {
    enum Kind: Sendable, Equatable {
        case table
        case kanban
    }

    let index: Int
    var kind: Kind
    var name: String
    var filter: BaseFilter = .all
    var order: [BaseProperty] = []
    var sort: [BaseSort] = []
    /// Kanban (Base Board): propriedade das colunas e a ordem dos valores fora de `boardColumns`.
    var groupBy: BaseProperty?
    var groupAscending = true
    var boardColumns: [String] = []
    var tagColors: [String: String] = [:]
    var collapsedColumns: Set<String> = []
    /// `cardTitleProperty` do Base Board: o título do card vem dessa propriedade, quando ela tem valor.
    var cardTitle: BaseProperty?
    /// Nomes de exibição do `properties:` do `.base` (pelo `id` da propriedade).
    var displayNames: [String: String] = [:]
    /// Recursos desta visão fora do que o app suporta. Com qualquer um, a visão mostra só o aviso.
    var unsupported: [String] = []

    var id: Int { index }

    /// Cabeçalho da coluna e nome da propriedade no card: o `displayName` do `.base` ou o nome da propriedade.
    func title(for property: BaseProperty) -> String {
        if let name = displayNames[property.id], !name.isEmpty { return name }
        return property.title
    }
}

/// Um arquivo `.base` lido.
nonisolated struct BaseDefinition: Sendable, Equatable {
    var filter: BaseFilter = .all
    var views: [BaseViewDefinition] = []
    /// Recursos do arquivo inteiro fora do que o app suporta: valem para todas as visões.
    var unsupported: [String] = []

    /// Texto do aviso, sempre igual: "recurso de Base não suportado: …".
    static func warning(_ feature: String) -> String { "recurso de Base não suportado: \(feature)" }

    /// Chaves de uma visão que só mudam a aparência (largura e altura, imagens, resumos no rodapé) ou que
    /// servem para criar cards no Base Board. O app as ignora: elas não mudam quais notas aparecem nem a ordem.
    static let visualViewKeys: Set<String> = [
        "columnSize", "rowHeight", "summaries", "image", "imageFit", "imageAspectRatio", "cardSize",
        "cardOpenBehavior", "columnColors", "wipLimits", "cardCoverProperty", "newCardsToTop", "newItemProperties",
    ]
    /// Chaves do Base Board que só valem no kanban: numa tabela (sobras de quando a visão era kanban) não fazem nada.
    static let kanbanOnlyKeys: Set<String> = ["boardColumns", "tagColors", "collapsedColumns", "cardTitleProperty"]

    init(filter: BaseFilter = .all, views: [BaseViewDefinition] = [], unsupported: [String] = []) {
        self.filter = filter
        self.views = views
        self.unsupported = unsupported
    }

    init(text: String) {
        let root: YAMLNode
        do {
            root = try BaseYAML.parse(text)
        } catch {
            unsupported = [String(describing: error)]
            return
        }
        guard let pairs = root.pairs else {
            unsupported = ["o arquivo não é um mapa YAML"]
            return
        }
        var problems: [String] = []
        var displayNames: [String: String] = [:]
        for pair in pairs {
            switch pair.key {
            case "filters":
                filter = Self.parseFilter(pair.value, problems: &problems)
            case "views":
                guard let items = pair.value.items else {
                    problems.append("views que não é uma lista")
                    continue
                }
                views = items.enumerated().map { Self.parseView($0.element, index: $0.offset) }
            case "properties":
                // Configuração de exibição: o app usa só o `displayName`.
                for property in pair.value.pairs ?? [] {
                    guard let id = BaseProperty(id: property.key)?.id,
                          let name = property.value["displayName"]?.text else { continue }
                    displayNames[id] = name
                }
            case "formulas", "summaries":
                // Definições: só contam se uma visão usa `formula.…`, e aí a visão já mostra o aviso.
                continue
            default:
                problems.append(pair.key)
            }
        }
        unsupported = problems
        for index in views.indices { views[index].displayNames = displayNames }
    }

    // MARK: Visões

    private static func parseView(_ node: YAMLNode, index: Int) -> BaseViewDefinition {
        var view = BaseViewDefinition(index: index, kind: .table, name: "Visão \(index + 1)")
        guard let pairs = node.pairs else {
            view.unsupported = ["visão que não é um mapa"]
            return view
        }
        var problems: [String] = []
        if let name = node["name"]?.text { view.name = name }
        switch node["type"]?.text {
        case "table": view.kind = .table
        case "kanban": view.kind = .kanban
        case let other: problems.append("visão do tipo \(other ?? "sem tipo")")
        }
        for pair in pairs {
            switch (pair.key, view.kind) {
            case ("type", _), ("name", _):
                continue
            case ("filters", _):
                view.filter = parseFilter(pair.value, problems: &problems)
            case ("order", _):
                guard let items = pair.value.items else {
                    problems.append("order que não é uma lista")
                    continue
                }
                for item in items {
                    if let id = item.text, let property = BaseProperty(id: id) {
                        view.order.append(property)
                    } else {
                        problems.append("coluna \(item.text ?? "complexa")")
                    }
                }
            case ("sort", _):
                guard let items = pair.value.items else {
                    problems.append("sort que não é uma lista")
                    continue
                }
                for item in items {
                    if let sort = parseSort(item) {
                        view.sort.append(sort)
                    } else {
                        problems.append("sort \(describe(item))")
                    }
                }
            case ("groupBy", .kanban):
                guard let id = pair.value["property"]?.text, let property = BaseProperty(id: id),
                      pair.value.pairs?.allSatisfy({ ["property", "direction"].contains($0.key) }) == true,
                      let ascending = direction(pair.value["direction"]) else {
                    problems.append("groupBy \(describe(pair.value))")
                    continue
                }
                view.groupBy = property
                view.groupAscending = ascending
            case ("boardColumns", .kanban):
                guard let items = pair.value.items, items.allSatisfy({ $0.text != nil || $0 == .null }) else {
                    problems.append("boardColumns que não é uma lista de nomes")
                    continue
                }
                view.boardColumns = items.map { $0.text ?? "" }
            case ("tagColors", .kanban):
                guard let colors = pair.value.pairs, colors.allSatisfy({ $0.value.text != nil }) else {
                    problems.append("tagColors que não é um mapa de cores")
                    continue
                }
                view.tagColors = Dictionary(colors.map { ($0.key, $0.value.text ?? "") }, uniquingKeysWith: { a, _ in a })
            case ("collapsedColumns", .kanban):
                guard let columns = pair.value.pairs else {
                    problems.append("collapsedColumns que não é um mapa")
                    continue
                }
                view.collapsedColumns = Set(columns.filter { $0.value.text == "true" }.map(\.key))
            case ("cardTitleProperty", .kanban):
                // Como o plugin: sem `note.` na frente, o nome vira `note.<nome>`.
                guard let id = pair.value.text, !id.isEmpty else {
                    if pair.value != .null { problems.append("cardTitleProperty \(describe(pair.value))") }
                    continue
                }
                let name = id.hasPrefix("note.") ? String(id.dropFirst("note.".count)) : id
                view.cardTitle = name.isEmpty ? nil : .note(name)
            case (let key, .table) where kanbanOnlyKeys.contains(key):
                continue
            case (let key, _) where visualViewKeys.contains(key):
                continue
            default:
                problems.append(pair.key)
            }
        }
        if view.kind == .kanban && view.groupBy == nil && !problems.contains(where: { $0.hasPrefix("groupBy") }) {
            problems.append("kanban sem groupBy")
        }
        view.unsupported = problems
        return view
    }

    private static func parseSort(_ node: YAMLNode) -> BaseSort? {
        guard let pairs = node.pairs, pairs.allSatisfy({ ["property", "direction"].contains($0.key) }),
              let id = node["property"]?.text, let property = BaseProperty(id: id),
              let ascending = direction(node["direction"]) else { return nil }
        return BaseSort(property: property, ascending: ascending)
    }

    /// `ASC` (ou ausente) e `DESC`.
    private static func direction(_ node: YAMLNode?) -> Bool? {
        guard let node else { return true }
        switch node.text?.uppercased() {
        case "ASC": return true
        case "DESC": return false
        default: return nil
        }
    }

    // MARK: Filtros

    static func parseFilter(_ node: YAMLNode, problems: inout [String]) -> BaseFilter {
        switch node {
        case .null:
            return .all
        case .scalar(let expression, _):
            if let filter = parseExpression(expression) { return filter }
            problems.append(expression)
            return .all
        case .map(let pairs):
            guard pairs.count == 1, let pair = pairs.first else {
                problems.append("filtro com \(pairs.map(\.key).joined(separator: " e "))")
                return .all
            }
            guard pair.key == "and" else {
                problems.append("filtro “\(pair.key)”")
                return .all
            }
            guard let items = pair.value.items else {
                problems.append("and que não é uma lista")
                return .all
            }
            return .and(items.map { parseFilter($0, problems: &problems) })
        case .list:
            problems.append("filtro em lista sem and")
            return .all
        }
    }

    private static let string = #""(?:[^"\\]|\\.)*"|'(?:[^'\\]|'')*'"#
    private static let inFolderPattern = try! NSRegularExpression(
        pattern: #"^\s*file\.inFolder\(\s*("# + string + #")\s*\)\s*$"#)
    private static let comparePattern = try! NSRegularExpression(
        pattern: #"^\s*(file\.name|note\.[^\s=!()"']+|[\p{L}_][\p{L}\p{N}_\-]*)\s*(==|!=)\s*("# + string
            + #"|true|false)\s*$"#)

    /// `file.inFolder("…")` e `propriedade ==/!= "texto"|true|false`. `nil` para qualquer outra coisa.
    static func parseExpression(_ expression: String) -> BaseFilter? {
        let ns = expression as NSString
        let all = NSRange(location: 0, length: ns.length)
        if let match = inFolderPattern.firstMatch(in: expression, range: all),
           let folder = unquote(ns.substring(with: match.range(at: 1))) {
            return .inFolder(folder)
        }
        guard let match = comparePattern.firstMatch(in: expression, range: all),
              let property = BaseProperty(id: ns.substring(with: match.range(at: 1))) else { return nil }
        let equal = ns.substring(with: match.range(at: 2)) == "=="
        let literalText = ns.substring(with: match.range(at: 3))
        let literal: BaseLiteral
        switch literalText {
        case "true": literal = .bool(true)
        case "false": literal = .bool(false)
        default:
            guard let text = unquote(literalText) else { return nil }
            literal = .text(text)
        }
        return .compare(property, equal: equal, literal)
    }

    private static func unquote(_ literal: String) -> String? {
        guard let quote = literal.first, literal.count >= 2, literal.last == quote else { return nil }
        let inner = literal.dropFirst().dropLast()
        if quote == "'" { return inner.replacingOccurrences(of: "''", with: "'") }
        var result = ""
        var escaping = false
        for char in inner {
            if escaping {
                switch char {
                case "\"", "\\", "/": result.append(char)
                case "n": result.append("\n")
                case "t": result.append("\t")
                default: return nil
                }
                escaping = false
            } else if char == "\\" {
                escaping = true
            } else {
                result.append(char)
            }
        }
        return escaping ? nil : result
    }

    private static func describe(_ node: YAMLNode) -> String {
        switch node {
        case .null: "vazio"
        case .scalar(let text, _): text
        case .list: "em lista"
        case .map(let pairs): "com " + pairs.map(\.key).joined(separator: ", ")
        }
    }
}
