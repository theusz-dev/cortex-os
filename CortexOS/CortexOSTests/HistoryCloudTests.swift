import Foundation
import Testing
@testable import CortexOS

/// Um iCloud de mentira: o de verdade só existe no iCloud Drive, onde os testes não gravam.
final class FakeCloud: CloudFiles, @unchecked Sendable {
    private let lock = NSLock()
    private var cloudOnly: Set<String> = []
    private var requests: [String] = []
    private var conflicts: [String: [CloudConflictVersion]] = [:]
    private var resolved: [String] = []
    /// Quantas perguntas de estado depois do pedido até o arquivo "chegar" (`nil`: nunca chega).
    var downloadAfterChecks: Int? = 0
    private var checksLeft: [String: Int] = [:]

    private func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    func markCloudOnly(_ url: URL) { locked { _ = cloudOnly.insert(key(url)) } }
    func markDownloaded(_ url: URL) { locked { _ = cloudOnly.remove(key(url)) } }
    func addConflict(_ version: CloudConflictVersion, for url: URL) { locked { conflicts[key(url), default: []].append(version) } }
    var downloadRequests: [String] { locked { requests } }
    var resolvedPaths: [String] { locked { resolved } }

    func isInCloud(_ url: URL) -> Bool { true }

    func state(of url: URL) -> CloudState {
        locked {
            let key = key(url)
            guard cloudOnly.contains(key) else { return .downloaded }
            if let left = checksLeft[key] {
                if left <= 0 {
                    cloudOnly.remove(key)
                    return .downloaded
                }
                checksLeft[key] = left - 1
            }
            return .notDownloaded
        }
    }

    func startDownloading(_ url: URL) throws {
        locked {
            let key = key(url)
            requests.append(key)
            if let after = downloadAfterChecks, checksLeft[key] == nil { checksLeft[key] = after }
        }
    }

    func hasConflicts(_ url: URL) -> Bool { locked { !(conflicts[key(url)] ?? []).isEmpty } }
    func conflictVersions(of url: URL) -> [CloudConflictVersion] { locked { conflicts[key(url)] ?? [] } }
    func resolveConflicts(of url: URL) throws {
        locked {
            resolved.append(key(url))
            conflicts[key(url)] = nil
        }
    }
}

/// Regra 12: o histórico local, numa pasta temporária (nunca a de verdade).
@Suite("Regra 12: histórico local")
@MainActor
struct HistoryTests {
    let root = TestSupport.temporaryDirectory()
    var vault: URL { root.appending(path: "vault") }
    var history: VaultHistory { VaultHistory(root: root.appending(path: "historico")) }

    private func setUp(_ files: [String: String]) throws -> VaultWriter {
        try FileManager.default.createDirectory(at: vault.appending(path: ".obsidian"), withIntermediateDirectories: true)
        for (path, text) in files { try TestSupport.write(text, to: vault.appending(path: path)) }
        return try VaultWriter(vaultURL: vault, history: history)
    }

    private func versions(_ path: String) -> [(action: String, text: String)] {
        history.versions(of: path, vaultURL: vault).map { version in
            (version.action, String(decoding: FileManager.default.contents(atPath: version.url.path) ?? Data(), as: UTF8.self))
        }
    }

