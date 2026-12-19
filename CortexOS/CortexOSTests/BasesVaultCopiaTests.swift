import Foundation
import JavaScriptCore
import Testing
@testable import CortexOS

/// Critério do M3: as 19 visões dos 6 `.base` da cópia mostram as notas certas.
///
/// Sem o Obsidian para comparar, as regras de cada `.base` estão escritas aqui à mão, com um leitor de
/// frontmatter próprio (linhas `chave: valor`, aspas tiradas à mão), sobre todos os arquivos da cópia.
/// O motor do app (`BaseDefinition` + `BaseEngine`) precisa chegar exatamente às mesmas notas.
/// As mensagens de falha mostram só nomes de visões e contagens (nada do Diário).
@Suite("Bases na vault-copia", .enabled(if: TestSupport.hasVaultCopia, "vault-copia/ não existe"))
struct BasesVaultCopiaTests {
    /// Uma nota lida à mão: valores crus (com aspas, se tinham).
    struct HandNote {
        let path: String
        let raw: [String: String]

        func inFolder(_ folder: String) -> Bool { path.hasPrefix(folder + "/") }

        /// Texto da propriedade: com ou sem aspas, mas nunca `true`/`false`/número sem aspas.
        func text(_ key: String) -> String? {
            guard let value = raw[key], !value.isEmpty else { return nil }
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                return String(value.dropFirst().dropLast())
            }
            return value
        }

