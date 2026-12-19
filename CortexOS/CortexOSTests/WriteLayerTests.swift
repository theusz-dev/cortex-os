import Foundation
import Testing
@testable import CortexOS

/// Camada de escrita do M2. Os textos são sintéticos; os testes que gravam usam pastas temporárias.
@Suite("Divisão frontmatter/corpo")
struct NoteSourceTests {
    @Test("Ida e volta exata", arguments: [
        "sem frontmatter\n",
        "",
        "---\ntype: study\n---\n# Título\ncorpo\n",
        "---\ntype: study\n---",
        "---\ntype: study\n---\n",
        "---\n---\ncorpo",
        "\u{FEFF}---\na: 1\n---\ncorpo",
        "---\r\na: 1\r\n---\r\ncorpo\r\n",
        "--- \na: 1\n---  \ncorpo",
        "---\nsem fechamento\ncorpo\n",
        "texto\n---\na: 1\n---\n",
        "---\na: 1\n---\n\n\n",
    ])
    func roundTrip(raw: String) {
        let source = NoteSource(raw)
        #expect(source.joined() == raw)
        #expect(source.bodyStartLine == NoteText(raw).bodyStartLine || raw.unicodeScalars.contains("\r"))
    }

    @Test func splitsLikeTheIndex() {
        let raw = "---\ntype: study\ntags: [a]\n---\n# Título\ncorpo"
        let source = NoteSource(raw)
        #expect(source.frontmatter?.lines == ["type: study", "tags: [a]"])
        #expect(source.body == "# Título\ncorpo")
        #expect(source.body == NoteText(raw).body)
    }

    @Test func bodyAddedAfterUnterminatedFrontmatter() {
        var source = NoteSource("---\na: 1\n---")
        source.body = "novo"
        #expect(source.joined() == "---\na: 1\n---\nnovo")
    }
}

@Suite("YAML cirúrgico (regra 4)")
struct FrontmatterTests {
    static let sample = """
        type: study        # tipo da nota
        status: seed
        title: "Com: aspas"
        single: 'it''s'
        tags: [a, "b, c"]
        related:
          - "[[X]]"
          - Y
        empty:
        nested:
          a: 1
        mapa: {a: 1}
        """

    var frontmatter: Frontmatter { Frontmatter(lines: Self.sample.components(separatedBy: "\n")) }

    @Test func readsValues() {
        let fm = frontmatter
        #expect(fm.value("type") == .text("study"))
        #expect(fm.value("status") == .text("seed"))
        #expect(fm.value("title") == .text("Com: aspas"))
        #expect(fm.value("single") == .text("it's"))
        #expect(fm.value("tags") == .list(["a", "b, c"]))
        #expect(fm.value("related") == .list(["[[X]]", "Y"]))
        #expect(fm.value("empty") == .empty)
        #expect(fm.value("nested")?.isEditable == false)
        #expect(fm.value("mapa")?.isEditable == false)
        #expect(fm.entries.map(\.key) == ["type", "status", "title", "single", "tags", "related", "empty", "nested", "mapa"])
    }

    /// Só as linhas da chave mudam; todas as outras ficam iguais.
    private func changed(_ key: String, _ value: FrontmatterValue) -> (before: [String], after: [String]) {
        var fm = frontmatter
        let before = fm.lines
        fm.set(key, to: value)
        return (before, fm.lines)
    }

