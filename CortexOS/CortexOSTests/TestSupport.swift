import Foundation
@testable import CortexOS

/// Apoio aos testes. Os testes com o vault usam só `vault-copia/`, lida no momento do teste:
/// nenhum conteúdo do vault (e nada do Diário) é copiado para o repositório.
enum TestSupport {
    /// `.../cortex-os/CortexOS/CortexOSTests/TestSupport.swift` → `.../cortex-os`
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static var vaultCopia: URL { repoRoot.appending(path: "vault-copia") }

    static var hasVaultCopia: Bool {
        FileManager.default.fileExists(atPath: vaultCopia.appending(path: ".obsidian").path)
    }

    static func isDiary(_ path: String) -> Bool { path.hasPrefix("2. Areas/Diary/") }

    /// Para mensagens de falha: caminhos do Diário nunca aparecem.
    static func safe(_ path: String) -> String { isDiary(path) ? "<Diário>" : path }

    static func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "cortexos-testes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Arquivos visíveis da cópia (sem pastas ocultas), relativos à raiz, em NFC.
    static func filesOnDisk() -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: vaultCopia.path) else { return [] }
        var paths: [String] = []
        while let relative = enumerator.nextObject() as? String {
            let type = enumerator.fileAttributes?[.type] as? FileAttributeType
            if (relative as NSString).lastPathComponent.hasPrefix(".") {
                if type == .typeDirectory { enumerator.skipDescendants() }
                continue
            }
            if type == .typeRegular { paths.append(VaultPath.nfc(relative)) }
        }
        return paths.sorted()
    }

    /// `git status --porcelain` da cópia: o M1 não pode mudar nada nela.
    static func gitStatus() throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", vaultCopia.path, "status", "--porcelain"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Conta eventos do FSEvents vindos de outra thread.
final class EventCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }

    /// Espera o contador passar de `previous`, até `timeout`.
    func wait(after previous: Int, timeout: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if value > previous { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return value > previous
    }
}

/// Ajustes na memória: um suite do `UserDefaults` deixaria um arquivo em ~/Library/Preferences.
final class MemorySettings: SettingsStore {
    private var values: [String: Any] = [:]
    func object(forKey defaultName: String) -> Any? { values[defaultName] }
    func data(forKey defaultName: String) -> Data? { values[defaultName] as? Data }
    func stringArray(forKey defaultName: String) -> [String]? { values[defaultName] as? [String] }
    func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    func removeObject(forKey defaultName: String) { values[defaultName] = nil }
}
