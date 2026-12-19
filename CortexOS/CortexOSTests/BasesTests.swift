import Foundation
import Testing
@testable import CortexOS

// MARK: - YAML dos .base

@Suite("Bases: YAML")
struct BaseYAMLTests {
    @Test("Mapas, listas, listas de mapas, {} e aspas com #")
    func structure() throws {
        let text = """
        # comentário
        filters:
          and:
            - file.inFolder("A/B & C")
            - type == "x"   # comentário no fim
        views:
          - type: kanban
            name: Quadro
            groupBy:
              property: status
              direction: DESC
            boardColumns:
              - To Do
              - Done
            tagColors:
              alpha: "#9e7400"
              "com espaço": '#00059e'
            collapsedColumns: {}
          - type: table
            name: Tabela
            order:
            - file.name
            - status
        """
        let root = try BaseYAML.parse(text)
        #expect(root["filters"]?["and"]?.items == [.scalar("file.inFolder(\"A/B & C\")", quoted: false),
                                                   .scalar("type == \"x\"", quoted: false)])
        let views = try #require(root["views"]?.items)
        #expect(views.count == 2)
        #expect(views[0]["groupBy"]?["direction"] == .scalar("DESC", quoted: false))
        #expect(views[0]["tagColors"]?["alpha"] == .scalar("#9e7400", quoted: true))
        #expect(views[0]["tagColors"]?["com espaço"] == .scalar("#00059e", quoted: true))
        #expect(views[0]["collapsedColumns"] == .map([]))
        #expect(views[1]["order"]?.items?.count == 2, "lista no mesmo recuo da chave")
    }

    @Test("Sintaxe fora do subconjunto é recusada com a linha", arguments: [
        "a: |\n  texto",
        "a: &ancora 1",
        "a: {b: 1}",
        "a:\n\t- x",
        "a: 1\n  b: 2",
        "a: \"sem fechar",
        "a: 1\na: 2",
    ])
    func rejects(_ text: String) {
        #expect(throws: YAMLSyntaxError.self) { try BaseYAML.parse(text) }
    }
}

// MARK: - Definição