    private func disk(_ path: String) -> String? {
        FileManager.default.contents(atPath: vault.appending(path: path).path).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test("Antes de salvar, de “manter a minha” e da lixeira, a versão anterior vai para o histórico")
    func recordsBeforeEachWrite() throws {
        let writer = try setUp(["P/Nota.md": "um\n"])
        let snapshot = try writer.read("P/Nota.md").snapshot
        try writer.save("P/Nota.md", data: Data("dois\n".utf8), expecting: snapshot, action: .kanban)
        try writer.overwrite("P/Nota.md", data: Data("três\n".utf8))
        let trashed = try writer.moveToTrash("P/Nota.md")
        #expect(trashed == ".trash/Nota.md")
        #expect(versions("P/Nota.md").map(\.action) == ["lixeira", "manter a minha", "kanban"])
        #expect(versions("P/Nota.md").map(\.text) == ["três\n", "dois\n", "um\n"])
        // Nota nova não tem versão anterior.
        try writer.create("P/Nova.md", data: Data("x".utf8))
        #expect(versions("P/Nova.md").isEmpty)
        // A pasta da nota no histórico tem o caminho dela no vault.
        #expect(history.folder(for: "P/Nota.md", vaultURL: vault).path.hasSuffix("historico/vault/P/Nota.md"))
    }

    @Test("Vale para captura, kanban, favorito, propriedades e edição, cada um com o seu nome")
    func everyFeatureRecords() async throws {
        let writer = try setUp([
            QuickCapture.inboxPath: "# Inbox\n",
            "Tasks/t.md": "---\nstatus: To Do\n---\n",
            PromptLibrary.folder + "/Prompt - A.md": "---\ntype: prompt\nfavorito: false\n---\n",
            "Nota.md": "---\nstatus: seed\n---\ncorpo\n",
        ])
        try QuickCapture.append("ideia", writer: writer)
        _ = try VaultModel.moveCard([CardWrite(path: "Tasks/t.md", group: .set(.text("Done")), order: "V1")],
                                    property: "status", writer: writer)
        _ = try VaultModel.setFavorite(PromptLibrary.folder + "/Prompt - A.md", to: true, writer: writer)
        #expect(versions(QuickCapture.inboxPath).map(\.action) == ["captura"])
        #expect(versions(QuickCapture.inboxPath).first?.text == "# Inbox\n")
        #expect(versions("Tasks/t.md").map(\.action) == ["kanban"])
        #expect(versions(PromptLibrary.folder + "/Prompt - A.md").map(\.action) == ["favorito"])

        let document = try await NoteDocument.open("Nota.md", writer: writer)
        document.setProperty("status", to: .text("active"))
        document.saveNow()
        #expect(versions("Nota.md").map(\.action) == ["propriedades"])
    }

    @Test("Enquanto se digita, no máximo uma versão a cada 2 min; as outras ações guardam sempre")
    func coalescesTyping() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func record(_ text: String, _ action: WriteAction, after seconds: TimeInterval) throws -> Bool {
            try history.record(Data(text.utf8), of: "N.md", vaultURL: vault, action: action,
                               now: start.addingTimeInterval(seconds)) != nil
        }
        #expect(try record("a", .edit, after: 0))
        #expect(try !record("b", .edit, after: 60))
        #expect(try !record("c", .properties, after: 90))
        #expect(try record("d", .edit, after: 130))
        #expect(try record("e", .kanban, after: 140))
        // Mesmo conteúdo da última versão: não repete.
        #expect(try !record("e", .capture, after: 150))
        #expect(try record("f", .capture, after: 150))
        #expect(history.versions(of: "N.md", vaultURL: vault).map(\.action) == ["captura", "kanban", "edição", "edição"])
    }