    @Test func changesOnlyThatLine() {
        let (before, after) = changed("status", .text("active"))
        #expect(after.count == before.count)
        for (index, line) in before.enumerated() where index != 1 { #expect(after[index] == line) }
        #expect(after[1] == "status: active")
    }

    @Test func keepsCommentsAndQuotes() {
        #expect(changed("type", .text("idea")).after[0] == "type: idea        # tipo da nota")
        #expect(changed("title", .text("Novo")).after[2] == "title: \"Novo\"")
        #expect(changed("single", .text("d'água")).after[3] == "single: 'd''água'")
    }

    @Test func listsKeepTheirStyle() {
        #expect(changed("tags", .list(["a", "x y"])).after[4] == "tags: [a, x y]")
        let block = changed("related", .list(["[[Z]]", "W"])).after
        #expect(Array(block[5...7]) == ["related:", "  - \"[[Z]]\"", "  - W"])
    }

    @Test func emptyAndNewKeys() {
        #expect(changed("empty", .text("x")).after[8] == "empty: x")
        #expect(changed("status", .text("")).after[1] == "status:")
        let added = changed("updated", .text("2026-12-18")).after
        #expect(added.last == "updated: 2026-12-18")
        #expect(changed("novo", .list(["a"])).after.last == "novo: [a]")
    }

    @Test func complexValuesAreNeverRewritten() {
        let (before, after) = changed("nested", .text("x"))
        #expect(before == after)
    }

    @Test func sameValueRewritesNothing() {
        var fm = Frontmatter(lines: ["weird:   valor   ", "q: \"a\""])
        let before = fm.lines
        fm.set("weird", to: .text("valor"))
        fm.set("q", to: .text("a"))
        #expect(fm.lines == before)
    }

    @Test func quotesWhenNeeded() {
        var fm = Frontmatter(lines: ["a: x"])
        fm.set("a", to: .text("[[Link]]"))
        #expect(fm.lines == ["a: \"[[Link]]\""])
        fm.set("a", to: .text("chave: valor"))
        #expect(fm.lines == ["a: \"chave: valor\""])
        fm.set("a", to: .list(["x, y", "z"]))
        #expect(fm.lines == ["a: [\"x, y\", z]"])
        #expect(fm.value("a") == .list(["x, y", "z"]))
    }

    @Test func keepsCRLF() {
        var fm = Frontmatter(lines: ["a: 1\r", "b: 2\r"])
        fm.set("a", to: .text("3"))
        fm.set("c", to: .text("4"))
        #expect(fm.lines == ["a: 3\r", "b: 2\r", "c: 4\r"])
    }

    @Test("Regra 5: updated vira hoje só se já existe")
    func touchUpdated() {
        var with = Frontmatter(lines: ["type: study", "updated: 2026-01-01", "tags: []"])
        let first = with.touchUpdated(today: "2026-12-18")
        #expect(first)
        #expect(with.lines == ["type: study", "updated: 2026-12-18", "tags: []"])
        let second = with.touchUpdated(today: "2026-12-18")
        #expect(!second)

        var without = Frontmatter(lines: ["type: study"])
        let touched = without.touchUpdated(today: "2026-12-18")
        #expect(!touched)
        #expect(without.lines == ["type: study"])

        var quoted = Frontmatter(lines: ["updated: \"2026-01-01\""])
        quoted.touchUpdated(today: "2026-12-18")
        #expect(quoted.lines == ["updated: \"2026-12-18\""])
    }
}

@Suite("Gravação no vault (regras 2, 3, 8 e 10)")
struct VaultWriterTests {
    let root = TestSupport.temporaryDirectory()

    private func makeWriter() throws -> VaultWriter {
        try FileManager.default.createDirectory(at: root.appending(path: ".obsidian"), withIntermediateDirectories: true)
        return try VaultWriter(vaultURL: root)
    }

    private func contents(_ path: String) -> String? {
        FileManager.default.contents(atPath: root.appending(path: path).path).map { String(decoding: $0, as: UTF8.self) }
    }

    private func visibleFiles(in folder: String = "") -> [String] {
        let url = folder.isEmpty ? root : root.appending(path: folder)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    @Test func refusesTheRealVault() {
        let real = URL(filePath: NSHomeDirectory() + "/Library/Mobile Documents/iCloud~md~obsidian/Documents/Cortex")
        #expect(throws: VaultWriteError.blocked) { try VaultWriter(vaultURL: real) }
    }

    @Test func savesAtomicallyWithoutLeftovers() throws {
        let writer = try makeWriter()
        try TestSupport.write("antes\n", to: root.appending(path: "Nota.md"))
        let (_, snapshot) = try writer.read("Nota.md")
        let saved = try writer.save("Nota.md", data: Data("depois\n".utf8), expecting: snapshot)
        #expect(contents("Nota.md") == "depois\n")
        #expect(visibleFiles() == [".obsidian", "Nota.md"])
        #expect(saved.sameContent(as: try writer.read("Nota.md").snapshot))
    }

    @Test("Regra 3: disco mudou → não grava")
    func detectsConflicts() throws {
        let writer = try makeWriter()
        try TestSupport.write("original", to: root.appending(path: "Nota.md"))
        let (_, snapshot) = try writer.read("Nota.md")
        try TestSupport.write("mudou no Obsidian", to: root.appending(path: "Nota.md"))
        #expect(throws: VaultWriteError.conflict(path: "Nota.md", existsOnDisk: true)) {
            try writer.save("Nota.md", data: Data("minha".utf8), expecting: snapshot)
        }
        #expect(contents("Nota.md") == "mudou no Obsidian")

        try FileManager.default.removeItem(at: root.appending(path: "Nota.md"))
        #expect(throws: VaultWriteError.conflict(path: "Nota.md", existsOnDisk: false)) {
            try writer.save("Nota.md", data: Data("minha".utf8), expecting: snapshot)
        }
    }