@Suite("Bases: definição")
struct BaseDefinitionTests {
    @Test("Lê filtros, colunas, ordem e o kanban do Base Board")
    func parsesSupportedFeatures() {
        let base = BaseDefinition(text: """
        filters:
          and:
            - file.inFolder("P")
            - type == "task"
        views:
          - type: kanban
            name: Quadro
            groupBy:
              property: note.status
              direction: DESC
            order:
              - file.name
              - priority
            boardColumns:
              - To Do
              - ""
            tagColors:
              a: "#111111"
            collapsedColumns:
              Done: true
          - type: table
            name: Abertas
            filters:
              and:
                - status != 'Done'
                - favorito == true
            sort:
              - property: priority
                direction: ASC
              - property: file.name
                direction: DESC
        """)
        #expect(base.unsupported.isEmpty)
        #expect(base.filter == .and([.inFolder("P"), .compare(.note("type"), equal: true, .text("task"))]))
        #expect(base.views.count == 2)
        let board = base.views[0]
        #expect(board.kind == .kanban && board.unsupported.isEmpty)
        #expect(board.groupBy == .note("status") && !board.groupAscending)
        #expect(board.order == [.fileName, .note("priority")])
        #expect(board.boardColumns == ["To Do", ""])
        #expect(board.tagColors == ["a": "#111111"])
        #expect(board.collapsedColumns == ["Done"])
        let table = base.views[1]
        #expect(table.filter == .and([.compare(.note("status"), equal: false, .text("Done")),
                                      .compare(.note("favorito"), equal: true, .bool(true))]))
        #expect(table.sort == [BaseSort(property: .note("priority"), ascending: true),
                               BaseSort(property: .fileName, ascending: false)])
    }

    @Test("Tudo o que o vault não usa vira aviso", arguments: [
        ("filters:\n  or:\n    - a == \"b\"", "filtro “or”"),
        ("filters:\n  and:\n    - file.hasTag(\"x\")", "file.hasTag(\"x\")"),
        ("filters:\n  and:\n    - semana > 3", "semana > 3"),
        ("filters:\n  and:\n    - a == 3", "a == 3"),
        ("filters:\n  and:\n    - not:\n        - a == \"b\"", "filtro “not”"),
        ("limit: 3", "limit"),
    ] as [(String, String)])
    func baseLevelUnsupported(_ text: String, _ feature: String) {
        let base = BaseDefinition(text: text + "\nviews:\n  - type: table\n    name: T")
        #expect(base.unsupported == [feature])
        let result = BaseEngine.run(base, records: [BaseRecord(path: "a.md")])
        #expect(result[0].warnings == ["recurso de Base não suportado: " + feature])
        #expect(result[0].rows.isEmpty, "nunca dados errados: com aviso, nenhuma linha")
    }

    @Test("Recursos de visão fora da lista", arguments: [
        ("  - type: cards\n    name: C", "visão do tipo cards"),
        ("  - type: table\n    name: T\n    limit: 10", "limit"),
        ("  - type: table\n    name: T\n    groupBy:\n      property: status", "groupBy"),
        ("  - type: table\n    name: T\n    order:\n      - formula.total", "coluna formula.total"),
        ("  - type: table\n    name: T\n    order:\n      - file.mtime", "coluna file.mtime"),
        ("  - type: table\n    name: T\n    sort:\n      - property: a\n        direction: UP", "sort com property, direction"),
        ("  - type: kanban\n    name: K", "kanban sem groupBy"),
    ] as [(String, String)])
    func viewLevelUnsupported(_ view: String, _ feature: String) {
        let base = BaseDefinition(text: "views:\n" + view)
        #expect(base.unsupported.isEmpty)
        #expect(base.views.first?.unsupported == [feature])
    }

    @Test("Chaves só visuais são ignoradas; as do Base Board numa tabela também")
    func visualKeysIgnored() {
        let base = BaseDefinition(text: """
        formulas:
          total: price * 2
        summaries:
          x: values.length
        views:
          - type: table
            name: T
            columnSize:
              note.status: 120
              file.name: 300
            rowHeight: tall
            summaries:
              status: Count
            boardColumns:
              - A
            tagColors:
              a: "#111111"
            collapsedColumns:
              A: true
          - type: kanban
            name: K
            groupBy:
              property: status
            columnColors:
              To Do: red
            wipLimits:
              To Do: 3
            cardOpenBehavior: tab
            cardCoverProperty: capa
            newCardsToTop: true
            newItemProperties:
              type: task
        """)
        #expect(base.unsupported.isEmpty)
        #expect(base.views.map(\.unsupported) == [[], []])
        #expect(base.views[0].boardColumns.isEmpty, "na tabela, as chaves do kanban não fazem nada")
    }

    @Test("properties: o displayName vira o título da coluna; sem ele, o nome da propriedade")
    func displayNames() {
        let base = BaseDefinition(text: """
        views:
          - type: table
            name: T
            order:
              - file.name
              - status
              - priority
              - note.stage
        properties:
          note.status:
            displayName: Estado
          file.name:
            displayName: Tarefa
          stage:
            displayName: Fase
          formula.x:
            displayName: Fórmula
        """)
        #expect(base.unsupported.isEmpty)
        let view = base.views[0]
        #expect(view.order.map(view.title(for:)) == ["Tarefa", "Estado", "priority", "Fase"])
    }

    @Test("cardTitleProperty do Base Board, com ou sem note. na frente")
    func cardTitleProperty() {
        func title(_ id: String) -> BaseProperty? {
            let base = BaseDefinition(text: "views:\n  - type: kanban\n    name: K\n    groupBy:\n      property: status\n"
                                      + "    cardTitleProperty: \(id)")
            #expect(base.views[0].unsupported.isEmpty)
            return base.views[0].cardTitle
        }
        #expect(title("titulo") == .note("titulo"))
        #expect(title("note.titulo") == .note("titulo"))
    }

    @Test("Arquivo que não é YAML do subconjunto: aviso com a linha")
    func syntaxError() {
        let base = BaseDefinition(text: "views:\n  - type: table\n    name: |\n      x")
        #expect(base.unsupported.count == 1)
        #expect(base.unsupported.first?.hasPrefix("sintaxe YAML na linha 3") == true)
    }
}

