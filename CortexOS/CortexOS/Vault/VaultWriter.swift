import CryptoKit
import Darwin
import Foundation

/// Como o arquivo estava quando o app o leu: base da conferência antes de salvar (regra 3).
nonisolated struct FileSnapshot: Sendable, Equatable {
    let hash: Data
    let size: Int
    let modified: Date?

    init(data: Data, modified: Date?) {
        hash = Data(SHA256.hash(data: data))
        size = data.count
        self.modified = modified
    }

    /// Mesmo conteúdo? A data sozinha não conta: tocar o arquivo sem mudar nada não é conflito.
    func sameContent(as other: FileSnapshot) -> Bool { size == other.size && hash == other.hash }
}

nonisolated enum VaultWriteError: Error, Equatable, LocalizedError {
    /// O vault real (iCloud) no modo protótipo.
    case blocked
    /// Área protegida (regra 10) ou arquivo que não é nota.
    case protected(path: String, reason: String)
    /// O arquivo mudou no disco depois de carregado. `existsOnDisk == false`: foi apagado.
    case conflict(path: String, existsOnDisk: Bool)
    case alreadyExists(path: String)
    case missing(path: String)
    case io(path: String, message: String)
    /// Regra 13: a nota está só no iCloud. O download já foi pedido.
    case notDownloaded(path: String)
    /// Regra 12: não deu para guardar a versão anterior no histórico, então nada foi gravado.
    case history(path: String, message: String)

    var errorDescription: String? {
        switch self {
        case .blocked: "O app não grava no vault real no modo protótipo."
        case .protected(_, let reason): reason
        case .conflict(let path, _): "“\(VaultPath.displayName(path))” mudou no disco desde que foi aberta."
        case .alreadyExists(let path): "Já existe “\(VaultPath.name(path))” nesta pasta."
        case .missing(let path): "“\(VaultPath.name(path))” não existe mais no vault."
        case .io(let path, let message): "Não foi possível gravar “\(VaultPath.name(path))”: \(message)"
        case .notDownloaded(let path):
            "“\(VaultPath.displayName(path))” está só no iCloud. O app pediu o download: tente de novo em instantes."
        case .history(let path, let message):
            "“\(VaultPath.displayName(path))” não foi gravada: não deu para guardar a versão anterior no histórico (\(message))."
        }
    }
}

/// Regra 10: onde o app nunca grava.
nonisolated enum WriteProtection {
    /// `nil` se o app pode gravar no caminho; senão, o motivo para mostrar ao usuário.
    static func reason(for path: String) -> String? {
        let parts = path.split(separator: "/")
        if parts.isEmpty || parts.contains(where: { $0.hasPrefix(".") || $0 == ".." }) {
            return "Pastas ocultas do vault (.obsidian, .trash…) não são gravadas pelo app."
        }
        if path.hasPrefix("3. Recursos/Templates/") {
            return "3. Recursos/Templates/ é protegida: os templates abrem só para leitura."
        }
        if path.hasPrefix("4. Arquivo/") {
            return "4. Arquivo/ é protegida: as notas arquivadas abrem só para leitura."
        }
        switch VaultItemKind(path: path) {
        case .note: return nil
        case .base: return "Os arquivos .base não são gravados na v1."
        case .excalidraw, .canvas: return "Desenhos e canvas são editados no Obsidian."
        case .attachment, .other: return "O app só grava notas Markdown."
        }
    }

    static func isWritable(_ path: String) -> Bool { reason(for: path) == nil }
}