    @Test("A limpeza apaga só versões com mais de 30 dias, só dentro da pasta do histórico")
    func prune() throws {
        let now = Date()
        let old = now.addingTimeInterval(-31 * 86_400)
        let recent = now.addingTimeInterval(-29 * 86_400)
        let oldVersion = try #require(try history.record(Data("velha".utf8), of: "A/Velha.md", vaultURL: vault,
                                                         action: .edit, now: old))
        let recentVersion = try #require(try history.record(Data("nova".utf8), of: "B/Nova.md", vaultURL: vault,
                                                            action: .edit, now: recent))
        // Um arquivo que não é do histórico e um com nome de versão fora da pasta: ficam.
        let foreign = history.root.appending(path: "leia-me.txt")
        try TestSupport.write("meu", to: foreign)
        let outside = root.appending(path: "fora/" + oldVersion.lastPathComponent)
        try TestSupport.write("fora", to: outside)
        // Um link simbólico dentro do histórico que aponta para fora: a limpeza não o segue.
        try FileManager.default.createSymbolicLink(at: history.root.appending(path: "atalho"),
                                                   withDestinationURL: outside.deletingLastPathComponent())

        #expect(history.prune(now: now) == 1)
        #expect(!FileManager.default.fileExists(atPath: oldVersion.path))
        // A pasta que ficou vazia sai; a raiz fica.
        #expect(!FileManager.default.fileExists(atPath: history.folder(for: "A/Velha.md", vaultURL: vault).path))
        #expect(FileManager.default.fileExists(atPath: recentVersion.path))
        #expect(FileManager.default.fileExists(atPath: foreign.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(FileManager.default.fileExists(atPath: history.root.path))
    }

    @Test("Nome da versão: data e ação vão e voltam")
    func names() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_123)
        let stamp = VaultHistory.stamp(date)
        let parsed = try #require(VaultHistory.parse("\(stamp) manter a minha 2.md"))
        #expect(parsed.date == date)
        #expect(parsed.action == "manter a minha")
        #expect(VaultHistory.parse("2026-12-18 19.48.51.md") == nil)
        #expect(VaultHistory.parse("notas de 2026-12-18 19.48.51 x.md") == nil)
        #expect(VaultHistory.parse("2026-12-18 19:48:51 x.md") == nil)
    }

    @Test("Se não dá para guardar a versão anterior, nada é gravado")
    func historyFailureBlocksTheWrite() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try TestSupport.write("isto é um arquivo, não uma pasta", to: root.appending(path: "historico"))
        let writer = try setUp(["Nota.md": "antes\n"])
        let snapshot = try writer.read("Nota.md").snapshot
        #expect(throws: VaultWriteError.self) {
            try writer.save("Nota.md", data: Data("depois\n".utf8), expecting: snapshot)
        }
        #expect(disk("Nota.md") == "antes\n")
    }

    @Test("O histórico nunca fica dentro do vault nem no iCloud")
    func neverInsideTheVault() throws {
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        #expect(throws: VaultWriteError.self) {
            try VaultWriter(vaultURL: vault, history: VaultHistory(root: vault.appending(path: "historico")))
        }
        let icloud = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/historico")
        #expect(!VaultHistory(root: icloud).isSafe(for: vault))
        #expect(history.isSafe(for: vault))
    }

    @Test("Restaurar: a nota volta à versão (com o updated de hoje) e a de agora vai para o histórico")
    func restore() throws {
        let writer = try setUp(["Nota.md": "---\nupdated: 2026-01-01\n---\nv1\n"])
        let snapshot = try writer.read("Nota.md").snapshot
        try writer.save("Nota.md", data: Data("---\nupdated: 2026-02-02\n---\nv2\n".utf8), expecting: snapshot)
        let version = try #require(history.versions(of: "Nota.md", vaultURL: vault).first)
        let data = try #require(FileManager.default.contents(atPath: version.url.path))
        try VaultModel.restore(data, to: "Nota.md", writer: writer, today: "2026-12-18")
        #expect(disk("Nota.md") == "---\nupdated: 2026-12-18\n---\nv1\n")
        #expect(versions("Nota.md").map(\.action) == ["restauração", "edição"])
        #expect(versions("Nota.md").first?.text == "---\nupdated: 2026-02-02\n---\nv2\n")
        // A nota saiu do vault: restaurar a recria.
        try writer.moveToTrash("Nota.md")
        try VaultModel.restore(data, to: "Nota.md", writer: writer, today: "2026-12-18")
        #expect(disk("Nota.md") == "---\nupdated: 2026-12-18\n---\nv1\n")
    }

    @Test("Restaurar com a nota aberta: a edição pendente é gravada antes (e fica no histórico) e a nota recarrega")
    func restoreWithOpenNote() async throws {
        _ = try setUp(["Nota.md": "v1\n"])
        let model = VaultModel(vaultURL: vault, defaults: MemorySettings(), history: history,
                               databaseURL: root.appending(path: "indice.sqlite"))
        await model.start()
        let writer = try #require(model.writer)
        let document = try await NoteDocument.open("Nota.md", writer: writer)
        model.documentOpened(document)
        let editor = QuickCaptureWriteTests.FakeEditor("v2\n")
        document.editor = editor
        document.bodyDidChange()
        document.saveNow()
        // Mais uma edição, ainda não gravada.
        editor.text = "v3 pendente\n"
        document.bodyDidChange()
        #expect(document.hasUnsavedEdits)

        let original = try #require(await model.historyVersions(of: "Nota.md").first)
        let token = document.loadToken
        try model.restore(original, of: "Nota.md")
        #expect(disk("Nota.md") == "v1\n")
        #expect(versions("Nota.md").map(\.action) == ["restauração", "edição"])
        #expect(versions("Nota.md").first?.text == "v3 pendente\n")
        #expect(document.loadToken == token + 1)
        #expect(document.bodyForEditor == "v1\n")
    }

    @Test("O app guarda o histórico na pasta de verdade; os testes não")
    func appUsesTheRealFolder() {
        #expect(AppDelegate().vault.history?.root == VaultHistory.standard.root)
        #expect(VaultHistory.standard.root.path.hasSuffix("Library/Application Support/CortexOS/historico"))
        #expect(VaultModel(vaultURL: vault).history == nil)
    }
}