// MARK: - Motor

@Suite("Bases: filtros, ordem e kanban")
struct BaseEngineTests {
    private func record(_ path: String, _ yaml: String = "", created: TimeInterval = 0) -> BaseRecord {
        let text = yaml.isEmpty ? "corpo" : "---\n\(yaml)\n---\ncorpo"
        return BaseRecord(path: path, properties: BaseEngine.properties(of: text),
                          created: Date(timeIntervalSince1970: created))
    }

    private func paths(_ base: BaseDefinition, _ records: [BaseRecord], view: Int = 0) -> [String] {
        BaseEngine.run(base, records: records)[view].rows.map(\.path)
    }

    @Test("Tipos do YAML: aspas fazem texto")
    func valueTypes() {
        let props = BaseEngine.properties(of: """
        ---
        a: true
        b: "true"
        c: 12
        d: '12'
        e:
        f: [x, y]
        g: 2026-12-18
        h: null
        i: texto # comentário
        ---
        """)
        #expect(props["a"] == .bool(true))
        #expect(props["b"] == .text("true"))
        #expect(props["c"] == .number(12, "12"))
        #expect(props["d"] == .text("12"))
        #expect(props["e"] == .missing)
        #expect(props["f"] == .list(["x", "y"]))
        #expect(props["g"] == .text("2026-12-18"))
        #expect(props["h"] == .missing)
        #expect(props["i"] == .text("texto"))
    }

    @Test("file.inFolder inclui subpastas e não confunde prefixos")
    func inFolder() {
        let base = BaseDefinition(filter: .inFolder("1. P"), views: [BaseViewDefinition(index: 0, kind: .table, name: "T")])
        let records = [record("1. P/a.md"), record("1. P/sub/b.md"), record("1. Px/c.md"), record("d.md"),
                       record("1. P/imagem.png")]
        #expect(Set(paths(base, records)) == ["1. P/a.md", "1. P/sub/b.md", "1. P/imagem.png"])
    }

    @Test("== e != com texto e verdadeiro/falso; propriedade ausente é diferente de tudo")
    func comparisons() {
        let records = [record("a.md", "status: active\nfav: true"), record("b.md", "status: paused\nfav: false"),
                       record("c.md", "type: x"), record("d.md", "status: \"active\"")]
        func run(_ expression: String) -> Set<String> {
            let base = BaseDefinition(text: "views:\n  - type: table\n    name: T\n    filters:\n      and:\n        - \(expression)")
            return Set(paths(base, records))
        }
        #expect(run("status == \"active\"") == ["a.md", "d.md"])
        #expect(run("status != \"active\"") == ["b.md", "c.md"])
        #expect(run("fav == true") == ["a.md"])
        #expect(run("fav != true") == ["b.md", "c.md", "d.md"])
        #expect(run("fav == false") == ["b.md"])
        #expect(run("file.name == \"c.md\"") == ["c.md"])
        #expect(run("note.status == 'paused'") == ["b.md"])
    }

    @Test("Comparação de tipos diferentes: aviso e nenhuma linha, nunca um palpite")
    func ambiguousComparisons() {
        let records = [record("a.md", "fav: \"true\""), record("b.md", "tags: [x]"), record("c.md", "n: 3")]
        for (expression, reason) in [("fav == true", "comparar fav (texto) com verdadeiro/falso"),
                                     ("tags == \"x\"", "comparar tags (lista) com texto"),
                                     ("n != \"3\"", "comparar n (número) com texto")] {
            let base = BaseDefinition(text: "views:\n  - type: table\n    name: T\n    filters:\n      and:\n        - \(expression)")
            let result = BaseEngine.run(base, records: records)[0]
            #expect(result.rows.isEmpty)
            #expect(result.warnings == ["recurso de Base não suportado: " + reason])
        }
        // Se outro termo do `and` já exclui a nota, o tipo dela não importa.
        let base = BaseDefinition(text: "filters:\n  and:\n    - file.inFolder(\"P\")\n    - fav == true\nviews:\n  - type: table\n    name: T")
        let result = BaseEngine.run(base, records: records + [record("P/d.md", "fav: true")])[0]
        #expect(result.warnings.isEmpty && result.rows.map(\.path) == ["P/d.md"])
    }

