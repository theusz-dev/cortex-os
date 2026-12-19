import AppKit
import Observation
import os

/// Estado do vault aberto, compartilhado por todas as janelas.
/// As gravações passam todas pelo `writer` (regras de escrita em `VaultWriter`).
@MainActor @Observable
final class VaultModel {
    enum Phase {
        case idle
        case loading
        case ready
        case failed(title: String, detail: String)
    }

    let vaultURL: URL
    private(set) var phase: Phase = .idle
    private(set) var files: [IndexedFile] = []
    private(set) var filesByPath: [String: IndexedFile] = [:]
    private(set) var resolver = LinkResolver(paths: [])
    /// Muda a cada sincronização que alterou algo.
    private(set) var revision = 0
    private(set) var lastReport = SyncReport()
    /// Muda quando arquivos entram ou saem (os links das notas abertas mudam de cor).
    private(set) var fileSetRevision = 0
    private(set) var indexSummary = ""
    private(set) var writer: VaultWriter?
    /// Cópias de conflito criadas ao sair de uma nota sem decidir (regra 3). O aviso fica até o usuário
    /// abrir a cópia ou dispensá-lo, também de uma execução do app para a outra.
    private(set) var conflictCopies: [String]
    /// Regra 13: "Nome 2.md" ao lado de "Nome.md", o jeito como o iCloud guarda o outro lado de um conflito
    /// (sem os que o usuário disse que não são conflito).
    private(set) var cloudDuplicates: [CloudDuplicates.Candidate] = []
    /// Regra 13: notas com versões em conflito guardadas pelo iCloud (só num vault no iCloud).
    private(set) var cloudConflictPaths: [String] = []
    /// Regra 12: onde ficam as versões anteriores; `nil` nos testes que não o pedem.
    let history: VaultHistory?
    @ObservationIgnored let cloud: any CloudFiles
    @ObservationIgnored private let databaseURL: URL
    @ObservationIgnored private let defaults: SettingsStore
    @ObservationIgnored private var pruneTask: Task<Void, Never>?

    /// Documentos abertos nas janelas (a captura rápida grava o Inbox sem passar por cima de um deles).
    @ObservationIgnored private var documents: [WeakDocument] = []
    @ObservationIgnored private var index: VaultIndex?
    @ObservationIgnored private var watcher: VaultWatcher?
    @ObservationIgnored private var syncRunning = false
    @ObservationIgnored private var syncAgain = false
    nonisolated private static let log = Logger(subsystem: "local.cortexos.CortexOS", category: "indice")

    init(vaultURL: URL = VaultLocation.current, defaults: SettingsStore = UserDefaults.standard,
         history: VaultHistory? = nil, cloud: any CloudFiles = SystemCloud(),
         databaseURL: URL = VaultIndex.defaultDatabaseURL) {
        self.vaultURL = vaultURL
        self.databaseURL = databaseURL
        self.defaults = defaults
        self.history = history
        self.cloud = cloud
        conflictCopies = defaults.stringArray(forKey: "conflictCopies:" + vaultURL.path) ?? []
    }

    isolated deinit {
        pruneTask?.cancel()
    }

    var vaultName: String { vaultURL.lastPathComponent }

    func start() async {
        guard case .idle = phase else { return }
        phase = .loading
        if case .failure(let error) = VaultProbe.check(vaultURL) {
            phase = .failed(title: error.title, detail: error.detail)
            return
        }
        do {
            writer = try VaultWriter(vaultURL: vaultURL, history: history, cloud: cloud)
            let index = try VaultIndex(vaultURL: vaultURL, databaseURL: databaseURL, cloud: cloud)
            self.index = index
            let clock = ContinuousClock()
            let start = clock.now
            let report = try await index.sync()
            await apply(report, from: index)
            let elapsed = clock.now - start
            let notes = files.filter { $0.kind.isMarkdown }.count
            indexSummary = "\(notes) notas · índice pronto em \(Self.format(elapsed))"
            Self.log.info("Índice pronto: \(notes, privacy: .public) notas em \(Self.format(elapsed), privacy: .public)")
            phase = .ready
            startWatching()
            startPruningHistory()
            refreshCloudConflicts(paths: nil)
        } catch {
            phase = .failed(title: "Falha ao montar o índice", detail: String(describing: error))
        }
    }

    // MARK: - Avisos de cópia de conflito