    @Test func touchingWithoutChangingIsNotAConflict() throws {
        let writer = try makeWriter()
        let url = root.appending(path: "Nota.md")
        try TestSupport.write("igual", to: url)
        let (_, snapshot) = try writer.read("Nota.md")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: url.path)
        try writer.save("Nota.md", data: Data("nova".utf8), expecting: snapshot)
        #expect(contents("Nota.md") == "nova")
    }

    @Test("Regra 10: áreas protegidas", arguments: [
        "3. Recursos/Templates/Ideia.md", "4. Arquivo/Velha.md", ".obsidian/app.md", ".trash/x.md",
        "1. Projetos/Projetos.base", "Desenho.excalidraw.md", "Images/foto.png", "fluxo.canvas",
    ])
    func refusesProtectedPaths(path: String) throws {
        let writer = try makeWriter()
        let url = root.appending(path: path)
        try TestSupport.write("intacto", to: url)
        #expect(WriteProtection.reason(for: path) != nil)
        #expect(throws: VaultWriteError.self) {
            try writer.save(path, data: Data("x".utf8), expecting: FileSnapshot(data: Data("intacto".utf8), modified: nil))
        }
        #expect(throws: VaultWriteError.self) { try writer.overwrite(path, data: Data("x".utf8)) }
        #expect(throws: VaultWriteError.self) { try writer.moveToTrash(path) }
        #expect(contents(path) == "intacto")
    }

    @Test func createsOnlyNewFiles() throws {
        let writer = try makeWriter()
        try FileManager.default.createDirectory(at: root.appending(path: "0. Inbox"), withIntermediateDirectories: true)
        try writer.create("0. Inbox/Nova.md", data: Data("oi".utf8))
        #expect(contents("0. Inbox/Nova.md") == "oi")
        #expect(throws: VaultWriteError.alreadyExists(path: "0. Inbox/Nova.md")) {
            try writer.create("0. Inbox/Nova.md", data: Data("de novo".utf8))
        }
        #expect(contents("0. Inbox/Nova.md") == "oi")
        #expect(throws: VaultWriteError.self) { try writer.create("Pasta que não existe/Nova.md", data: Data()) }
        #expect(visibleFiles(in: "0. Inbox") == ["Nova.md"])
    }

    @Test("Regra 8: apagar move para a .trash/")
    func movesToTrash() throws {
        let writer = try makeWriter()
        try TestSupport.write("um", to: root.appending(path: "A/Nota.md"))
        try TestSupport.write("dois", to: root.appending(path: "B/Nota.md"))
        #expect(try writer.moveToTrash("A/Nota.md") == ".trash/Nota.md")
        #expect(try writer.moveToTrash("B/Nota.md") == ".trash/Nota 1.md")
        #expect(contents(".trash/Nota.md") == "um")
        #expect(contents(".trash/Nota 1.md") == "dois")
        #expect(contents("A/Nota.md") == nil)
    }

    @Test func conflictCopyNames() throws {
        let writer = try makeWriter()
        #expect(writer.conflictCopyPath(for: "Pasta/Nota.md", date: "2026-12-18") == "Pasta/Nota (conflito 2026-12-18).md")
        try TestSupport.write("x", to: root.appending(path: "Pasta/Nota (conflito 2026-12-18).md"))
        #expect(writer.conflictCopyPath(for: "Pasta/Nota.md", date: "2026-12-18") == "Pasta/Nota (conflito 2026-12-18 2).md")
    }
}

@Suite("Templates e nomes (regras 6 e 7)")
struct TemplateAndNameTests {
    let date: Date = {
        var c = DateComponents(year: 2026, month: 3, day: 7, hour: 9, minute: 5)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")
        return Calendar(identifier: .gregorian).date(from: c)!
    }()
    let zone = TimeZone(identifier: "America/Sao_Paulo")!

    @Test func replacesOnlyTitleAndDate() {
        let template = "---\ncreated: {{date:YYYY-MM-DD}}\nd: {{date}}\n---\n# 💡 {{title}}\n{{VARIAVEL}} {{time}} {{ title }} {{date:DD/MM/YY HH:mm}} {{"
        let out = TemplateRenderer.render(template, title: "Minha Nota", date: date, timeZone: zone)
        #expect(out == "---\ncreated: 2026-03-07\nd: 2026-03-07\n---\n# 💡 Minha Nota\n{{VARIAVEL}} {{time}} Minha Nota 07/03/26 09:05 {{")
    }