    @Test("Filtro global e filtro da visão se combinam")
    func globalAndViewFilters() {
        let base = BaseDefinition(text: """
        filters:
          and:
            - file.inFolder("P")
            - type == "project"
        views:
          - type: table
            name: Ativos
            filters:
              and:
                - status == "active"
          - type: table
            name: Todos
        """)
        let records = [record("P/a.md", "type: project\nstatus: active"), record("P/b.md", "type: project\nstatus: done"),
                       record("Q/c.md", "type: project\nstatus: active"), record("P/d.md", "type: idea\nstatus: active")]
        #expect(paths(base, records, view: 0) == ["P/a.md"])
        #expect(Set(paths(base, records, view: 1)) == ["P/a.md", "P/b.md"])
    }

    @Test("sort: números, texto natural, verdadeiro/falso, vazios no fim, empate pelo nome")
    func sorting() {
        let records = [record("b.md", "n: 9\nt: item 10\nf: true"), record("a.md", "n: 10\nt: item 9\nf: false"),
                       record("c.md", "t: Item 2"), record("d.md", "n: 9\nf: true")]
        func order(_ property: String, _ ascending: Bool) -> [String] {
            BaseEngine.sorted(records, by: [BaseSort(property: .note(property), ascending: ascending)]).map(\.path)
        }
        #expect(order("n", false) == ["a.md", "b.md", "d.md", "c.md"])
        #expect(order("n", true) == ["b.md", "d.md", "a.md", "c.md"])
        #expect(order("t", true) == ["c.md", "a.md", "b.md", "d.md"])
        #expect(order("t", false) == ["b.md", "a.md", "c.md", "d.md"])
        #expect(order("f", false) == ["b.md", "d.md", "a.md", "c.md"])
        let multi = BaseEngine.sorted(records, by: [BaseSort(property: .note("f"), ascending: false),
                                                   BaseSort(property: .fileName, ascending: false)])
        #expect(multi.map(\.path) == ["d.md", "b.md", "a.md", "c.md"])
    }

    @Test("Kanban: colunas do boardColumns, valores extras no fim, (No value) e ordem dos cards do Base Board")
    func kanban() throws {
        var view = BaseViewDefinition(index: 0, kind: .kanban, name: "K")
        view.groupBy = .note("status")
        view.groupAscending = false
        view.boardColumns = ["To Do", "Doing", "Done"]
        view.collapsedColumns = ["Done"]
        let rows = [record("c.md", "status: To Do\nkanban_order: a1", created: 5),
                    record("a.md", "status: To Do", created: 1),
                    record("b.md", "status: To Do\nkanban_order: a0", created: 9),
                    record("d.md", "status: To Do", created: 1),
                    record("e.md", "status: Blocked"),
                    record("f.md", "status: Archived"),
                    record("g.md")]
        let columns = try BaseEngine.columns(for: view, rows: rows).get()
        #expect(columns.map(\.name) == ["To Do", "Doing", "Done", "Blocked", "Archived", "(No value)"])
        #expect(columns[0].cards.map(\.path) == ["b.md", "c.md", "a.md", "d.md"])
        #expect(columns[1].cards.isEmpty)
        #expect(columns.map(\.collapsed) == [false, false, true, false, false, false])
        #expect(columns[0].value == .text("To Do"))
        #expect(columns.last?.value == nil)
        #expect(columns.last?.cards.map(\.path) == ["g.md"])

        let lists = [record("x.md", "status: [a, b]")]
        guard case .failure(let warning) = BaseEngine.columns(for: view, rows: lists) else {
            Issue.record("agrupar por lista deveria dar aviso")
            return
        }
        #expect(warning.message == "recurso de Base não suportado: agrupar por status (lista)")
    }

