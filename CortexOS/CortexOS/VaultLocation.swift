import Foundation

/// Onde fica o vault que o app abre.
///
/// Modo protótipo: o app só aceita a cópia local (`~/Documents/dev/cortex-os/vault-copia`).
/// Qualquer caminho dentro de `Library/Mobile Documents/` (o vault real no iCloud) é recusado
/// até o checklist 🚦 da especificação passar e o usuário aprovar a troca.
nonisolated enum VaultLocation {
    static let defaultsKey = "vaultPath"

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Documents/dev/cortex-os/vault-copia", directoryHint: .isDirectory)
    }

    static var current: URL {
        if let path = UserDefaults.standard.string(forKey: defaultsKey), !path.isEmpty {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        return defaultURL
    }

    static func isBlocked(_ url: URL) -> Bool {
        reachesMobileDocuments(url)
    }

    /// O caminho fica dentro de `~/Library/Mobile Documents/` (iCloud Drive e as pastas dos apps no iCloud, onde
    /// está o vault real), é essa pasta ou contém essa pasta (`~`, `~/Library`, `/`)? A comparação é feita no
    /// caminho padronizado (sem `..`) e sem links simbólicos, e sem diferenciar maiúsculas, como o disco do Mac.
    static func reachesMobileDocuments(_ url: URL) -> Bool {
        let path = canonicalPath(url).lowercased()
        let folder = path == "/" ? "/" : path + "/"
        let mobileDocuments = canonicalPath(FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Mobile Documents", directoryHint: .isDirectory)).lowercased() + "/"
        return folder.contains("/library/mobile documents/") || mobileDocuments.hasPrefix(folder)
    }

    /// Caminho padronizado (sem `.` e `..`) e com os links simbólicos resolvidos.
    static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

nonisolated struct VaultStatus: Sendable {
    let url: URL
    let noteCount: Int
}

nonisolated enum VaultError: Error {
    case blocked(URL)
    case missing(URL)
    case notAVault(URL)

    var title: String {
        switch self {
        case .blocked: "Vault real bloqueado"
        case .missing: "Vault não encontrado"
        case .notAVault: "Esta pasta não é um vault"
        }
    }

    var detail: String {
        switch self {
        case .blocked(let url): "No modo protótipo o app só abre a cópia local.\n\(url.path)"
        case .missing(let url): "Rode scripts/atualizar-copia.sh para criar a cópia.\n\(url.path)"
        case .notAVault(let url): "Falta a pasta .obsidian.\n\(url.path)"
        }
    }
}

/// Verificação do M0: a pasta existe, é um vault Obsidian e tem notas.
nonisolated enum VaultProbe {
    static func check(_ url: URL) -> Result<VaultStatus, VaultError> {
        if VaultLocation.isBlocked(url) { return .failure(.blocked(url)) }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return .failure(.missing(url))
        }
        guard fm.fileExists(atPath: url.appending(path: ".obsidian").path) else {
            return .failure(.notAVault(url))
        }

        // Pastas e arquivos ocultos (.obsidian, .trash, .git) ficam de fora.
        let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var count = 0
        while let item = enumerator?.nextObject() as? URL {
            if item.pathExtension.lowercased() == "md" { count += 1 }
        }
        return .success(VaultStatus(url: url, noteCount: count))
    }
}
