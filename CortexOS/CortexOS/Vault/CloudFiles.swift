import Foundation

/// Regra 13: onde está o conteúdo de um arquivo do iCloud.
nonisolated enum CloudState: Sendable, Equatable {
    /// Fora do iCloud (a cópia do protótipo, pastas temporárias).
    case local
    /// No iCloud e no Mac.
    case downloaded
    /// No iCloud, mas só na nuvem: é preciso baixar antes de ler.
    case notDownloaded
}

/// Uma versão da nota que o iCloud guardou em conflito (gravada em outro aparelho ao mesmo tempo).
nonisolated struct CloudConflictVersion: Sendable, Equatable {
    /// Onde o sistema guarda o conteúdo dessa versão (fora do vault).
    let contentURL: URL
    let modified: Date?
    /// Nome do aparelho que a gravou, quando o iCloud informa.
    let device: String?
}

/// O que o app pergunta ao iCloud. Só existe no iCloud Drive, então os testes usam uma versão de mentira.
nonisolated protocol CloudFiles: Sendable {
    /// A pasta (o vault) está no iCloud? Fora dele, nada mais é perguntado.
    func isInCloud(_ url: URL) -> Bool
    func state(of url: URL) -> CloudState
    func startDownloading(_ url: URL) throws
    /// Tem versões em conflito? (Consulta rápida, para o vault inteiro.)
    func hasConflicts(_ url: URL) -> Bool
    func conflictVersions(of url: URL) -> [CloudConflictVersion]
    /// Marca as versões em conflito como resolvidas (o conteúdo delas já foi guardado).
    func resolveConflicts(of url: URL) throws
}

/// O iCloud de verdade: propriedades `ubiquitousItem…` do arquivo e `NSFileVersion`.
nonisolated struct SystemCloud: CloudFiles {
    func isInCloud(_ url: URL) -> Bool {
        (try? fresh(url).resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
    }

    func state(of url: URL) -> CloudState {
        guard let values = try? fresh(url).resourceValues(forKeys: [.isUbiquitousItemKey,
                                                                    .ubiquitousItemDownloadingStatusKey]) else {
            // O iCloud de antes do macOS 14 deixava ".Nome.md.icloud" no lugar de uma nota só na nuvem.
            return FileManager.default.fileExists(atPath: Self.placeholder(for: url).path) ? .notDownloaded : .local
        }
        guard values.isUbiquitousItem == true else { return .local }
        return values.ubiquitousItemDownloadingStatus == .notDownloaded ? .notDownloaded : .downloaded
    }

    func startDownloading(_ url: URL) throws {
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    func hasConflicts(_ url: URL) -> Bool {
        (try? fresh(url).resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey]))?
            .ubiquitousItemHasUnresolvedConflicts == true
    }

    func conflictVersions(of url: URL) -> [CloudConflictVersion] {
        (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).map {
            CloudConflictVersion(contentURL: $0.url, modified: $0.modificationDate, device: $0.localizedNameOfSavingComputer)
        }
    }

    func resolveConflicts(of url: URL) throws {
        try FileCoordination.write(url, options: []) { url in
            for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
                version.isResolved = true
            }
        }
    }

    static func placeholder(for url: URL) -> URL {
        url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
    }

    /// Uma URL nova a cada pergunta: a `URL` guarda as respostas e repetiria a antiga.
    private func fresh(_ url: URL) -> URL { URL(fileURLWithPath: url.path) }
}

/// "Nome 2.md" ao lado de "Nome.md": é assim que o iCloud Drive guarda o outro lado de um conflito
/// (o Obsidian numera a partir de 1, então "Sem título 1.md" não entra). É só um indício: o aviso deixa o
/// usuário dizer que não é conflito.
nonisolated enum CloudDuplicates {
    struct Candidate: Sendable, Hashable {
        let copy: String
        let original: String
    }

    static func candidates(in paths: [String]) -> [Candidate] {
        let existing = Set(paths.map { $0.lowercased() })
        return paths.compactMap { path -> Candidate? in
            let name = VaultPath.name(path)
            guard name.lowercased().hasSuffix(".md") else { return nil }
            let stem = name.dropLast(3)
            guard let space = stem.lastIndex(of: " ") else { return nil }
            let number = stem[stem.index(after: space)...]
            guard !number.isEmpty, number.allSatisfy(\.isASCIIDigit), number.first != "0",
                  let value = Int(number), value >= 2 else { return nil }
            let base = stem[..<space]
            guard !base.isEmpty else { return nil }
            let folder = VaultPath.folder(path)
            let original = (folder.isEmpty ? "" : folder + "/") + base + ".md"
            guard existing.contains(original.lowercased()) else { return nil }
            return Candidate(copy: path, original: paths.first { $0.lowercased() == original.lowercased() } ?? original)
        }
        .sorted { $0.copy.localizedStandardCompare($1.copy) == .orderedAscending }
    }
}

private extension Character {
    nonisolated var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