    @Test("Cores das tags iguais às do Base Board (conferidas no JavaScriptCore)", arguments: [
        ("altar", "#fcc934"), ("dev", "#6f42c1"), ("Orbit", "#fcc934"), ("finance-vault", "#34a853"),
        ("uma-tag-bem-longa-com-acentuação", "#4285f4"), ("x", "#f87168"),
    ])
    func tagColors(_ tag: String, _ color: String) {
        #expect(BaseEngine.tagColor(tag, custom: [:]) == color)
        #expect(BaseEngine.tagColor(tag, custom: [tag: "#000000"]) == "#000000")
    }

    @Test("Texto de links nas células")
    func linkDisplay() {
        #expect(BaseValue.text("[[O Altar]]").display == "O Altar")
        #expect(BaseValue.text("[[Pasta/Nota|Apelido]]").display == "Apelido")
        #expect(BaseValue.text("[[Pasta/Nota#Título]]").display == "Nota")
        #expect(BaseValue.text("[[O Altar]]").linkTarget == "O Altar")
        #expect(BaseValue.list(["[[A]]", "b"]).display == "A, b")
    }

    @Test("Leitura do disco: todos os arquivos, sem pastas ocultas, propriedades só dos .md")
    func loadsRecords() throws {
        let root = TestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try TestSupport.write("---\ntype: x\n---\n", to: root.appending(path: "P/a.md"))
        try TestSupport.write("type: y", to: root.appending(path: "P/b.txt"))
        try TestSupport.write("---\ntype: z\n---\n", to: root.appending(path: ".trash/c.md"))
        try TestSupport.write("{}", to: root.appending(path: ".obsidian/app.json"))
        let records = BaseEngine.loadRecords(vaultURL: root)
        #expect(Set(records.map(\.path)) == ["P/a.md", "P/b.txt"])
        #expect(records.first { $0.path == "P/a.md" }?.properties["type"] == .text("x"))
        #expect(records.first { $0.path == "P/b.txt" }?.properties.isEmpty == true)
    }
}

// MARK: - Chaves do kanban_order

@Suite("Bases: chaves do kanban_order iguais às do Base Board")
struct OrderKeyTests {
    /// Valores calculados com o código do próprio plugin (`fractional-indexing`, base 62) no JavaScriptCore.
    @Test(arguments: [
        (nil, nil, "V0"), ("V0", nil, "V1"), (nil, "V0", "Uz"), ("V1", "V2", "V1V"), ("V2", "V2V", "V2G"),
        ("V2V", nil, "V3"), (nil, "Uy", "Ux"), ("Uy", "V0", "Uz"), ("Vz", nil, "W00"), ("V0", "V1", "V0V"),
        ("V2", "V1", "V1V"), (nil, "U0", "Tzz"), ("V1V", "V2", "V1l"),
    ] as [(String?, String?, String)])
    func between(_ a: String?, _ b: String?, _ expected: String) throws {
        #expect(try OrderKey.between(a, b) == expected)
    }

    @Test func manyKeys() throws {
        #expect(try OrderKey.keys(between: nil, nil, count: 5) == ["V0", "V1", "V2", "V3", "V4"])
        #expect(try OrderKey.keys(between: "V0", "V1", count: 3) == ["V0G", "V0V", "V0l"])
        #expect(try OrderKey.keys(between: nil, "V0", count: 3) == ["Ux", "Uy", "Uz"])
    }

    @Test("Chaves iguais e chaves inválidas dão erro, como no plugin")
    func errors() {
        #expect(throws: OrderKey.Invalid.self) { try OrderKey.between("V1", "V1") }
        #expect(throws: OrderKey.Invalid.self) { try OrderKey.between("a0", nil) }
        for (key, valid) in [("V0", true), ("V2V", true), ("Uy", true), ("", false), ("V", false), ("V10", false),
                             ("0", false), ("x", false), ("V0a0", false), ("V1-", true), ("V-", true), ("-V1", false)] {
            #expect(OrderKey.isValid(key) == valid, "\(key)")
        }
    }

