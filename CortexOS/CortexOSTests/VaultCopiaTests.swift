import AppKit
import Foundation
import Testing
@testable import CortexOS

/// Testes com a `vault-copia/` como material, lida no momento do teste.
/// As mensagens de falha nunca mostram caminhos nem texto do Diário.
@Suite("vault-copia", .enabled(if: TestSupport.hasVaultCopia, "vault-copia/ não existe: rode scripts/atualizar-copia.sh"))
struct VaultCopiaTests {
    static let specPath = "1. Projetos/Cortex OS/Cortex OS - Especificação v1.md"
    static let projectPath = "1. Projetos/Cortex OS/Cortex OS.md"

    private func makeIndex() async throws -> VaultIndex {
        let db = TestSupport.temporaryDirectory().appending(path: "indice.sqlite")
        let index = try VaultIndex(vaultURL: TestSupport.vaultCopia, databaseURL: db)
        try await index.sync()
        return index
    }

    @Test("O índice cobre a cópia inteira e não grava nada nela")
    func indexCoversCopyReadOnly() async throws {
        let before = try TestSupport.gitStatus()
        let index = try await makeIndex()
        let files = try await index.files()
        let onDisk = TestSupport.filesOnDisk()

        #expect(files.map(\.path).sorted() == onDisk)
        #expect(files.filter(\.kind.isMarkdown).count == onDisk.filter { $0.lowercased().hasSuffix(".md") }.count)
        #expect(try await index.sync().isEmpty, "uma segunda sincronização sem mudanças não reindexa nada")
        #expect(try TestSupport.gitStatus() == before, "o índice não pode mudar nada em vault-copia/")
    }

