import Foundation

/// Por que o app grava: vai no nome da versão guardada no histórico.
nonisolated enum WriteAction: String, Sendable, CaseIterable {
    case edit = "edição"
    case properties = "propriedades"
    case kanban
    case favorite = "favorito"
    case capture = "captura"
    case trash = "lixeira"
    case restore = "restauração"
    case keepMine = "manter a minha"

    /// As gravações automáticas do editor (regra 1) guardam no máximo uma versão a cada
    /// `VaultHistory.editInterval`; as outras ações guardam sempre.
    var coalesces: Bool { self == .edit || self == .properties }
}

/// Uma versão guardada no histórico: o conteúdo da nota logo antes de uma gravação.
nonisolated struct HistoryVersion: Sendable, Hashable, Identifiable {
    let url: URL
    /// Quando a nota deixou de estar assim (a hora da gravação seguinte).
    let date: Date
    let action: String
    let size: Int
    var id: URL { url }
}

/// Regra 12: antes de cada gravação, a versão anterior da nota vai para
/// `~/Library/Application Support/CortexOS/historico/` e fica 30 dias.
///
/// - Uma pasta por nota, com o caminho dela no vault: `historico/<vault>/<pasta>/<Nota>.md/`.
/// - Cada versão é um `.md` com a data e a ação no nome, como `2026-12-18 19.48.51 captura.md`: abre em
///   qualquer editor e o Finder ordena pela data.
/// - O histórico guarda o texto das notas, inclusive o Diário: só existe neste Mac (fora do vault e do
///   iCloud), com permissão só para o usuário, e nada dele vai para os logs.
nonisolated struct VaultHistory: Sendable {
    let root: URL

    static let retention: TimeInterval = 30 * 86_400
    static let editInterval: TimeInterval = 120

    static var standard: VaultHistory {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return VaultHistory(root: support.appending(path: "CortexOS/historico", directoryHint: .isDirectory))
    }

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    /// O histórico nunca fica dentro do vault nem no iCloud.
    func isSafe(for vaultURL: URL) -> Bool {
        let vault = vaultURL.standardizedFileURL.resolvingSymlinksInPath().path
        let mine = root.resolvingSymlinksInPath().path
        return !VaultLocation.reachesMobileDocuments(root) && mine != vault && !mine.hasPrefix(vault + "/")
            && !vault.hasPrefix(mine + "/")
    }

    func folder(for path: String, vaultURL: URL) -> URL {
        root.appending(path: vaultURL.lastPathComponent, directoryHint: .isDirectory)
            .appending(path: path, directoryHint: .isDirectory)
    }

    // MARK: Guardar

    /// Guarda `data` como a versão de `path` que está para ser substituída. Devolve o arquivo criado, ou
    /// `nil` se não precisou (o mesmo conteúdo da última versão, ou digitação dentro do intervalo).
    @discardableResult
    func record(_ data: Data, of path: String, vaultURL: URL, action: WriteAction, now: Date = Date()) throws -> URL? {
        let folder = folder(for: path, vaultURL: vaultURL)
        if let latest = versions(in: folder).first {
            let age = now.timeIntervalSince(latest.date)
            if action.coalesces, WriteAction(rawValue: latest.action)?.coalesces == true,
               age >= 0, age < Self.editInterval {
                return nil
            }
            if latest.size == data.count, FileManager.default.contents(atPath: latest.url.path) == data {
                return nil
            }
        }
        try makeFolder(folder)
        let stamp = Self.stamp(now)
        for attempt in 1..<1000 {
            let name = attempt == 1 ? "\(stamp) \(action.rawValue).md" : "\(stamp) \(action.rawValue) \(attempt).md"
            let url = folder.appending(path: name)
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            if fd < 0 {
                if errno == EEXIST { continue }
                throw HistoryError(message: String(cString: strerror(errno)))
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: data)
                try handle.close()
            } catch {
                unlink(url.path)
                throw HistoryError(message: error.localizedDescription)
            }
            return url
        }
        throw HistoryError(message: "nomes esgotados")
    }

    // MARK: Consultar

    /// As versões guardadas da nota, da mais nova para a mais antiga.
    func versions(of path: String, vaultURL: URL) -> [HistoryVersion] {
        versions(in: folder(for: path, vaultURL: vaultURL))
    }

    private func versions(in folder: URL) -> [HistoryVersion] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        let found = names.compactMap { name -> (version: HistoryVersion, written: Date)? in
            guard let parsed = Self.parse(name) else { return nil }
            let url = folder.appending(path: name)
            guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            let written = attributes[.modificationDate] as? Date ?? parsed.date
            return (HistoryVersion(url: url, date: parsed.date, action: parsed.action, size: size), written)
        }
        // No mesmo segundo, vale a ordem em que foram gravadas (o APFS guarda a hora em nanossegundos).
        return found.sorted { ($0.version.date, $0.written) > ($1.version.date, $1.written) }.map(\.version)
    }

    // MARK: Limpar

    /// Apaga as versões com mais de 30 dias e as pastas que ficaram vazias. Só mexe dentro de `root` e só
    /// em arquivos com o nome que o próprio histórico dá. Devolve quantas versões saíram.
    @discardableResult
    func prune(now: Date = Date()) -> Int {
        let fm = FileManager.default
        let base = root.resolvingSymlinksInPath().path
        func isInside(_ url: URL) -> Bool {
            url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(base + "/")
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys) else { return 0 }
        var removed = 0
        var folders: [URL] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                folders.append(url)
                continue
            }
            guard values.isRegularFile == true, let parsed = Self.parse(url.lastPathComponent),
                  now.timeIntervalSince(parsed.date) > Self.retention, isInside(url) else { continue }
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        // As mais fundas primeiro, para a de cima ver que ficou vazia.
        for folder in folders.sorted(by: { $0.path.count > $1.path.count }) where isInside(folder) {
            if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? fm.removeItem(at: folder)
            }
        }
        return removed
    }

    // MARK: Nomes

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()

    /// `AAAA-MM-DD HH.MM.SS`, na hora local (os dois-pontos o Finder mostraria como barras).
    static func stamp(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02d %02d.%02d.%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// Data e ação de um nome dado por `record`; `nil` para qualquer outro arquivo.
    static func parse(_ name: String) -> (date: Date, action: String)? {
        let chars = Array(name.utf8)
        // "2026-12-18 19.48.51 x.md": 19 do carimbo, espaço, ação, ".md".
        guard chars.count > 23, name.hasSuffix(".md"), chars[19] == UInt8(ascii: " ") else { return nil }
        let layout = "dddd-dd-dd dd.dd.dd"
        for (char, expected) in zip(chars, layout.utf8) {
            if expected == UInt8(ascii: "d") {
                guard char >= UInt8(ascii: "0"), char <= UInt8(ascii: "9") else { return nil }
            } else if char != expected {
                return nil
            }
        }
        func number(_ range: Range<Int>) -> Int { Int(String(decoding: chars[range], as: UTF8.self)) ?? 0 }
        let components = DateComponents(year: number(0..<4), month: number(5..<7), day: number(8..<10),
                                        hour: number(11..<13), minute: number(14..<16), second: number(17..<19))
        guard let date = calendar.date(from: components) else { return nil }
        var action = String(decoding: chars[20..<(chars.count - 3)], as: UTF8.self)
        // "edição 2": a segunda versão no mesmo segundo.
        if let space = action.lastIndex(of: " "), action[action.index(after: space)...].allSatisfy(\.isNumber) {
            action = String(action[..<space])
        }
        return (date, action)
    }

    private func makeFolder(_ folder: URL) throws {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw HistoryError(message: error.localizedDescription)
        }
    }
}

nonisolated struct HistoryError: Error, Equatable {
    let message: String
}