    func conflictCopyCreated(_ path: String) {
        conflictCopies.removeAll { $0 == path }
        conflictCopies.append(path)
        defaults.set(conflictCopies, forKey: "conflictCopies:" + vaultURL.path)
    }

    func dismissConflictCopy(_ path: String) {
        conflictCopies.removeAll { $0 == path }
        defaults.set(conflictCopies, forKey: "conflictCopies:" + vaultURL.path)
    }

    /// Os avisos cuja cópia ainda existe no disco.
    var visibleConflictCopies: [String] {
        conflictCopies.filter { FileManager.default.fileExists(atPath: url(for: $0).path) }
    }

    // MARK: - Histórico local (regra 12)

    /// Limpa as versões com mais de 30 dias ao abrir e depois uma vez por dia (o app pode ficar semanas
    /// aberto na barra de menus).
    private func startPruningHistory() {
        guard let history, pruneTask == nil else { return }
        pruneTask = Task.detached(priority: .background) {
            while !Task.isCancelled {
                let removed = history.prune()
                if removed > 0 {
                    Self.log.info("Histórico: \(removed, privacy: .public) versão(ões) com mais de 30 dias apagada(s)")
                }
                try? await Task.sleep(for: .seconds(86_400))
            }
        }
    }

    func historyVersions(of path: String) async -> [HistoryVersion] {
        guard let history else { return [] }
        let vaultURL = vaultURL
        return await Task.detached(priority: .userInitiated) { history.versions(of: path, vaultURL: vaultURL) }.value
    }

    func historyFolder(for path: String) -> URL? {
        history?.folder(for: path, vaultURL: vaultURL)
    }

    /// Volta a nota para uma versão do histórico. A versão de agora vai antes para o histórico, então
    /// dá para desfazer pelo próprio histórico. O `updated` vira hoje (regra 5), como em qualquer gravação.
    /// Se a nota está aberta no app, a edição pendente é gravada antes; com conflito, nada muda.
    func restore(_ version: HistoryVersion, of path: String) throws {
        guard let writer else { throw VaultWriteError.blocked }
        let open = openDocuments.filter { $0.path == path }
        for document in open where document.isEditable {
            if document.conflict == nil { document.saveNow() }
            if document.conflict != nil {
                throw RestoreError(message: "A nota está com um conflito sem resposta. Resolva o conflito e restaure de novo.")
            }
            if document.hasUnsavedEdits {
                throw RestoreError(message: "A edição aberta da nota não foi gravada\(document.saveError.map { " (\($0))" } ?? ""). Nada foi restaurado.")
            }
        }
        guard let data = FileManager.default.contents(atPath: version.url.path) else {
            throw RestoreError(message: "A versão não está mais no histórico.")
        }
        try Self.restore(data, to: path, writer: writer)
        for document in open { document.diskMayHaveChanged() }
        Self.log.info("Versão do histórico restaurada")
        requestSync()
    }

    nonisolated static func restore(_ data: Data, to path: String, writer: VaultWriter,
                                    today: String = VaultDate.string()) throws {
        var restored = data
        if let text = String(data: data, encoding: .utf8) {
            var source = NoteSource(text)
            source.frontmatter?.touchUpdated(today: today)
            restored = Data(source.joined().utf8)
        }
        do {
            let (_, snapshot) = try writer.read(path)
            try writer.save(path, data: restored, expecting: snapshot, action: .restore)
        } catch VaultWriteError.missing {
            // A nota saiu do vault: a versão a recria no mesmo lugar.
            try writer.create(path, data: restored)
        }
    }

    // MARK: - Conflitos do iCloud (regra 13)

    func dismissCloudDuplicate(_ candidate: CloudDuplicates.Candidate) {
        var dismissed = defaults.stringArray(forKey: dismissedDuplicatesKey) ?? []
        dismissed.append(candidate.copy)
        defaults.set(dismissed, forKey: dismissedDuplicatesKey)
        cloudDuplicates.removeAll { $0 == candidate }
    }

    private var dismissedDuplicatesKey: String { "naoConflitoICloud:" + vaultURL.path }

    private func refreshCloudDuplicates() {
        let dismissed = Set(defaults.stringArray(forKey: dismissedDuplicatesKey) ?? [])
        let candidates = CloudDuplicates.candidates(in: files.filter { !$0.isHidden }.map(\.path))
            .filter { !dismissed.contains($0.copy) }
        if candidates != cloudDuplicates { cloudDuplicates = candidates }
    }