        func isTrue(_ key: String) -> Bool { raw[key] == "true" }
    }

    struct Expected {
        let base: String
        let view: String
        let rule: @Sendable (HandNote) -> Bool
    }

    static let formacao = "1. Projetos/Formação Backend & AI/Formação.base"
    static let ideias = "1. Projetos/Ideias.base"
    static let projetos = "1. Projetos/Projetos.base"
    static let tasks = "1. Projetos/Tasks.base"
    static let diary = "2. Areas/Diary/Diary.base"
    static let prompts = "3. Recursos/Ferramentas/Prompts.base"

    /// As 19 visões, com as regras copiadas à mão de cada `.base`.
    static let expected: [Expected] = {
        let semana: @Sendable (HandNote) -> Bool = { n in n.inFolder("1. Projetos/Formação Backend & AI/Semanas") && n.text("type") == "study_week" }
        let ideia: @Sendable (HandNote) -> Bool = { n in n.inFolder("1. Projetos/_Ideias") && n.text("type") == "idea" }
        let projeto: @Sendable (HandNote) -> Bool = { n in n.inFolder("1. Projetos") && n.text("type") == "project" }
        let task: @Sendable (HandNote) -> Bool = { n in n.inFolder("1. Projetos/Tasks") && n.text("type") == "task" }
        let dia: @Sendable (HandNote) -> Bool = { n in n.inFolder("2. Areas/Diary") && n.text("type") == "diary" }
        let prompt: @Sendable (HandNote) -> Bool = { n in n.inFolder("3. Recursos/Ferramentas/Prompts") && n.text("type") == "prompt" }
        return [
            Expected(base: formacao, view: "Semanas da Formação", rule: semana),
            Expected(base: ideias, view: "Todas as Ideias", rule: ideia),
            Expected(base: ideias, view: "Laboratórios de Curiosidade", rule: { ideia($0) && $0.text("category") == "lab" }),
            Expected(base: ideias, view: "Produtos e Ferramentas", rule: { ideia($0) && $0.text("category") != "lab" }),
            Expected(base: projetos, view: "Projetos Ativos", rule: { projeto($0) && $0.text("status") == "active" }),
            Expected(base: projetos, view: "Planejados e Pausados",
                     rule: { projeto($0) && $0.text("status") != "active" && $0.text("status") != "archived" }),
            Expected(base: projetos, view: "Todos os Projetos", rule: projeto),
            Expected(base: tasks, view: "Tasks", rule: task),
            Expected(base: tasks, view: "Por Projeto", rule: task),
            Expected(base: tasks, view: "Abertas por Prioridade", rule: { task($0) && $0.text("status") != "Done" }),
            Expected(base: diary, view: "Todos os dias", rule: dia),
            Expected(base: diary, view: "Corpo e hábitos", rule: dia),
            Expected(base: diary, view: "Mente", rule: dia),
            Expected(base: diary, view: "Execução, Metas e Ideias", rule: dia),
            Expected(base: prompts, view: "Ativos", rule: { prompt($0) && $0.text("status") == "active" }),
            Expected(base: prompts, view: "Favoritos",
                     rule: { prompt($0) && $0.text("status") == "active" && $0.isTrue("favorito") }),
            Expected(base: prompts, view: "Candidatos a Skill",
                     rule: { prompt($0) && $0.isTrue("skill_candidate") && $0.text("status") != "promoted"
                         && $0.text("status") != "archived" }),
            Expected(base: prompts, view: "Promovidos a Skill", rule: { prompt($0) && $0.text("status") == "promoted" }),
            Expected(base: prompts, view: "Todos os Prompts", rule: prompt),
        ]
    }()

    /// Leitor independente: só linhas `chave: valor` de primeiro nível entre as cercas `---`.
    static func handRead(_ path: String) -> HandNote {
        guard path.hasSuffix(".md"),
              let text = try? String(contentsOf: TestSupport.vaultCopia.appending(path: path), encoding: .utf8)
        else { return HandNote(path: path, raw: [:]) }
        var raw: [String: String] = [:]
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return HandNote(path: path, raw: [:]) }
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            guard let match = line.wholeMatch(of: /([A-Za-z0-9_\-]+):(?:[ \t]+(.*))?/) else { continue }
            var value = String(match.2 ?? "")
            if let hash = value.range(of: " #"), !value.hasPrefix("\""), !value.hasPrefix("'") {
                value = String(value[..<hash.lowerBound])
            }
            if raw[String(match.1)] == nil { raw[String(match.1)] = value.trimmingCharacters(in: .whitespaces) }
        }
        return HandNote(path: path, raw: raw)
    }

    @Test("As 19 visões dos 6 .base mostram as notas da avaliação à mão")
    func nineteenViews() throws {
        let files = TestSupport.filesOnDisk()
        let bases = files.filter { $0.hasSuffix(".base") }
        #expect(Set(bases) == Set(Self.expected.map(\.base)), "a cópia tem \(bases.count) .base")

        let notes = files.map(Self.handRead)
        let records = BaseEngine.loadRecords(vaultURL: TestSupport.vaultCopia)
        let readsAll = Set(records.map(\.path)) == Set(files)
        #expect(readsAll, "o motor lê todos os arquivos da cópia: \(records.count) de \(files.count)")

        var checked = 0
        var lines: [String] = []
        for basePath in Set(Self.expected.map(\.base)).sorted() {
            let text = try String(contentsOf: TestSupport.vaultCopia.appending(path: basePath), encoding: .utf8)
            let base = BaseDefinition(text: text)
            #expect(base.unsupported.isEmpty, "\(basePath): \(base.unsupported)")
            let results = BaseEngine.run(base, records: records)
            let expectedViews = Self.expected.filter { $0.base == basePath }
            #expect(results.map(\.view.name) == expectedViews.map(\.view), "\(basePath): nomes das visões")
            for (result, expected) in zip(results, expectedViews) {
                let byEngine = Set(result.rows.map(\.path))
                let byHand = Set(notes.filter(expected.rule).map(\.path))
                let same = byEngine == byHand
                let label = "\(VaultPath.displayName(basePath)) › \(expected.view)"
                #expect(result.warnings.isEmpty, "\(label): \(result.warnings)")
                #expect(same, "\(label): motor \(byEngine.count), à mão \(byHand.count); só no motor: \(byEngine.subtracting(byHand).map(TestSupport.safe).sorted()); só à mão: \(byHand.subtracting(byEngine).map(TestSupport.safe).sorted())")
                checked += 1
                lines.append("\(label): \(byEngine.count)")
            }
        }
        #expect(checked == 19)
        print("Bases conferidas:\n" + lines.joined(separator: "\n"))
    }

    @Test("A ordem de cada tabela segue a primeira chave do sort (conferida à mão)")
    func sortOrder() throws {
        let records = BaseEngine.loadRecords(vaultURL: TestSupport.vaultCopia)
        for basePath in Set(Self.expected.map(\.base)).sorted() {
            let text = try String(contentsOf: TestSupport.vaultCopia.appending(path: basePath), encoding: .utf8)
            let base = BaseDefinition(text: text)
            for result in BaseEngine.run(base, records: records) where result.view.kind == .table {
                guard let key = result.view.sort.first else { continue }
                let values: [String?] = result.rows.map { row in
                    switch key.property {
                    case .fileName: return VaultPath.name(row.path)
                    case .note(let name): return Self.handRead(row.path).text(name)
                    }
                }
                var ok = true
                for (a, b) in zip(values, values.dropFirst()) {
                    guard let a, let b else {
                        // Vazios só no fim.
                        if a == nil && b != nil { ok = false }
                        continue
                    }
                    let order: ComparisonResult
                    if let x = Double(a), let y = Double(b) {
                        order = x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame
                    } else if (a == "true" || a == "false") && (b == "true" || b == "false") {
                        order = a == b ? .orderedSame : (a == "false" ? .orderedAscending : .orderedDescending)
                    } else {
                        order = a.localizedStandardCompare(b)
                    }
                    if order == (key.ascending ? .orderedDescending : .orderedAscending) { ok = false }
                }
                #expect(ok, "\(VaultPath.displayName(basePath)) › \(result.view.name): fora da ordem de \(key.property.id)")
            }
        }
    }

    @Test("Kanban de Tasks: colunas do boardColumns e todos os cards em alguma coluna")
    func tasksBoard() throws {
        let text = try String(contentsOf: TestSupport.vaultCopia.appending(path: Self.tasks), encoding: .utf8)
        let base = BaseDefinition(text: text)
        let result = try #require(BaseEngine.run(base, records: BaseEngine.loadRecords(vaultURL: TestSupport.vaultCopia))
            .first { $0.view.kind == .kanban })
        let columns = try BaseEngine.columns(for: result.view, rows: result.rows).get()
        #expect(Array(columns.map(\.name).prefix(4)) == ["To Do", "In Progress", "To review", "Done"])
        #expect(Set(columns.flatMap(\.cards).map(\.path)) == Set(result.rows.map(\.path)))
        #expect(columns.flatMap(\.cards).count == result.rows.count)
        for column in columns {
            for card in column.cards {
                #expect(Self.handRead(card.path).text("status") ?? BaseEngine.noValueColumn == column.name)
            }
        }
    }

    /// As chaves do `kanban_order` do app contra o código do próprio Base Board instalado na cópia: o trecho
    /// `fractional-indexing` + `order.ts` do `main.js` roda no JavaScriptCore e dá as mesmas respostas.
    @Test("kanban_order: o app calcula as mesmas chaves que o main.js do Base Board")
    func orderKeysMatchThePlugin() throws {
        let main = try String(contentsOf: TestSupport.vaultCopia.appending(path: ".obsidian/plugins/base-board/main.js"),
                              encoding: .utf8)
        let start = try #require(main.range(of: "// node_modules/fractional-indexing/src/index.js"))
        let end = try #require(main.range(of: "// src/column.ts", range: start.upperBound..<main.endIndex))
        let context = try #require(JSContext())
        context.evaluateScript(String(main[start.lowerBound..<end.lowerBound]))
        context.evaluateScript("""
        function wellFormed(s) { try { encodeURIComponent(s); return true; } catch (e) { return false; } }
        function between(a, b) {
            try { var k = generateOrderKey(a, b); return wellFormed(k) ? k : "MEIO-EMOJI"; } catch (e) { return "ERRO"; }
        }
        function many(a, b, n) { try { return generateOrderKeys(a, b, n).join(","); } catch (e) { return "ERRO"; } }
        """)
        func plugin(_ a: String?, _ b: String?) -> String {
            context.objectForKeyedSubscript("between")?.call(withArguments: [a ?? NSNull(), b ?? NSNull()])?.toString() ?? "?"
        }
        // Chaves de verdade: as da cópia e uma cadeia de inserções no começo, no fim e no meio.
        var keys = Set(["V0", "V1", "V2", "V2V", "Uy", "Uz", "W00", "Tzz", "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"])
        var chain = ["V0"]
        for step in 0..<200 {
            let next: String?
            switch step % 3 {
            case 0: next = try? OrderKey.between(nil, chain.first)
            case 1: next = try? OrderKey.between(chain.last, nil)
            default:
                let i = (step * 7) % max(chain.count - 1, 1)
                next = chain.count > 1 ? try? OrderKey.between(chain[i], chain[i + 1]) : nil
            }
            guard let next else { continue }
            chain.append(next)
            chain.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            keys.insert(next)
        }
        let sorted = keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var compared = 0
        for (i, a) in sorted.enumerated() {
            let swift = (try? OrderKey.between(a, nil)) ?? "ERRO"
            #expect(swift == plugin(a, nil), "\(a) → fim")
            #expect(((try? OrderKey.between(nil, a)) ?? "ERRO") == plugin(nil, a), "começo → \(a)")
            for b in sorted[(i + 1)...].prefix(6) {
                #expect(((try? OrderKey.between(a, b)) ?? "ERRO") == plugin(a, b), "\(a) … \(b)")
                compared += 1
            }
        }
        let n = try #require(context.objectForKeyedSubscript("many"))
        for (a, b, count) in [(nil, nil, 7), ("V0", "V1", 5), (nil, "V0", 4), ("V2", nil, 3)] as [(String?, String?, Int)] {
            let swift = ((try? OrderKey.keys(between: a, b, count: count)) ?? []).joined(separator: ",")
            #expect(swift == n.call(withArguments: [a ?? NSNull(), b ?? NSNull(), count])?.toString())
        }
        // Inválidas e iguais: o plugin dá erro e o app também.
        for (a, b) in [("V1", "V1"), ("a0", nil), ("", nil), ("V10", nil)] as [(String, String?)] {
            #expect(((try? OrderKey.between(a, b)) ?? "ERRO") == plugin(a, b), "\(a)")
        }
        // Caracteres fora dos 62 dígitos: o app aceita as mesmas chaves (isOrderKey) e calcula o mesmo; quando
        // o plugin escreveria uma chave sem sentido ("undefined", metade de emoji), o app recusa.
        let isOrderKey = try #require(context.objectForKeyedSubscript("isOrderKey"))
        let strange = ["V1-", "V-", "V1~", "V1 ", "V1é", "V1-V", "V\u{100}", "V1\u{100}", "V1😀", "U😀", "Vz~", "z~", "-V1",
                       "V1_", "V1.5", "V1-0", "V~~"]
        let mixed = (strange + ["V0", "V1", "V1V", "V2", "Uz", "W00"]).sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        func app(_ a: String?, _ b: String?) -> String {
            do { return try OrderKey.between(a, b) } catch is OrderKey.Nonsense { return "SEM SENTIDO" } catch { return "ERRO" }
        }
        var strangeCompared = 0
        for a in mixed {
            #expect(OrderKey.isValid(a) == isOrderKey.call(withArguments: [a])?.toBool(), "isOrderKey(\(a))")
            for b in [nil] + mixed.map(Optional.some) where b != a {
                for (x, y) in [(a, b), (b, a)] as [(String?, String?)] {
                    let mine = app(x, y), theirs = plugin(x, y)
                    if mine == "SEM SENTIDO" {
                        #expect(theirs.contains("undefined") || theirs == "MEIO-EMOJI", "\(x ?? "nil") … \(y ?? "nil"): \(theirs)")
                    } else {
                        #expect(mine == theirs, "\(x ?? "nil") … \(y ?? "nil")")
                    }
                    strangeCompared += 1
                }
            }
        }
        print("kanban_order: \(strangeCompared) pares com caracteres fora dos 62 dígitos")
        print("kanban_order: \(sorted.count) chaves e \(compared) pares comparados com o main.js")
    }

    /// Decisão 4 do M1, conferida à mão sobre a cópia: `[[AGENTS]]` sem pasta leva ao AGENTS.md da raiz,
    /// mesmo de dentro de uma pasta que tem o seu próprio AGENTS.md; com pasta, leva àquele arquivo.
    @Test("Links [[AGENTS]] reais: avaliação à mão (decisão 4 do M1)")
    func agentsLinks() throws {
        let files = TestSupport.filesOnDisk()
        let agents = files.filter { VaultPath.name($0) == "AGENTS.md" }
        #expect(agents.count > 1, "o caso só existe com mais de um AGENTS.md")
        let resolver = LinkResolver(paths: files)
        var total = 0, fromOwnFolder = 0
        var wrong: [String] = []
        for path in files where path.hasSuffix(".md") {
            guard let text = try? String(contentsOf: TestSupport.vaultCopia.appending(path: path), encoding: .utf8) else { continue }
            for match in text.matches(of: /!?\[\[([^\]|#\n]*AGENTS(?:\.md)?)(?:[#|][^\]\n]*)?\]\]/) {
                let linkpath = String(match.1)
                guard VaultPath.displayName(linkpath + (linkpath.hasSuffix(".md") ? "" : ".md")) == "AGENTS" else { continue }
                total += 1
                let bare = linkpath.hasSuffix(".md") ? String(linkpath.dropLast(3)) : linkpath
                let expected = bare.contains("/") ? agents.first { $0 == bare + ".md" || $0.hasSuffix("/" + bare + ".md") }
                    : "AGENTS.md"
                let ownFolder = VaultPath.folder(path)
                if !ownFolder.isEmpty, agents.contains(ownFolder + "/AGENTS.md"), !bare.contains("/") { fromOwnFolder += 1 }
                if resolver.resolve(linkpath, from: path) != expected {
                    wrong.append("\(TestSupport.safe(path)) → \(linkpath)")
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) links fora da regra: \(wrong.prefix(10))")
        print("Links para AGENTS: \(total), dos quais \(fromOwnFolder) de dentro de uma pasta com AGENTS.md próprio")
    }
}
