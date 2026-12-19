import AppKit
import Observation
import os

/// A interface pequena entre a nota e o editor (decisão 6 da especificação): a nota pede o texto
/// atual ao editor, e o editor avisa quando o texto muda (`NoteDocument.bodyDidChange`).
@MainActor
protocol NoteBodyEditor: AnyObject {
    func currentBody() -> String
}

/// Os dois lados mudaram (regra 3): o usuário escolhe.
enum SaveConflict: Equatable {
    /// O arquivo mudou no disco depois de aberto.
    case changedOnDisk
    /// O arquivo foi apagado ou movido no disco.
    case deletedOnDisk
}

enum ConflictChoice {
    case keepMine, keepDisk, saveCopy
}

/// Uma nota aberta para edição: o frontmatter (editado no painel de propriedades), o corpo
/// (no editor) e tudo o que as regras de escrita pedem — salvamento automático, conferência antes
/// de gravar, `updated:` automático.
@MainActor @Observable
final class NoteDocument {
    let path: String
    /// O frontmatter como está agora (com as edições do painel ainda não gravadas).
    private(set) var frontmatter: Frontmatter?
    /// Corpo como foi carregado ou gravado por último.
    private(set) var savedBody: String
    /// Títulos, links e linhas do corpo carregado (para as âncoras e a barra de estado).
    private(set) var outline: MarkdownOutline
    /// `nil` se o app pode gravar; senão, o motivo (regra 10, arquivo que não é UTF-8…).
    let readOnlyReason: String?
    private(set) var hasUnsavedEdits = false
    private(set) var lastSaved: Date?
    private(set) var saveError: String?
    /// Aviso depois de resolver um conflito ("sua versão foi salva como…").
    var notice: String?
    var conflict: SaveConflict?
    /// Muda quando o texto foi trocado pelo que está no disco: o editor recarrega.
    private(set) var loadToken = 0
    private(set) var isDeletedOnDisk = false
    /// Regra 13: versões desta nota que o iCloud guardou em conflito (gravadas em outro aparelho).
    private(set) var cloudConflicts: [CloudConflictVersion] = []
    /// Fechado de vez (a nota foi para a lixeira): nada mais é gravado.
    @ObservationIgnored private var isClosed = false
    /// Regra 13: o sistema avisa este documento quando o arquivo muda (inclusive pelo iCloud).
    @ObservationIgnored private var presenter: NotePresenter?

    @ObservationIgnored weak var editor: NoteBodyEditor?
    /// Texto entregue pelo editor ao ser fechado (troca de nota, janela fechada).
    @ObservationIgnored private var detachedBody: String?
    @ObservationIgnored private let hasBOM: Bool
    @ObservationIgnored private var savedData: Data
    @ObservationIgnored private var snapshot: FileSnapshot
    @ObservationIgnored private let writer: VaultWriter
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var userEditedUpdated = false
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?
    @ObservationIgnored var onSaved: (() -> Void)?
    /// Saiu da nota com o conflito sem resposta e a versão local virou esta cópia (para o aviso da janela).
    @ObservationIgnored var onConflictCopyWhenLeaving: ((String) -> Void)?
    @ObservationIgnored var today: () -> String = { VaultDate.string() }

    static let autosaveDelay: Duration = .seconds(1)
    private static let log = Logger(subsystem: "local.cortexos.CortexOS", category: "escrita")

    var isEditable: Bool { readOnlyReason == nil && !isDeletedOnDisk && !isClosed }

    /// Grava o que falta e fecha: depois disso o documento não grava mais (antes de apagar a nota).
    func close() {
        saveBeforeLeaving()
        isClosed = true
        autosaveTask?.cancel()
        editor = nil
        stopPresenting()
    }

    // MARK: Abrir