    @Test func momentLiterals() {
        #expect(MomentFormat.format("[Semana] YYYY-M-D", date: date, timeZone: zone) == "Semana 2026-3-7")
    }

    @Test("Nomes aceitos", arguments: ["Go - Interfaces e Composição", "  Nota com espaço  ", "C++ & Rust (2026)"])
    func acceptsNames(name: String) {
        #expect((try? FileNameRules.validate(name).get()) == VaultPath.nfc(name.trimmingCharacters(in: .whitespaces)))
    }

    @Test("Nomes recusados", arguments: ["", "   ", "Pergunta?", "a:b", "x*y", "\"aspas\"", "<tag>", "a|b",
                                          "pasta/nota", ".oculta", "Ideia 💡", "Foguete 🚀", "Estrela ⭐", "Link [[x]]", "a#b"])
    func refusesNames(name: String) {
        #expect(throws: FileNameError.self) { try FileNameRules.validate(name).get() }
    }

    @Test func normalizesToNFC() throws {
        let decomposed = "Cafe\u{301}"
        let name = try FileNameRules.validate(decomposed).get()
        #expect(name.unicodeScalars.count == 4)
    }

    @Test(.enabled(if: TestSupport.hasVaultCopia, "vault-copia ausente"))
    func realTemplatesRender() throws {
        let templates = TestSupport.filesOnDisk().filter { $0.hasPrefix("3. Recursos/Templates/") && $0.hasSuffix(".md") }
        #expect(templates.count >= 10)
        for path in templates {
            let raw = try NoteFile.read(TestSupport.vaultCopia.appending(path: path))
            let out = TemplateRenderer.render(raw, title: "Título", date: date, timeZone: zone)
            #expect(!out.contains("{{title}}") && !out.contains("{{date"), "\(path)")
            #expect(out.components(separatedBy: "{{VARIAVEL}}").count == raw.components(separatedBy: "{{VARIAVEL}}").count)
            if let fm = NoteSource(out).frontmatter {
                #expect(fm.text("type") != nil, "\(path) sem type")
            }
        }
    }
}

@Suite("Adicionar propriedades")
struct AddPropertiesTests {
    static let templates = [
        NoteTemplate(path: "3. Recursos/Templates/Ideia.md",
                     raw: "---\ntype: idea\nstatus: seed\ncategory: product\neffort: m\ncreated: {{date:YYYY-MM-DD}}\ntags: []\n---\n# {{title}}\n",
                     type: "idea"),
    ]

    @Test func usesTheTemplateWithRequiredFieldsEmpty() {
        let block = TemplateLibrary.frontmatter(type: "idea", notePath: "1. Projetos/_Ideias/Nova.md",
                                                templates: Self.templates, date: VaultDate.parse("2026-12-18")!)
        #expect(block.lines == ["type: idea", "status:", "category:", "effort:", "created: 2026-12-18", "tags: []",
                                "impact:"])
        #expect(VaultContract.warnings(for: block, path: "1. Projetos/_Ideias/Nova.md").count == 4)
    }

    @Test func fallsBackWithoutTemplate() {
        let block = TemplateLibrary.frontmatter(type: "inbox", notePath: "0. Inbox/x.md", templates: [],
                                                date: VaultDate.parse("2026-12-18")!)
        #expect(block.lines == ["type: inbox", "status:", "created: 2026-12-18", "updated: 2026-12-18", "tags: []"])
    }

    @Test(.enabled(if: TestSupport.hasVaultCopia, "vault-copia ausente"))
    func everyTypeGetsABlock() {
        let templates = TemplateLibrary.load(vaultURL: TestSupport.vaultCopia, paths: TestSupport.filesOnDisk())
        #expect(TemplateLibrary.template(for: "study", in: templates)?.name == "Estudo - Conceito")
        for type in VaultContract.types {
            let block = TemplateLibrary.frontmatter(type: type, notePath: "0. Inbox/x.md", templates: templates)
            #expect(block.text("type") == type)
            #expect(!block.lines.joined().contains("{{date"))
        }
    }
}

@Suite("Contrato do vault (regra 11)")
struct ContractTests {
    @Test func closedValues() {
        #expect(VaultContract.allowedValues(key: "status", type: "task", path: "") == ["To Do", "In Progress", "To review", "Done"])
        #expect(VaultContract.allowedValues(key: "status", type: "diary", path: "") == nil)
        #expect(VaultContract.allowedValues(key: "priority", type: "study", path: "") == nil)
        #expect(VaultContract.allowedValues(key: "origem", type: "study", path: "3. Recursos/x.md")?.contains("ipad") == true)
    }