    @Test("Todo arquivo é alcançável pelo caminho completo e pelo nome")
    func everyFileResolves() async throws {
        let index = try await makeIndex()
        let resolver = try await index.currentResolver()
        let paths = try await index.files().map(\.path)
        var failures: [String] = []

        for path in paths {
            let linkpath = path.lowercased().hasSuffix(".md") ? String(path.dropLast(3)) : path
            if resolver.resolve(linkpath, from: "Origem qualquer.md") != path {
                failures.append("caminho completo: \(TestSupport.safe(path))")
            }
        }

        let groups = Dictionary(grouping: paths) { VaultPath.name($0).lowercased() }
        for (_, group) in groups {
            let root = group.first { VaultPath.folder($0).isEmpty }
            for path in group {
                let name = VaultPath.displayName(path)
                let source = VaultPath.folder(path).isEmpty ? "__origem__.md" : VaultPath.folder(path) + "/__origem__.md"
                // Nome único: ele mesmo. Nome repetido: o da raiz, se houver; senão o da pasta da origem.
                let expected = group.count == 1 ? path : (root ?? path)
                if resolver.resolve(name, from: source) != expected {
                    failures.append("pelo nome: \(TestSupport.safe(path))")
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) falhas: \(failures.prefix(10))")
        print("Resolução: \(paths.count) arquivos, \(groups.values.filter { $0.count > 1 }.count) nomes repetidos")
    }

    @Test("Links reais da especificação levam à nota certa")
    func specLinks() async throws {
        let index = try await makeIndex()
        let resolver = try await index.currentResolver()
        try #require(resolver.contains(Self.specPath), "a especificação não está na cópia")

        let raw = try NoteFile.read(TestSupport.vaultCopia.appending(path: Self.specPath))
        let links = NoteParser.parse(raw).outline.links
        let targets = Dictionary(links.map { ($0.linkpath, resolver.resolve($0.linkpath, from: Self.specPath)) },
                                 uniquingKeysWith: { a, _ in a })
        #expect(targets["Cortex OS"] == Self.projectPath)
        #expect(targets["Projeto_Gestao_Pessoal_Obsidian"] == "1. Projetos/Cortex OS/Projeto_Gestao_Pessoal_Obsidian.md")
        #expect(targets["AGENTS"] == "AGENTS.md")

        let backlinks = try await index.backlinks(to: Self.projectPath)
        let fromSpec = backlinks.filter { $0.sourcePath == Self.specPath }
        #expect(!fromSpec.isEmpty)
        #expect(fromSpec.contains { $0.context.contains("[[Cortex OS]]") })
    }

    @Test("Backlinks do índice batem com uma varredura independente")
    func backlinksMatchIndependentScan() async throws {
        let index = try await makeIndex()
        let resolver = try await index.currentResolver()
        let files = try await index.files()

        struct Ref: Hashable, Comparable {
            let source: String
            let line: Int
            static func < (a: Ref, b: Ref) -> Bool { (a.source, a.line) < (b.source, b.line) }
        }
        var expected: [String: [Ref]] = [:]
        var total = 0
        var unresolved = 0
        for file in files where file.kind.isMarkdown {
            let raw = try NoteFile.read(TestSupport.vaultCopia.appending(path: file.path))
            let parsed = NoteParser.parse(raw)
            let all = parsed.frontmatterLinks.map { ($0.link, -1) } + parsed.outline.links.map { ($0, $0.line) }
            for (link, line) in all {
                total += 1
                guard let target = resolver.resolve(link.linkpath, from: file.path) else { unresolved += 1; continue }
                if target != file.path { expected[target, default: []].append(Ref(source: file.path, line: line)) }
            }
        }

        var mismatches: [String] = []
        for file in files {
            let got = try await index.backlinks(to: file.path).map { Ref(source: $0.sourcePath, line: $0.line) }
            if got.sorted() != (expected[file.path] ?? []).sorted() {
                mismatches.append(TestSupport.safe(file.path))
            }
        }
        #expect(mismatches.isEmpty, "\(mismatches.count) notas com backlinks diferentes: \(mismatches.prefix(10))")
        #expect(total > 0)
        print("Links: \(total) no total, \(unresolved) para notas inexistentes, \(expected.count) notas com backlinks")
    }

    @Test("Âncoras de títulos e blocos de todas as notas")
    func anchors() async throws {
        let index = try await makeIndex()
        var failures: [String] = []
        var checked = 0
        for file in try await index.files() where file.kind == .note {
            let outline = NoteParser.parse(try NoteFile.read(TestSupport.vaultCopia.appending(path: file.path))).outline
            for heading in outline.headings where !heading.text.contains("#")
                && !SubpathResolver.strip(heading.text).isEmpty {
                let key = SubpathResolver.strip(heading.text).lowercased()
                let first = outline.headings.first { SubpathResolver.strip($0.text).lowercased() == key }
                checked += 1
                if SubpathResolver.line(for: heading.text, in: outline) != first?.line {
                    failures.append("título em \(TestSupport.safe(file.path))")
                }
            }
            for (id, line) in outline.blockIDs {
                checked += 1
                if SubpathResolver.line(for: "^" + id, in: outline) != line {
                    failures.append("bloco em \(TestSupport.safe(file.path))")
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) falhas: \(failures.prefix(10))")
        print("Âncoras conferidas: \(checked)")
    }

    @Test("Toda nota abre (ler, separar o frontmatter e realçar o corpo inteiro) em menos de 1 s")
    @MainActor
    func everyNoteOpensFast() async throws {
        let index = try await makeIndex()
        let resolver = try await index.currentResolver()
        let notes = try await index.files().filter { $0.kind == .note }
        let writer = try VaultWriter(vaultURL: TestSupport.vaultCopia)
        var slowest: (Duration, String) = (.zero, "")
        var total = Duration.zero
        for note in notes {
            let start = ContinuousClock.now
            let loaded = try NoteDocument.read(note.path, writer: writer)
            let storage = NSTextStorage(string: loaded.source.body)
            let highlighter = MarkdownHighlighter(path: note.path, resolver: resolver, isEditable: true)
            highlighter.highlightAll(storage)
            let elapsed = ContinuousClock.now - start
            total += elapsed
            if elapsed > slowest.0 { slowest = (elapsed, TestSupport.safe(note.path)) }
            #expect(storage.string == loaded.source.body)
        }
        #expect(slowest.0 < .seconds(1), "a mais lenta levou \(slowest.0): \(slowest.1)")
        print("Abrir nota: \(notes.count) notas, mais lenta \(slowest.0) (\(slowest.1)), média \(total / max(notes.count, 1))")
    }

    @Test("Busca: títulos primeiro, sem acentos, e Arquivo/Templates fora por padrão")
    func search() async throws {
        let index = try await makeIndex()

        let byName = try await index.search("Especificação v1", includeArchived: false)
        #expect(byName.titleHits.first?.path == Self.specPath)

        let noAccent = try await index.search("especificacao", includeArchived: false)
        #expect(noAccent.titleHits.contains { $0.path == Self.specPath })

        let fullText = try await index.search("TextKit", includeArchived: false)
        let hit = fullText.textHits.first { $0.path == Self.specPath }
        #expect(hit != nil)
        #expect(hit?.snippet?.contains("\u{1}") == true)

        let hidden = try await index.search("Projeto", includeArchived: false)
        #expect(!hidden.all.contains { VaultPath.isArchived($0.path) })
        let shown = try await index.search("Projeto", includeArchived: true)
        #expect(shown.titleHits.contains { $0.path == "3. Recursos/Templates/Projeto.md" })
        #expect(!shown.all.contains { VaultPath.isAlwaysHidden($0.path) })
    }

    @Test("Barra lateral: ordem do vault e pastas escondidas")
    func sidebar() async throws {
        let files = try await makeIndex().files()
        func flatten(_ nodes: [SidebarNode]) -> [SidebarNode] {
            nodes.flatMap { [$0] + flatten($0.children ?? []) }
        }
        let tree = SidebarTree.build(files: files, showArchive: false)
        let visible = flatten(tree)
        #expect(tree.filter(\.isFolder).map(\.name) == ["0. Inbox", "1. Projetos", "2. Areas", "3. Recursos"])
        #expect(!visible.contains { VaultPath.isAlwaysHidden($0.path) || VaultPath.isArchived($0.path) })
        #expect(!visible.contains { $0.path == "4. Arquivo" || $0.path == "3. Recursos/Templates" || $0.path == "Images" })
        #expect(visible.contains { $0.kind == .excalidraw })
        #expect(visible.contains { $0.kind == .canvas })

        let withArchive = flatten(SidebarTree.build(files: files, showArchive: true))
        #expect(withArchive.contains { $0.path == "4. Arquivo" })
        #expect(withArchive.contains { $0.path == "3. Recursos/Templates" })
        #expect(!withArchive.contains { $0.path == "Images" })
    }

    @Test("O índice recusa o vault real")
    func refusesRealVault() {
        let real = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Mobile Documents/iCloud~md~obsidian/Documents/Cortex")
        #expect(throws: VaultIndexError.self) {
            _ = try VaultIndex(vaultURL: real, databaseURL: TestSupport.temporaryDirectory().appending(path: "x.sqlite"))
        }
    }
}

/// FSEvents + sincronização incremental, num vault sintético temporário (fora da cópia).
@Suite("Atualização pelo FSEvents")
struct WatcherTests {
    @Test func indiceAcompanhaAPasta() async throws {
        let vault = TestSupport.temporaryDirectory()
        let db = TestSupport.temporaryDirectory().appending(path: "indice.sqlite")
        try TestSupport.write("# A\nveja [[B]] e [[B#Seção]]", to: vault.appending(path: "A.md"))
        let index = try VaultIndex(vaultURL: vault, databaseURL: db)
        try await index.sync()
        #expect(try await index.backlinks(to: "B.md").isEmpty)

        let events = EventCounter()
        let watcher = VaultWatcher(url: vault) { events.bump() }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))

        // Criar B: os links de A passam a apontar para ela.
        var seen = events.value
        try TestSupport.write("# B\n## Seção\n", to: vault.appending(path: "Pasta/B.md"))
        #expect(await events.wait(after: seen))
        var report = try await index.sync()
        #expect(report.added == ["Pasta/B.md"])
        #expect(try await index.backlinks(to: "Pasta/B.md").map(\.line) == [1, 1])

        // Editar A: o link some.
        seen = events.value
        try TestSupport.write("# A\nsem links agora", to: vault.appending(path: "A.md"))
        #expect(await events.wait(after: seen))
        report = try await index.sync()
        #expect(report.changed == ["A.md"])
        #expect(try await index.backlinks(to: "Pasta/B.md").isEmpty)
        #expect(try await index.search("agora", includeArchived: false).textHits.map(\.path) == ["A.md"])

        // Apagar B.
        seen = events.value
        try FileManager.default.removeItem(at: vault.appending(path: "Pasta/B.md"))
        #expect(await events.wait(after: seen))
        report = try await index.sync()
        #expect(report.removed == ["Pasta/B.md"])
        #expect(try await index.files().map(\.path) == ["A.md"])
    }
}