    /// Como o plugin (conferido no JavaScriptCore): fora dos 62 dígitos vale 0; acima do código 255, nada.
    @Test("Caracteres fora dos 62 dígitos contam como o plugin conta")
    func otherCharacters() throws {
        #expect(try OrderKey.between("V1-", nil) == "V2")
        #expect(try OrderKey.between("V1-", "V2") == "V1V")
        #expect(try OrderKey.between("V-", nil) == "V1")
        // As contas do plugin com esses caracteres nem sempre caem entre as duas chaves; o app faz igual.
        #expect(try OrderKey.between("V1", "V1-") == "V10V")
        #expect(try OrderKey.between("V1-", "V1V") == "V1G")
        #expect(OrderKey.isValid("V1é") && OrderKey.isValid("V\u{100}"))
        // O plugin escreveria "Vundefined": o app recusa.
        #expect(throws: OrderKey.Nonsense.self) { try OrderKey.between("V\u{100}", nil) }
    }

    @Test("Uma chave que o plugin aceita não faz a coluna inteira ganhar chaves novas")
    func acceptedKeysKeepTheColumn() throws {
        func record(_ path: String, _ order: String) -> BaseRecord {
            BaseRecord(path: path, properties: BaseEngine.properties(of: "---\nkanban_order: \(order)\n---\n"))
        }
        let column = BaseColumn(name: "A", value: .text("A"), cards: [record("x.md", "V1-"), record("y.md", "V2")],
                                collapsed: false)
        #expect(try BaseEngine.drop("z.md", into: column, at: 1, columns: [column])
                == [CardWrite(path: "z.md", group: .set(.text("A")), order: "V1V")])
    }
}

// MARK: - Gravação do kanban

@Suite("Bases: soltar card grava o groupBy, o kanban_order e o updated")
struct BaseMoveCardTests {
    private func record(_ path: String, _ yaml: String) -> BaseRecord {
        BaseRecord(path: path, properties: BaseEngine.properties(of: "---\n\(yaml)\n---\n"))
    }

    /// To Do: a (V0), b (V1), c (V2). Done: d (V0). (No value): e.
    private var columns: [BaseColumn] {
        [BaseColumn(name: "To Do", value: .text("To Do"),
                    cards: [record("a.md", "kanban_order: V0"), record("b.md", "kanban_order: V1"),
                            record("c.md", "kanban_order: V2")], collapsed: false),
         BaseColumn(name: "Done", value: .text("Done"), cards: [record("d.md", "kanban_order: V0")], collapsed: false),
         BaseColumn(name: "(No value)", value: nil, cards: [record("e.md", "type: task")], collapsed: false)]
    }