    @Test func warningsNeverForTheDiary() {
        let fm = Frontmatter(lines: ["status: qualquer"])
        #expect(VaultContract.warnings(for: fm, path: "2. Areas/Diary/2026/x.md").isEmpty)
    }

    @Test func warnsAboutMissingAndOutOfList() {
        let fm = Frontmatter(lines: ["type: idea", "status: talvez", "category: product"])
        let warnings = VaultContract.warnings(for: fm, path: "1. Projetos/_Ideias/x.md")
        #expect(warnings.contains { $0.contains("status: talvez") })
        #expect(warnings.contains { $0.contains("Falta o campo effort") })
        #expect(warnings.contains { $0.contains("Falta o campo impact") })
        #expect(!warnings.contains { $0.contains("category") })
        #expect(VaultContract.warnings(for: Frontmatter(lines: ["tags: []"]), path: "x.md") == ["Falta o campo type."])
    }

    @Test("Tipo sugerido pela pasta", arguments: [
        ("0. Inbox/x.md", "inbox"), ("1. Projetos/Tasks/x.md", "task"), ("1. Projetos/_Ideias/x.md", "idea"),
        ("3. Recursos/Ferramentas/Prompts/x.md", "prompt"), ("3. Recursos/IA/x.md", "study"),
        ("2. Areas/Diary/2026/x.md", "diary"), ("2. Areas/Career/x.md", nil), ("x.md", nil),
    ] as [(String, String?)])
    func suggestedType(path: String, type: String?) {
        #expect(VaultContract.suggestedType(for: path) == type)
    }
}

/// Ida e volta com o material da cópia: ler e gravar sem mudar nada não pode mudar nenhum byte.
/// A gravação acontece numa pasta temporária, nunca na `vault-copia/`.
@Suite("Ida e volta (vault-copia)", .enabled(if: TestSupport.hasVaultCopia, "vault-copia ausente"))
struct RoundTripTests {
    static var notes: [String] {
        TestSupport.filesOnDisk().filter { VaultItemKind(path: $0) == .note }
    }

    @Test func splitAndJoinEveryNote() throws {
        var failures: [String] = []
        for path in Self.notes {
            let data = try Data(contentsOf: TestSupport.vaultCopia.appending(path: path))
            let raw = try #require(String(data: data, encoding: .utf8))
            let source = NoteSource(raw)
            if Data(source.joined().utf8) != data { failures.append(TestSupport.safe(path)) }
            if var fm = source.frontmatter {
                let before = fm
                for entry in fm.entries { fm.set(entry.key, to: entry.value) }
                if fm != before { failures.append(TestSupport.safe(path) + " (YAML)") }
            }
        }
        #expect(failures.isEmpty, "\(failures.prefix(10))")
        #expect(Self.notes.count > 250)
    }

    @Test func writeEveryNoteThroughTheWriter() throws {
        let gitBefore = try TestSupport.gitStatus()
        let root = TestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: ".obsidian"), withIntermediateDirectories: true)
        let writer = try VaultWriter(vaultURL: root)
        var originals: [String: Data] = [:]
        for path in Self.notes {
            let data = try Data(contentsOf: TestSupport.vaultCopia.appending(path: path))
            originals[path] = data
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        var failures: [String] = []
        var protected = 0
        for path in Self.notes {
            let (data, snapshot) = try writer.read(path)
            let source = NoteSource(try #require(String(data: data, encoding: .utf8)))
            do {
                try writer.save(path, data: Data(source.joined().utf8), expecting: snapshot)
            } catch VaultWriteError.protected {
                protected += 1
                continue
            }
            if try Data(contentsOf: root.appending(path: path)) != originals[path] { failures.append(TestSupport.safe(path)) }
        }
        #expect(failures.isEmpty, "\(failures.prefix(10))")
        #expect(protected == Self.notes.filter { !WriteProtection.isWritable($0) }.count)
        // Nenhum arquivo a mais (temporários) ficou para trás.
        let leftovers = FileManager.default.enumerator(atPath: root.path)?.allObjects
            .compactMap { $0 as? String }.filter { ($0 as NSString).lastPathComponent.contains(".cortexos-") } ?? []
        #expect(leftovers.isEmpty)
        #expect(try TestSupport.gitStatus() == gitBefore)
    }
}