    /// Quais notas têm versões em conflito no iCloud: todas ao abrir, depois só as que mudaram.
    private func refreshCloudConflicts(paths: Set<String>?) {
        guard let writer, writer.isInCloud else { return }
        let notes = files.filter { $0.kind.isMarkdown }.map(\.path)
        let check = paths.map { changed in notes.filter(changed.contains) } ?? notes
        let cloud = cloud
        let vaultURL = vaultURL
        Task {
            let withConflicts = await Task.detached(priority: .utility) {
                Set(check.filter { cloud.hasConflicts(vaultURL.appending(path: $0)) })
            }.value
            var current = paths == nil ? Set<String>() : Set(cloudConflictPaths)
            current.subtract(check)
            current.formUnion(withConflicts)
            let sorted = current.filter { filesByPath[$0] != nil }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            if sorted != cloudConflictPaths { cloudConflictPaths = sorted }
        }
    }

    // MARK: - Consultas

    func file(at path: String) -> IndexedFile? { filesByPath[path] }

    func url(for path: String) -> URL { vaultURL.appending(path: path) }

    func search(_ query: String, includeArchived: Bool) async -> SearchResults {
        guard let index else { return SearchResults() }
        return (try? await index.search(query, includeArchived: includeArchived)) ?? SearchResults()
    }

    func backlinks(to path: String) async -> [Backlink] {
        guard let index else { return [] }
        return (try? await index.backlinks(to: path)) ?? []
    }

    // MARK: - Ações