    @Test("Outra coluna: grava o grupo e uma chave entre os vizinhos; só o card solto muda")
    func otherColumn() throws {
        let done = columns[1]
        #expect(try BaseEngine.drop("b.md", into: done, at: 0, columns: columns)
                == [CardWrite(path: "b.md", group: .set(.text("Done")), order: "Uz")])
        #expect(try BaseEngine.drop("b.md", into: done, at: 1, columns: columns)
                == [CardWrite(path: "b.md", group: .set(.text("Done")), order: "V1")])
        #expect(try BaseEngine.drop("b.md", into: done, at: 9, columns: columns)
                == [CardWrite(path: "b.md", group: .set(.text("Done")), order: "V1")], "posição além do fim = fim")
    }

    @Test("Mesma coluna: só a ordem muda; na mesma posição, nada é gravado")
    func sameColumn() throws {
        let todo = columns[0]
        #expect(try BaseEngine.drop("c.md", into: todo, at: 0, columns: columns)
                == [CardWrite(path: "c.md", group: .keep, order: "Uz")])
        #expect(try BaseEngine.drop("a.md", into: todo, at: 1, columns: columns)
                == [CardWrite(path: "a.md", group: .keep, order: "V1V")])
        #expect(try BaseEngine.drop("b.md", into: todo, at: 1, columns: columns).isEmpty)
    }

    @Test("Coluna (No value): a chave sai da nota")
    func noValueColumn() throws {
        // e.md não tem chave válida: a coluna inteira recebe chaves novas, e e.md continua sem grupo.
        #expect(try BaseEngine.drop("a.md", into: columns[2], at: 1, columns: columns)
                == [CardWrite(path: "e.md", group: .keep, order: "V0"), CardWrite(path: "a.md", group: .remove, order: "V1")])
        #expect(try BaseEngine.drop("a.md", into: columns[2], at: 0, columns: columns)
                == [CardWrite(path: "a.md", group: .remove, order: "V0"), CardWrite(path: "e.md", group: .keep, order: "V1")])
    }

    @Test("Algum card sem chave válida (número, vazio, inválida): todos da coluna recebem chaves novas")
    func legacyOrder() throws {
        let column = BaseColumn(name: "To Do", value: .text("To Do"),
                                cards: [record("x.md", "kanban_order: 3"), record("y.md", "kanban_order: V1"),
                                        record("z.md", "type: task")], collapsed: false)
        let writes = try BaseEngine.drop("d.md", into: column, at: 1, columns: columns + [column])
        #expect(writes == [CardWrite(path: "x.md", group: .keep, order: "V0"),
                           CardWrite(path: "d.md", group: .set(.text("To Do")), order: "V1"),
                           CardWrite(path: "y.md", group: .keep, order: "V2"),
                           CardWrite(path: "z.md", group: .keep, order: "V3")])
    }

    @Test("Vizinhos com a mesma chave: aviso, como o erro do plugin")
    func equalNeighbours() {
        let column = BaseColumn(name: "To Do", value: .text("To Do"),
                                cards: [record("x.md", "kanban_order: V1"), record("y.md", "kanban_order: V1")],
                                collapsed: false)
        #expect(throws: BaseWarning.self) { try BaseEngine.drop("d.md", into: column, at: 1, columns: [column]) }
    }

    @Test("Troca só as linhas do grupo, do kanban_order e do updated; o resto fica byte a byte")
    func surgicalWrite() throws {
        let text = "---\r\ntype: task\r\nstatus: \"To Do\"   # coluna\r\ntags: [a, b]\r\nkanban_order: V2V\r\n"
            + "updated: 2026-01-01\r\n---\r\nCorpo [[x]]\r\n"
        let write = CardWrite(path: "t.md", group: .set(.text("Done")), order: "Uz")
        #expect(try BaseEngine.movingCard(text, property: "status", write: write, today: "2026-12-18")
                == "---\r\ntype: task\r\nstatus: \"Done\"   # coluna\r\ntags: [a, b]\r\nkanban_order: Uz\r\n"
                + "updated: 2026-12-18\r\n---\r\nCorpo [[x]]\r\n")
    }

    @Test("Sem updated não ganha o campo; sem kanban_order ganha no fim; (No value) apaga a chave")
    func addAndRemove() throws {
        #expect(try BaseEngine.movingCard("---\nstatus: To Do\n---\n", property: "status",
                                          write: CardWrite(path: "t.md", group: .set(.text("In Progress")), order: "V0"),
                                          today: "2026-12-18")
                == "---\nstatus: In Progress\nkanban_order: V0\n---\n")
        #expect(try BaseEngine.movingCard("---\nstatus: Done\nkanban_order: V1\nupdated: 2026-01-01\n---\nx",
                                          property: "status", write: CardWrite(path: "t.md", group: .remove, order: "V2"),
                                          today: "2026-12-18")
                == "---\nkanban_order: V2\nupdated: 2026-12-18\n---\nx")
        #expect(try BaseEngine.movingCard("---\nstatus: Done\nkanban_order: V1\n---\n", property: "status",
                                          write: CardWrite(path: "t.md", group: .keep, order: "V1"), today: "2026-12-18")
                == nil, "nada muda: nada é gravado")
    }

    @Test("Valor complexo não é editado; chave que o YAML leria como outra coisa também não")
    func refusals() {
        #expect(throws: BaseWarning.self) {
            try BaseEngine.movingCard("---\nstatus:\n  a: 1\n---\n", property: "status",
                                      write: CardWrite(path: "t.md", group: .set(.text("Done")), order: "V0"), today: "x")
        }
        #expect(throws: BaseWarning.self) {
            try BaseEngine.movingCard("---\nstatus: A\n---\n", property: "status",
                                      write: CardWrite(path: "t.md", group: .keep, order: "True"), today: "x")
        }
    }

    @Test("Pelo VaultWriter: grava as notas, nunca o .base, e respeita as áreas protegidas")
    func throughWriter() throws {
        let root = TestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = "views:\n  - type: kanban\n    name: K\n    groupBy:\n      property: status\n"
        try TestSupport.write(base, to: root.appending(path: "P/Tasks.base"))
        try TestSupport.write("---\nstatus: To Do\nkanban_order: V1\nupdated: 2026-01-01\n---\ncorpo\n",
                              to: root.appending(path: "P/Tasks/t.md"))
        try TestSupport.write("---\nstatus: Done\n---\n", to: root.appending(path: "P/Tasks/u.md"))
        try TestSupport.write("---\nstatus: To Do\n---\n", to: root.appending(path: "4. Arquivo/velha.md"))
        let writer = try VaultWriter(vaultURL: root)
        let writes = [CardWrite(path: "P/Tasks/t.md", group: .set(.text("Done")), order: "V0"),
                      CardWrite(path: "P/Tasks/u.md", group: .keep, order: "V1")]
        #expect(try VaultModel.moveCard(writes, property: "status", writer: writer, today: "2026-12-18") == 2)
        #expect(try VaultModel.moveCard(writes, property: "status", writer: writer, today: "2026-12-18") == 0)
        #expect(try String(contentsOf: root.appending(path: "P/Tasks/t.md"), encoding: .utf8)
                == "---\nstatus: Done\nkanban_order: V0\nupdated: 2026-12-18\n---\ncorpo\n")
        #expect(try String(contentsOf: root.appending(path: "P/Tasks/u.md"), encoding: .utf8)
                == "---\nstatus: Done\nkanban_order: V1\n---\n")
        #expect(try String(contentsOf: root.appending(path: "P/Tasks.base"), encoding: .utf8) == base)
        // Uma nota protegida no meio: nenhuma é gravada.
        let mixed = [CardWrite(path: "P/Tasks/u.md", group: .set(.text("To Do")), order: "V2"),
                     CardWrite(path: "4. Arquivo/velha.md", group: .set(.text("Done")), order: "V3")]
        #expect(throws: VaultWriteError.self) {
            try VaultModel.moveCard(mixed, property: "status", writer: writer, today: "2026-12-18")
        }
        #expect(try String(contentsOf: root.appending(path: "P/Tasks/u.md"), encoding: .utf8)
                == "---\nstatus: Done\nkanban_order: V1\n---\n")
        #expect(try String(contentsOf: root.appending(path: "4. Arquivo/velha.md"), encoding: .utf8)
                == "---\nstatus: To Do\n---\n")
    }
}

@Suite("Bases: barra lateral")
@MainActor
struct BaseSidebarTests {
    @Test("A linha da seção Bases abre o arquivo e a seleção fica nela")
    func baseRowOpensFile() {
        let nav = Navigator()
        nav.sidebarSelection = SidebarNode.baseID("P/Tasks.base")
        nav.sidebarSelected(nav.sidebarSelection)
        #expect(nav.current?.path == "P/Tasks.base")
        #expect(nav.sidebarSelection == SidebarNode.baseID("P/Tasks.base"))
        #expect(nav.selectedFolder == "P")
        nav.setBaseTab(2, for: "P/Tasks.base")
        nav.open("P/nota.md")
        nav.goBack()
        #expect(nav.current?.path == "P/Tasks.base")
        #expect(nav.baseTab(for: "P/Tasks.base") == 2, "volta para a mesma aba")
    }
}