/// Todas as gravações do app no vault passam por aqui.
///
/// - Gravação atômica (regra 2): arquivo temporário oculto na mesma pasta e troca com `rename`.
/// - Conferência antes de salvar (regra 3): se o disco mudou desde a leitura, nada é gravado.
/// - Áreas protegidas (regra 10) e a trava do vault real valem para tudo, inclusive apagar.
/// - Histórico local (regra 12): a versão que vai ser substituída (ou ir para a lixeira) é guardada antes,
///   dentro da mesma coordenação; se não der para guardá-la, nada é gravado.
/// - iCloud (regra 13): leitura e gravação coordenadas, e uma nota só na nuvem não é lida nem gravada
///   (o download é pedido e o erro diz para tentar de novo).
nonisolated struct VaultWriter: Sendable {
    let vaultURL: URL
    let history: VaultHistory?
    let cloud: any CloudFiles
    /// O vault está no iCloud? Fora dele o app nem pergunta o estado de cada nota.
    let isInCloud: Bool

    init(vaultURL: URL, history: VaultHistory? = nil, cloud: any CloudFiles = SystemCloud()) throws {
        guard !VaultLocation.isBlocked(vaultURL) else { throw VaultWriteError.blocked }
        if let history, !history.isSafe(for: vaultURL) {
            throw VaultWriteError.io(path: "", message: "o histórico não pode ficar dentro do vault nem no iCloud")
        }
        self.vaultURL = vaultURL
        self.history = history
        self.cloud = cloud
        isInCloud = cloud.isInCloud(vaultURL)
    }

    func url(for path: String) -> URL { vaultURL.appending(path: path) }

    // MARK: Leitura

    func read(_ path: String, presenter: NSFilePresenter? = nil) throws -> (data: Data, snapshot: FileSnapshot) {
        try requireDownloaded(path)
        let url = url(for: path)
        let contents: (data: Data, modified: Date?)?
        do {
            contents = try FileCoordination.contents(of: url, presenter: presenter)
        } catch {
            throw VaultWriteError.io(path: path, message: error.localizedDescription)
        }
        guard let contents else { throw VaultWriteError.missing(path: path) }
        return (contents.data, FileSnapshot(data: contents.data, modified: contents.modified))
    }

    /// Estado atual no disco; `nil` se o arquivo não existe (ou está só no iCloud).
    func snapshot(_ path: String, presenter: NSFilePresenter? = nil) -> FileSnapshot? {
        try? read(path, presenter: presenter).snapshot
    }

    /// Onde está a nota no iCloud (`.local` fora dele).
    func cloudState(_ path: String) -> CloudState {
        isInCloud ? cloud.state(of: url(for: path)) : .local
    }

    /// Regra 13: baixa a nota se ela está só no iCloud, esperando até `timeout`.
    func download(_ path: String, timeout: Duration = .seconds(60),
                  poll: Duration = .milliseconds(250)) async throws {
        guard cloudState(path) == .notDownloaded else { return }
        let url = url(for: path)
        do {
            try cloud.startDownloading(url)
        } catch {
            throw VaultWriteError.io(path: path, message: error.localizedDescription)
        }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while cloud.state(of: url) == .notDownloaded {
            guard clock.now < deadline else { throw VaultWriteError.notDownloaded(path: path) }
            try await Task.sleep(for: poll)
        }
    }

    // MARK: Gravação

    /// Grava por cima da nota, desde que o disco ainda esteja como `expected`.
    @discardableResult
    func save(_ path: String, data: Data, expecting expected: FileSnapshot, action: WriteAction = .edit,
              presenter: NSFilePresenter? = nil) throws -> FileSnapshot {
        try checkWritable(path)
        try requireDownloaded(path)
        return try coordinatedWrite(path, presenter: presenter) { url in
            guard let current = FileManager.default.contents(atPath: url.path) else {
                throw VaultWriteError.conflict(path: path, existsOnDisk: false)
            }
            guard FileSnapshot(data: current, modified: nil).sameContent(as: expected) else {
                throw VaultWriteError.conflict(path: path, existsOnDisk: true)
            }
            try recordHistory(current, of: path, action: action)
            return try write(data, to: url, path: path, exclusive: false)
        }
    }

    /// Grava sem conferir o disco: "manter a minha" depois de um conflito.
    @discardableResult
    func overwrite(_ path: String, data: Data, action: WriteAction = .keepMine,
                   presenter: NSFilePresenter? = nil) throws -> FileSnapshot {
        try checkWritable(path)
        try requireDownloaded(path)
        return try coordinatedWrite(path, presenter: presenter) { url in
            if let current = FileManager.default.contents(atPath: url.path) {
                try recordHistory(current, of: path, action: action)
            }
            return try write(data, to: url, path: path, exclusive: false)
        }
    }

    /// Cria uma nota nova; falha se o arquivo já existe. Não há versão anterior para o histórico.
    @discardableResult
    func create(_ path: String, data: Data) throws -> FileSnapshot {
        try checkWritable(path)
        let folder = url(for: path).deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { throw VaultWriteError.io(path: path, message: "a pasta não existe") }
        return try coordinatedWrite(path, presenter: nil) { url in
            try write(data, to: url, path: path, exclusive: true)
        }
    }

    /// Regra 8: move a nota para a `.trash/` do vault, como o Obsidian ("Nome 1.md" se o nome já existe).
    /// Devolve o caminho na lixeira.
    @discardableResult
    func moveToTrash(_ path: String, presenter: NSFilePresenter? = nil) throws -> String {
        try checkWritable(path)
        try requireDownloaded(path)
        let source = url(for: path)
        guard FileManager.default.fileExists(atPath: source.path) else { throw VaultWriteError.missing(path: path) }
        let trash = vaultURL.appending(path: ".trash", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        } catch {
            throw VaultWriteError.io(path: path, message: error.localizedDescription)
        }
        let name = VaultPath.name(path)
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        let moved: URL
        do {
            moved = try FileCoordination.move(source, into: trash, presenter: presenter) { source, trash in
                guard let current = FileManager.default.contents(atPath: source.path) else {
                    throw VaultWriteError.missing(path: path)
                }
                try recordHistory(current, of: path, action: .trash)
                for attempt in 0..<1000 {
                    let candidate = attempt == 0 ? name : "\(base) \(attempt)" + (ext.isEmpty ? "" : ".\(ext)")
                    let destination = trash.appending(path: candidate)
                    if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
                        return destination
                    }
                    guard errno == EEXIST else {
                        throw VaultWriteError.io(path: path, message: String(cString: strerror(errno)))
                    }
                }
                throw VaultWriteError.io(path: path, message: "nomes esgotados na lixeira")
            }
        } catch let error as VaultWriteError {
            throw error
        } catch {
            throw VaultWriteError.io(path: path, message: error.localizedDescription)
        }
        return ".trash/" + moved.lastPathComponent
    }

    /// `Nome (conflito AAAA-MM-DD).md` na mesma pasta, sem sobrescrever nada.
    func conflictCopyPath(for path: String, date: String, label: String = "conflito") -> String {
        let folder = VaultPath.folder(path)
        let base = VaultPath.displayName(path)
        for attempt in 1..<1000 {
            let suffix = attempt == 1 ? "" : " \(attempt)"
            let name = "\(base) (\(label) \(date)\(suffix)).md"
            let candidate = folder.isEmpty ? name : folder + "/" + name
            if !FileManager.default.fileExists(atPath: url(for: candidate).path) { return candidate }
        }
        return (folder.isEmpty ? "" : folder + "/") + "\(base) (\(label) \(date) \(UUID().uuidString.prefix(4))).md"
    }

    // MARK: Interno

    private func checkWritable(_ path: String) throws {
        guard !VaultLocation.isBlocked(vaultURL) else { throw VaultWriteError.blocked }
        if let reason = WriteProtection.reason(for: path) {
            throw VaultWriteError.protected(path: path, reason: reason)
        }
    }

    /// Regra 13: nota só na nuvem não é lida nem gravada; o download fica pedido.
    private func requireDownloaded(_ path: String) throws {
        guard cloudState(path) == .notDownloaded else { return }
        try? cloud.startDownloading(url(for: path))
        throw VaultWriteError.notDownloaded(path: path)
    }

    private func recordHistory(_ data: Data, of path: String, action: WriteAction) throws {
        guard let history else { return }
        do {
            try history.record(data, of: path, vaultURL: vaultURL, action: action)
        } catch let error as HistoryError {
            throw VaultWriteError.history(path: path, message: error.message)
        }
    }

    /// Gravação coordenada (regra 13); os erros de coordenação viram `io`.
    private func coordinatedWrite(_ path: String, presenter: NSFilePresenter?,
                                  _ body: (URL) throws -> FileSnapshot) throws -> FileSnapshot {
        do {
            return try FileCoordination.write(url(for: path), presenter: presenter, body)
        } catch let error as VaultWriteError {
            throw error
        } catch {
            throw VaultWriteError.io(path: path, message: error.localizedDescription)
        }
    }

    /// Temporário oculto (o índice, o FSEvents e o Obsidian ignoram nomes com ponto) e troca atômica.
    private func write(_ data: Data, to destination: URL, path: String, exclusive: Bool) throws -> FileSnapshot {
        let folder = destination.deletingLastPathComponent()
        let temporary = folder.appending(path: ".\(destination.lastPathComponent).cortexos-\(UUID().uuidString.prefix(8))")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw VaultWriteError.io(path: path, message: String(cString: strerror(errno))) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            if !exclusive, let permissions = try? FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] {
                try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
            }
        } catch {
            unlink(temporary.path)
            throw VaultWriteError.io(path: path, message: error.localizedDescription)
        }
        let result = exclusive
            ? renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL))
            : rename(temporary.path, destination.path)
        if result != 0 {
            let code = errno
            unlink(temporary.path)
            if exclusive && code == EEXIST { throw VaultWriteError.alreadyExists(path: path) }
            throw VaultWriteError.io(path: path, message: String(cString: strerror(code)))
        }
        return FileSnapshot(data: data, modified: modificationDate(destination))
    }

    private func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