/// Regra 13: leitura e gravação coordenadas, avisando quem apresenta o arquivo.
@Suite("Regra 13: coordenação de arquivos")
struct CoordinationTests {
    final class Watcher: NSObject, NSFilePresenter, @unchecked Sendable {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        private let lock = NSLock()
        private var events: [String] = []
        init(_ url: URL) { presentedItemURL = url }
        var seen: [String] { lock.lock(); defer { lock.unlock() }; return events }
        private func note(_ event: String) { lock.lock(); events.append(event); lock.unlock() }
        func presentedItemDidChange() { note("mudou") }
        func presentedItemDidMove(to newURL: URL) { note("moveu") }
        func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
            note("leitura")
            reader(nil)
        }
    }

    private func waitFor(_ event: String, in watcher: Watcher) async -> Bool {
        for _ in 0..<100 {
            if watcher.seen.contains(event) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test("Ler, gravar e mover para a lixeira passam pelo NSFileCoordinator")
    func writerCoordinates() async throws {
        let root = TestSupport.temporaryDirectory()
        try TestSupport.write("um\n", to: root.appending(path: "Nota.md"))
        let writer = try VaultWriter(vaultURL: root)
        let watcher = Watcher(root.appending(path: "Nota.md"))
        NSFileCoordinator.addFilePresenter(watcher)
        defer { NSFileCoordinator.removeFilePresenter(watcher) }

        let snapshot = try writer.read("Nota.md").snapshot
        #expect(await waitFor("leitura", in: watcher))
        try writer.save("Nota.md", data: Data("dois\n".utf8), expecting: snapshot)
        #expect(await waitFor("mudou", in: watcher))
        try writer.moveToTrash("Nota.md")
        #expect(await waitFor("moveu", in: watcher))
    }

    @Test("Quem grava com o próprio presenter não é avisado da própria gravação")
    func ownWriteIsNotEchoed() async throws {
        let root = TestSupport.temporaryDirectory()
        try TestSupport.write("um\n", to: root.appending(path: "Nota.md"))
        let writer = try VaultWriter(vaultURL: root)
        let watcher = Watcher(root.appending(path: "Nota.md"))
        NSFileCoordinator.addFilePresenter(watcher)
        defer { NSFileCoordinator.removeFilePresenter(watcher) }
        let snapshot = try writer.read("Nota.md", presenter: watcher).snapshot
        try writer.save("Nota.md", data: Data("dois\n".utf8), expecting: snapshot, presenter: watcher)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!watcher.seen.contains("mudou"))
    }

    @Test("Os leitores do índice, das Bases e dos prompts também leem coordenado")
    func readersCoordinate() async throws {
        let root = TestSupport.temporaryDirectory()
        let url = root.appending(path: "Nota.md")
        try TestSupport.write("---\nstatus: seed\n---\n", to: url)
        let watcher = Watcher(url)
        NSFileCoordinator.addFilePresenter(watcher)
        defer { NSFileCoordinator.removeFilePresenter(watcher) }
        _ = try NoteFile.read(url)
        #expect(await waitFor("leitura", in: watcher))
        #expect(VaultFiles.text(url) == "---\nstatus: seed\n---\n")
    }

    @Test("As Bases leem cada nota coordenada")
    func basesCoordinateTheFolder() async throws {
        let root = TestSupport.temporaryDirectory()
        let url = root.appending(path: "P/Nota.md")
        try TestSupport.write("---\nstatus: seed\n---\n", to: url)
        let watcher = Watcher(url)
        NSFileCoordinator.addFilePresenter(watcher)
        defer { NSFileCoordinator.removeFilePresenter(watcher) }
        let records = BaseEngine.loadRecords(vaultURL: root)
        #expect(records.map(\.path) == ["P/Nota.md"])
        #expect(records.first?.properties["status"] == .text("seed"))
        #expect(await waitFor("leitura", in: watcher))
    }
}