    /// Pastas onde se pode criar nota (as que têm arquivos, fora das ocultas e protegidas).
    var writableFolders: [String] {
        var folders: Set<String> = [""]
        for file in files where !file.isHidden {
            var folder = file.folder
            while !folder.isEmpty {
                folders.insert(folder)
                folder = VaultPath.folder(folder)
            }
        }
        return folders.filter { $0.isEmpty || WriteProtection.isWritable($0 + "/x.md") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func templates() -> [NoteTemplate] {
        TemplateLibrary.load(vaultURL: vaultURL, paths: files.map(\.path))
    }

    /// Caminho da nota nova, ou o motivo de não poder criá-la (regras 7 e 10).
    func newNotePath(title: String, folder: String) -> Result<String, Error> {
        switch FileNameRules.validate(title) {
        case .failure(let error):
            return .failure(error)
        case .success(let name):
            let path = (folder.isEmpty ? "" : folder + "/") + name + ".md"
            if let reason = WriteProtection.reason(for: path) {
                return .failure(VaultWriteError.protected(path: path, reason: reason))
            }
            let lower = path.lowercased()
            if files.contains(where: { $0.path.lowercased() == lower })
                || FileManager.default.fileExists(atPath: url(for: path).path) {
                return .failure(VaultWriteError.alreadyExists(path: path))
            }
            return .success(path)
        }
    }

    /// Regra 6: cria a nota a partir do template (só `{{title}}` e `{{date…}}` trocados).
    func createNote(title: String, folder: String, template: NoteTemplate?) throws -> String {
        guard let writer else { throw VaultWriteError.blocked }
        let path = try newNotePath(title: title, folder: folder).get()
        let name = VaultPath.displayName(path)
        let text = template.map { TemplateRenderer.render($0.raw, title: name) } ?? ""
        try writer.create(path, data: Data(text.utf8))
        Self.log.info("Nota criada")
        requestSync()
        return path
    }

    /// Regra 8: move a nota para a `.trash/` do vault.
    func moveToTrash(_ path: String) throws {
        guard let writer else { throw VaultWriteError.blocked }
        try writer.moveToTrash(path)
        Self.log.info("Nota movida para a lixeira")
        requestSync()
    }

    /// Kanban: arrastar um card grava a propriedade do `groupBy` e o `updated` na nota (nunca no `.base`).
    /// Confere o disco antes de gravar (regra 3) e respeita as áreas protegidas (regra 10).
    func moveCard(_ writes: [CardWrite], property: String) throws {
        guard let writer else { throw VaultWriteError.blocked }
        let count = try Self.moveCard(writes, property: property, writer: writer)
        guard count > 0 else { return }
        Self.log.info("Card movido no kanban (\(count, privacy: .public) notas gravadas)")
        requestSync()
    }

    /// Lê e calcula todas as notas antes de gravar a primeira: um valor que o app não edita não deixa
    /// a coluna gravada pela metade. Devolve quantas notas foram gravadas.
    nonisolated static func moveCard(_ writes: [CardWrite], property: String, writer: VaultWriter,
                                     today: String = VaultDate.string()) throws -> Int {
        var pending: [(path: String, data: Data, snapshot: FileSnapshot)] = []
        for write in writes {
            if let reason = WriteProtection.reason(for: write.path) {
                throw VaultWriteError.protected(path: write.path, reason: reason)
            }
            let (data, snapshot) = try writer.read(write.path)
            guard let text = String(data: data, encoding: .utf8) else {
                throw VaultWriteError.io(path: write.path, message: "o arquivo não é texto UTF-8")
            }
            guard let updated = try BaseEngine.movingCard(text, property: property, write: write, today: today)
            else { continue }
            pending.append((write.path, Data(updated.utf8), snapshot))
        }
        for item in pending {
            try writer.save(item.path, data: item.data, expecting: item.snapshot, action: .kanban)
        }
        return pending.count
    }

    /// Galeria de prompts: marca ou desmarca `favorito` na nota.
    func setFavorite(_ path: String, to favorite: Bool) throws {
        guard let writer else { throw VaultWriteError.blocked }
        guard try Self.setFavorite(path, to: favorite, writer: writer) else { return }
        Self.log.info("Favorito \(favorite ? "marcado" : "desmarcado", privacy: .public) num prompt")
        requestSync()
    }

    /// Devolve se a nota foi gravada.
    nonisolated static func setFavorite(_ path: String, to favorite: Bool, writer: VaultWriter,
                                        today: String = VaultDate.string()) throws -> Bool {
        if let reason = WriteProtection.reason(for: path) {
            throw VaultWriteError.protected(path: path, reason: reason)
        }
        let (data, snapshot) = try writer.read(path)
        guard let text = String(data: data, encoding: .utf8) else {
            throw VaultWriteError.io(path: path, message: "o arquivo não é texto UTF-8")
        }
        guard let updated = try PromptLibrary.settingFavorite(text, to: favorite, today: today) else { return false }
        try writer.save(path, data: Data(updated.utf8), expecting: snapshot, action: .favorite)
        return true
    }

    // MARK: - Captura rápida

    func documentOpened(_ document: NoteDocument) {
        documents.removeAll { $0.document == nil }
        documents.append(WeakDocument(document: document))
    }

    var openDocuments: [NoteDocument] { documents.compactMap(\.document) }

    /// Acrescenta o texto como item no fim do `0. Inbox/Inbox.md` (seção 4 da especificação).
    func capture(_ text: String) throws {
        guard let writer else { throw CaptureError.vaultNotReady }
        try QuickCapture.capture(text, writer: writer, openDocuments: openDocuments)
        requestSync()
    }

    func openInObsidian(_ path: String) {
        guard let url = ObsidianLink.url(vaultName: vaultName, filePath: path) else { return }
        NSWorkspace.shared.open(url)
    }

    func openWithDefaultApp(_ path: String) {
        NSWorkspace.shared.open(url(for: path))
    }

    // MARK: - Sincronização

    private func startWatching() {
        let watcher = VaultWatcher(url: vaultURL) { [weak self] in
            Task { @MainActor in self?.requestSync() }
        }
        watcher.start()
        self.watcher = watcher
    }

    /// Junta rajadas de eventos: no máximo uma sincronização rodando e uma na fila.
    func requestSync() {
        guard let index else { return }
        if syncRunning {
            syncAgain = true
            return
        }
        syncRunning = true
        Task {
            repeat {
                syncAgain = false
                if let report = try? await index.sync(), !report.isEmpty {
                    await apply(report, from: index)
                    Self.log.info("Índice atualizado: \(report.touched.count, privacy: .public) arquivo(s)")
                }
            } while syncAgain
            syncRunning = false
        }
    }

    private func apply(_ report: SyncReport, from index: VaultIndex) async {
        guard let files = try? await index.files(), let resolver = try? await index.currentResolver() else { return }
        self.files = files
        filesByPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        self.resolver = resolver
        lastReport = report
        if report.fileSetChanged { fileSetRevision += 1 }
        revision += 1
        refreshCloudDuplicates()
        if phase.isReady { refreshCloudConflicts(paths: report.touched) }
    }

    static func format(_ duration: Duration) -> String {
        let ms = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        return ms < 1000 ? "\(Int(ms.rounded())) ms" : String(format: "%.1f s", ms / 1000)
    }
}

private struct WeakDocument {
    weak var document: NoteDocument?
}

nonisolated struct RestoreError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension VaultModel.Phase {
    var isReady: Bool { if case .ready = self { true } else { false } }
}

/// Ponto da nota para onde rolar ao abrir.
nonisolated enum NoteAnchor: Equatable, Sendable {
    /// `Título`, `H1#H2` ou `^bloco` de um link.
    case subpath(String)
    /// Linha do corpo (vinda de um backlink).
    case line(Int)
}

/// Navegação de uma janela: nota atual, voltar e avançar.
@MainActor @Observable
final class Navigator {
    typealias Anchor = NoteAnchor

    struct Location: Equatable {
        var path: String
        var anchor: Anchor?
        /// Muda a cada navegação, mesmo para a mesma nota (para rolar de novo até a âncora).
        var token: Int
    }

    private(set) var current: Location?
    /// O arquivo do vault aberto (`nil` sem nada aberto e na galeria de prompts, que não é arquivo).
    var currentFile: String? {
        guard let path = current?.path, !PromptLibrary.isGallery(path) else { return nil }
        return path
    }
    private(set) var openedAt = ContinuousClock.now
    var sidebarSelection: String?
    @ObservationIgnored private var backStack: [Location] = []
    @ObservationIgnored private var forwardStack: [Location] = []
    @ObservationIgnored private var counter = 0
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// Aba aberta em cada Base desta janela (volta à mesma aba depois de abrir uma nota).
    private(set) var baseTabs: [String: Int] = [:]

    /// Filtro e busca da galeria de prompts desta janela (continuam iguais depois de abrir uma nota e voltar).
    var promptCategory: String?
    var promptSearch = ""

    func baseTab(for path: String) -> Int { baseTabs[path] ?? 0 }

    func setBaseTab(_ tab: Int, for path: String) { baseTabs[path] = tab }

    func open(_ path: String, anchor: Anchor? = nil) {
        if let current { backStack.append(current) }
        forwardStack.removeAll()
        go(to: path, anchor: anchor)
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        if let current { forwardStack.append(current) }
        go(to: previous.path, anchor: previous.anchor)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        if let current { backStack.append(current) }
        go(to: next.path, anchor: next.anchor)
    }

    /// Pasta selecionada na barra lateral (ou a da nota selecionada): destino da nova nota.
    var selectedFolder: String? {
        // Na galeria, a nova nota vai para a pasta dos prompts.
        if PromptLibrary.isGallery(sidebarSelection) || (sidebarSelection == nil && PromptLibrary.isGallery(current?.path)) {
            return PromptLibrary.folder
        }
        guard let selection = sidebarSelection else { return current.map { VaultPath.folder($0.path) } }
        if SidebarNode.isFolderID(selection) { return String(selection.dropFirst("pasta:".count)) }
        return VaultPath.folder(SidebarNode.path(fromID: selection))
    }

    /// A nota saiu do vault (foi para a lixeira): some do histórico e deixa de estar aberta.
    func forget(_ path: String) {
        backStack.removeAll { $0.path == path }
        forwardStack.removeAll { $0.path == path }
        if current?.path == path { current = nil }
        if sidebarSelection == path { sidebarSelection = nil }
        canGoBack = !backStack.isEmpty
        canGoForward = !forwardStack.isEmpty
    }

    /// Seleção feita na barra lateral.
    func sidebarSelected(_ id: String?) {
        guard let id, !SidebarNode.isFolderID(id) else { return }
        let path = SidebarNode.path(fromID: id)
        guard path != current?.path else { return }
        open(path)
    }

    private func go(to path: String, anchor: Anchor?) {
        counter += 1
        openedAt = ContinuousClock.now
        current = Location(path: path, anchor: anchor, token: counter)
        // Aberta pelas seções Bases ou Prompts: a seleção fica lá, em vez de pular para a árvore.
        if sidebarSelection != path && !SidebarNode.isSectionRow(sidebarSelection, for: path) { sidebarSelection = path }
        canGoBack = !backStack.isEmpty
        canGoForward = !forwardStack.isEmpty
    }
}