    private init(path: String, writer: VaultWriter, data: Data, snapshot: FileSnapshot, source: NoteSource,
                 outline: MarkdownOutline, readOnlyReason: String?) {
        self.path = path
        self.writer = writer
        self.savedData = data
        self.snapshot = snapshot
        self.hasBOM = source.hasBOM
        self.frontmatter = source.frontmatter
        self.savedBody = source.body
        self.outline = outline
        self.readOnlyReason = readOnlyReason
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveBeforeLeaving() }
        }
        let presenter = NotePresenter(url: writer.url(for: path)) { [weak self] in
            Task { @MainActor in self?.presentedFileChanged() }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        self.presenter = presenter
    }

    isolated deinit {
        autosaveTask?.cancel()
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
    }

    private func stopPresenting() {
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
    }

    /// O sistema avisou que o arquivo mudou (inclusive uma versão em conflito do iCloud).
    private func presentedFileChanged() {
        diskMayHaveChanged()
        refreshCloudConflicts()
    }

    nonisolated struct Loaded: Sendable {
        let data: Data
        let snapshot: FileSnapshot
        let source: NoteSource
        let outline: MarkdownOutline
        let isUTF8: Bool
    }

    /// Lê e separa a nota fora da thread principal.
    nonisolated static func read(_ path: String, writer: VaultWriter, presenter: NotePresenter? = nil) throws -> Loaded {
        let (data, snapshot) = try writer.read(path, presenter: presenter)
        let text = String(data: data, encoding: .utf8)
        let source = NoteSource(text ?? String(decoding: data, as: UTF8.self))
        return Loaded(data: data, snapshot: snapshot, source: source,
                      outline: MarkdownScanner.scan(source.body), isUTF8: text != nil)
    }

    /// Regra 13: uma nota que está só no iCloud é baixada antes (`onDownload` avisa a tela).
    static func open(_ path: String, writer: VaultWriter, downloadTimeout: Duration = .seconds(60),
                     onDownload: @escaping @MainActor () -> Void = {}) async throws -> NoteDocument {
        if writer.cloudState(path) == .notDownloaded {
            onDownload()
            try await writer.download(path, timeout: downloadTimeout)
        }
        let loaded = try await Task.detached(priority: .userInitiated) { try read(path, writer: writer) }.value
        var reason = WriteProtection.reason(for: path)
        if reason == nil && !loaded.isUTF8 {
            reason = "O arquivo não está em UTF-8: o app abre só para leitura para não estragá-lo."
        }
        let document = NoteDocument(path: path, writer: writer, data: loaded.data, snapshot: loaded.snapshot,
                                    source: loaded.source, outline: loaded.outline, readOnlyReason: reason)
        document.refreshCloudConflicts()
        return document
    }

    /// Linha do corpo para uma âncora (`Título`, `^bloco` ou número de linha).
    func line(for anchor: NoteAnchor) -> Int? {
        switch anchor {
        case .line(let line): line >= 0 ? line : nil
        case .subpath(let subpath): SubpathResolver.line(for: subpath, in: outline)
        }
    }

    // MARK: Edição

    /// O editor avisa a cada mudança de texto: salvamento ~1 s depois da última tecla (regra 1).
    func bodyDidChange() {
        guard isEditable else { return }
        if !hasUnsavedEdits { hasUnsavedEdits = true }
        scheduleAutosave()
    }

    /// O editor está sendo fechado: guarda o texto e grava já.
    func editorWillClose(body: String) {
        guard !isClosed else { return }
        detachedBody = body
        editor = nil
        saveBeforeLeaving()
    }

    func setProperty(_ key: String, to value: FrontmatterValue) {
        guard isEditable, var updated = frontmatter else { return }
        updated.set(key, to: value)
        guard updated != frontmatter else { return }
        if key == "updated" { userEditedUpdated = true }
        frontmatter = updated
        hasUnsavedEdits = true
        scheduleAutosave()
    }

    /// "Adicionar propriedades" numa nota sem frontmatter.
    func addFrontmatter(_ block: Frontmatter) {
        guard isEditable, frontmatter == nil else { return }
        frontmatter = block
        hasUnsavedEdits = true
        saveNow()
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    // MARK: Gravar

    private func currentBody() -> String {
        editor?.currentBody() ?? detachedBody ?? savedBody
    }

    private func currentData(touchingUpdated: Bool) -> (Data, Frontmatter?, String) {
        let body = currentBody()
        var block = frontmatter
        func join() -> Data { Data(NoteSource(hasBOM: hasBOM, frontmatter: block, body: body).joined().utf8) }
        var data = join()
        // Regra 5: só numa gravação que muda algo, só se a nota já tem `updated` e o usuário não o editou.
        if touchingUpdated, data != savedData, !userEditedUpdated, block?.touchUpdated(today: today()) == true {
            data = join()
        }
        return (data, block, body)
    }

    /// Grava agora se houver mudança. Nada é gravado se o texto é igual ao do disco.
    func saveNow() {
        autosaveTask?.cancel()
        autosaveTask = nil
        guard isEditable, conflict == nil else { return }
        let (data, block, body) = currentData(touchingUpdated: true)
        guard data != savedData else {
            if hasUnsavedEdits { hasUnsavedEdits = false }
            return
        }
        // Para o histórico (regra 12): mudou o texto ou só as propriedades?
        let action: WriteAction = body != savedBody ? .edit : .properties
        do {
            let newSnapshot = try writer.save(path, data: data, expecting: snapshot, action: action, presenter: presenter)
            didWrite(data: data, snapshot: newSnapshot, frontmatter: block, body: body)
        } catch VaultWriteError.conflict(_, let existsOnDisk) {
            conflict = existsOnDisk ? .changedOnDisk : .deletedOnDisk
        } catch {
            saveError = error.localizedDescription
            Self.log.error("Falha ao gravar: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A nota vai sair da tela (troca de nota, editor, janela ou app fechando).
    func saveBeforeLeaving() {
        guard conflict != nil else { return saveNow() }
        // Conflito sem resposta ("Decidir depois"): a versão local vira cópia de conflito e o disco fica
        // como está. Depois disso o documento não grava mais: o editor que se fecha ainda devolve o
        // texto antigo, que iria por cima do disco.
        if hasLocalChanges {
            do {
                let copy = try writeConflictCopy()
                onConflictCopyWhenLeaving?(copy)
            } catch {
                saveError = error.localizedDescription
                Self.log.error("Falha ao gravar a cópia de conflito: \(error.localizedDescription, privacy: .public)")
            }
        }
        conflict = nil
        isClosed = true
        autosaveTask?.cancel()
        editor = nil
        stopPresenting()
    }

    /// Grava a versão local ao lado da nota, como “Nome (conflito AAAA-MM-DD).md”.
    @discardableResult
    private func writeConflictCopy() throws -> String {
        let (data, _, _) = currentData(touchingUpdated: true)
        let copy = writer.conflictCopyPath(for: path, date: today())
        try writer.create(copy, data: data)
        notice = "Sua versão foi salva como “\(VaultPath.name(copy))”."
        onSaved?()
        return copy
    }

    private func didWrite(data: Data, snapshot: FileSnapshot, frontmatter block: Frontmatter?, body: String) {
        savedData = data
        self.snapshot = snapshot
        savedBody = body
        if frontmatter != block { frontmatter = block }
        hasUnsavedEdits = currentBody() != body
        userEditedUpdated = false
        saveError = nil
        lastSaved = Date()
        onSaved?()
    }

    // MARK: Disco

    /// O índice viu este arquivo mudar. Nossa própria gravação é ignorada (mesmo conteúdo);
    /// sem edição local, recarrega; com edição local, pergunta (regra 3).
    func diskMayHaveChanged() {
        guard conflict == nil, !isClosed else { return }
        // Só no iCloud agora: não dá para comparar; o download fica pedido e o aviso volta quando ele chegar.
        if writer.cloudState(path) == .notDownloaded {
            try? writer.cloud.startDownloading(writer.url(for: path))
            return
        }
        guard let current = writer.snapshot(path, presenter: presenter) else {
            if hasLocalChanges { conflict = .deletedOnDisk } else { isDeletedOnDisk = true }
            return
        }
        isDeletedOnDisk = false
        guard !current.sameContent(as: snapshot) else { return }
        if hasLocalChanges {
            conflict = .changedOnDisk
        } else {
            reloadFromDisk()
        }
    }

    private var hasLocalChanges: Bool { currentData(touchingUpdated: false).0 != savedData }

    func resolveConflict(_ choice: ConflictChoice) {
        guard let current = conflict else { return }
        conflict = nil
        switch choice {
        case .keepMine:
            let (data, block, body) = currentData(touchingUpdated: true)
            do {
                let newSnapshot = try writer.overwrite(path, data: data, action: .keepMine, presenter: presenter)
                isDeletedOnDisk = false
                didWrite(data: data, snapshot: newSnapshot, frontmatter: block, body: body)
            } catch {
                saveError = error.localizedDescription
            }
        case .keepDisk:
            if current == .deletedOnDisk {
                isDeletedOnDisk = true
                detachedBody = nil
                hasUnsavedEdits = false
            } else {
                reloadFromDisk()
            }
        case .saveCopy:
            do {
                try writeConflictCopy()
                if current == .deletedOnDisk {
                    isDeletedOnDisk = true
                    hasUnsavedEdits = false
                } else {
                    reloadFromDisk()
                }
            } catch {
                saveError = error.localizedDescription
            }
        }
    }

    /// Troca o texto pelo do disco, descartando o que não foi gravado.
    func reloadFromDisk() {
        autosaveTask?.cancel()
        do {
            let loaded = try Self.read(path, writer: writer, presenter: presenter)
            savedData = loaded.data
            snapshot = loaded.snapshot
            frontmatter = loaded.source.frontmatter
            savedBody = loaded.source.body
            outline = loaded.outline
            detachedBody = nil
            hasUnsavedEdits = false
            userEditedUpdated = false
            isDeletedOnDisk = false
            saveError = nil
            loadToken += 1
        } catch {
            isDeletedOnDisk = writer.snapshot(path) == nil
            saveError = isDeletedOnDisk ? nil : error.localizedDescription
        }
    }

    /// Texto que o editor deve mostrar ao (re)carregar.
    var bodyForEditor: String { detachedBody ?? savedBody }

    // MARK: Conflitos do iCloud (regra 13)

    func refreshCloudConflicts() {
        guard writer.isInCloud, !isClosed else { return }
        let versions = writer.cloud.conflictVersions(of: writer.url(for: path))
        if versions != cloudConflicts { cloudConflicts = versions }
    }

    /// Guarda cada versão em conflito do iCloud como “Nome (conflito iCloud AAAA-MM-DD).md” ao lado da nota
    /// (nada é sobrescrito) e só então marca o conflito como resolvido. A nota aberta fica como está.
    /// Devolve as cópias criadas.
    @discardableResult
    func saveCloudConflictCopies() throws -> [String] {
        var copies: [String] = []
        for version in cloudConflicts {
            guard let data = try FileCoordination.contents(of: version.contentURL)?.data else { continue }
            let copy = writer.conflictCopyPath(for: path, date: today(), label: "conflito iCloud")
            try writer.create(copy, data: data)
            copies.append(copy)
        }
        try writer.cloud.resolveConflicts(of: writer.url(for: path))
        cloudConflicts = []
        if !copies.isEmpty {
            notice = copies.count == 1
                ? "A versão do outro aparelho foi salva como “\(VaultPath.name(copies[0]))”."
                : "As \(copies.count) versões do outro aparelho foram salvas como cópias ao lado da nota."
            onSaved?()
        }
        Self.log.info("Conflito do iCloud guardado como cópia (\(copies.count, privacy: .public))")
        return copies
    }
}