/// Regra 13: notas só na nuvem e conflitos do iCloud, com o iCloud de mentira.
@Suite("Regra 13: iCloud")
@MainActor
struct CloudTests {
    let root = TestSupport.temporaryDirectory()
    let cloud = FakeCloud()

    private func writer(_ files: [String: String]) throws -> VaultWriter {
        try FileManager.default.createDirectory(at: root.appending(path: ".obsidian"), withIntermediateDirectories: true)
        for (path, text) in files { try TestSupport.write(text, to: root.appending(path: path)) }
        return try VaultWriter(vaultURL: root, cloud: cloud)
    }

    private func disk(_ path: String) -> String? {
        FileManager.default.contents(atPath: root.appending(path: path).path).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test("Nota só na nuvem: o app pede o download, espera e só então abre")
    func openDownloadsFirst() async throws {
        let writer = try writer(["Nota.md": "texto\n"])
        cloud.markCloudOnly(writer.url(for: "Nota.md"))
        cloud.downloadAfterChecks = 3
        var announced = false
        let document = try await NoteDocument.open("Nota.md", writer: writer) { announced = true }
        #expect(announced)
        #expect(cloud.downloadRequests.count == 1)
        #expect(document.bodyForEditor == "texto\n")
    }

    @Test("Se o download não chega, a nota não abre e o erro diz por quê")
    func openTimesOut() async throws {
        let writer = try writer(["Nota.md": "texto\n"])
        cloud.markCloudOnly(writer.url(for: "Nota.md"))
        cloud.downloadAfterChecks = nil
        await #expect(throws: VaultWriteError.notDownloaded(path: "Nota.md")) {
            try await NoteDocument.open("Nota.md", writer: writer, downloadTimeout: .milliseconds(300))
        }
    }

    @Test("Gravar numa nota só na nuvem: nada é gravado, o download fica pedido")
    func writesWaitForDownload() throws {
        let writer = try writer([QuickCapture.inboxPath: "# Inbox\n"])
        cloud.markCloudOnly(writer.url(for: QuickCapture.inboxPath))
        cloud.downloadAfterChecks = nil
        #expect(throws: VaultWriteError.notDownloaded(path: QuickCapture.inboxPath)) {
            try QuickCapture.append("ideia", writer: writer)
        }
        #expect(disk(QuickCapture.inboxPath) == "# Inbox\n")
        #expect(cloud.downloadRequests.count == 1)
        let message = VaultWriteError.notDownloaded(path: QuickCapture.inboxPath).localizedDescription
        #expect(message.contains("está só no iCloud"))
    }

    @Test("O índice não força o download: lê a nota quando ela chega")
    func indexWaitsForDownload() async throws {
        _ = try writer(["Nota.md": "palavra-rara\n", "Outra.md": "x\n"])
        let note = root.appending(path: "Nota.md")
        cloud.markCloudOnly(note)
        cloud.downloadAfterChecks = nil
        let index = try VaultIndex(vaultURL: root, databaseURL: root.appending(path: ".indice.sqlite"), cloud: cloud)
        try await index.sync()
        #expect(try await index.files().contains { $0.path == "Nota.md" })
        #expect(try await index.search("palavra-rara", includeArchived: true).textHits.isEmpty)
        #expect(cloud.downloadRequests.count == 1)
        cloud.markDownloaded(note)
        let report = try await index.sync()
        #expect(report.changed == ["Nota.md"])
        #expect(try await index.search("palavra-rara", includeArchived: true).textHits.map(\.path) == ["Nota.md"])
    }

    @Test("Versão em conflito do iCloud: vira uma cópia ao lado da nota e o conflito é resolvido")
    func conflictVersionsBecomeCopies() async throws {
        let writer = try writer(["P/Nota.md": "deste Mac\n"])
        let other = root.appending(path: ".versao-do-ipad")
        try TestSupport.write("do iPad\n", to: other)
        cloud.addConflict(CloudConflictVersion(contentURL: other, modified: nil, device: "iPad"), for: writer.url(for: "P/Nota.md"))
        let document = try await NoteDocument.open("P/Nota.md", writer: writer)
        document.today = { "2026-12-18" }
        #expect(document.cloudConflicts.count == 1)
        let copies = try document.saveCloudConflictCopies()
        #expect(copies == ["P/Nota (conflito iCloud 2026-12-18).md"])
        #expect(disk("P/Nota (conflito iCloud 2026-12-18).md") == "do iPad\n")
        #expect(disk("P/Nota.md") == "deste Mac\n")
        #expect(cloud.resolvedPaths.count == 1)
        #expect(document.cloudConflicts.isEmpty)
    }

    nonisolated static let duplicates: [([String], [String])] = [
        (["a/Nota.md", "a/Nota 2.md"], ["a/Nota 2.md"]),
        (["Nota.md", "Nota 10.md"], ["Nota 10.md"]),
        (["nota.md", "Nota 2.md"], ["Nota 2.md"]),
        // O Obsidian numera a partir de 1; sem a original não é conflito; pastas diferentes também não.
        (["Sem título.md", "Sem título 1.md"], []),
        (["Nota 2.md"], []),
        (["x/Nota.md", "y/Nota 2.md"], []),
        (["Semana.md", "Semana 02.md", "Semana 2.png"], []),
        ([" 2.md", ".md"], []),
    ]

    @Test("“Nome 2.md” ao lado de “Nome.md” parece cópia de conflito do iCloud", arguments: duplicates)
    func duplicateNames(_ paths: [String], _ expected: [String]) {
        #expect(CloudDuplicates.candidates(in: paths).map(\.copy) == expected)
    }

    @Test("O aviso das cópias “Nome 2” some quando o usuário diz que não é conflito, também depois de reabrir")
    func dismissDuplicate() async throws {
        _ = try writer(["Nota.md": "a\n", "Nota 2.md": "b\n"])
        let defaults = MemorySettings()
        let database = root.appending(path: ".indice.sqlite")
        let model = VaultModel(vaultURL: root, defaults: defaults, cloud: cloud, databaseURL: database)
        await model.start()
        #expect(model.cloudDuplicates == [CloudDuplicates.Candidate(copy: "Nota 2.md", original: "Nota.md")])
        model.dismissCloudDuplicate(model.cloudDuplicates[0])
        #expect(model.cloudDuplicates.isEmpty)
        let reopened = VaultModel(vaultURL: root, defaults: defaults, cloud: cloud, databaseURL: database)
        await reopened.start()
        #expect(reopened.cloudDuplicates.isEmpty)
    }

    @Test("Notas com versões em conflito aparecem no aviso do vault")
    func vaultConflictList() async throws {
        let writer = try writer(["A.md": "a\n", "B.md": "b\n"])
        cloud.addConflict(CloudConflictVersion(contentURL: root.appending(path: "x"), modified: nil, device: nil),
                          for: writer.url(for: "B.md"))
        let model = VaultModel(vaultURL: root, defaults: MemorySettings(), cloud: cloud,
                               databaseURL: root.appending(path: ".indice.sqlite"))
        await model.start()
        for _ in 0..<100 where model.cloudConflictPaths.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(model.cloudConflictPaths == ["B.md"])
    }
}
