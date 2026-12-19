import Foundation
import Testing
@testable import CortexOS

/// A trava do vault real: nenhum caminho que chegue a `~/Library/Mobile Documents/` abre no app.
@Suite("Trava do vault real")
struct VaultLockTests {
    nonisolated static let home = FileManager.default.homeDirectoryForCurrentUser.path
    nonisolated static let realVault = home + "/Library/Mobile Documents/iCloud~md~obsidian/Documents/Cortex"

    @Test("O vault real e o que está dentro dele ficam bloqueados", arguments: [
        realVault,
        realVault + "/",
        realVault + "/1. Projetos",
        realVault + "/./1. Projetos/../",
        home + "/Library/Mobile Documents/com~apple~CloudDocs/Outra pasta",
        home + "/Documents/dev/cortex-os/vault-copia/../../../../Library/Mobile Documents/iCloud~md~obsidian/Documents/Cortex",
    ])
    func blocksTheRealVault(_ path: String) {
        #expect(VaultLocation.isBlocked(URL(filePath: path)))
    }

    @Test("Maiúsculas e minúsculas não abrem a trava (o disco do Mac não as diferencia)", arguments: [
        home + "/library/mobile documents/iCloud~md~obsidian/Documents/Cortex",
        home + "/LIBRARY/MOBILE DOCUMENTS/ICLOUD~MD~OBSIDIAN/DOCUMENTS/CORTEX",
        home + "/Library/Mobile documents/iCloud~md~obsidian/Documents/cortex",
    ])
    func ignoresCase(_ path: String) {
        #expect(VaultLocation.isBlocked(URL(filePath: path)))
    }

    @Test("A pasta Mobile Documents e as que a contêm também ficam bloqueadas", arguments: [
        home + "/Library/Mobile Documents",
        home + "/Library/Mobile Documents/",
        home + "/Library",
        home,
        "/Users",
        "/",
    ])
    func blocksFoldersAround(_ path: String) {
        #expect(VaultLocation.isBlocked(URL(filePath: path)))
    }

    // Precisa que o destino exista: um link para um caminho inexistente não se resolve (é o caso do CI).
    @Test("Um link simbólico que leva ao vault real fica bloqueado",
          .enabled(if: FileManager.default.fileExists(atPath: VaultLockTests.realVault)))
    func blocksSymlinks() throws {
        let root = TestSupport.temporaryDirectory()
        let link = root.appending(path: "parece-uma-copia")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: Self.realVault)
        #expect(VaultLocation.isBlocked(link))
        #expect(VaultLocation.isBlocked(link.appending(path: "1. Projetos")))
        #expect(throws: VaultWriteError.blocked) { try VaultWriter(vaultURL: link, cloud: FakeCloud()) }
    }

    @Test("A cópia e as pastas temporárias continuam abrindo")
    func allowsTheCopy() {
        #expect(!VaultLocation.isBlocked(VaultLocation.defaultURL))
        #expect(!VaultLocation.isBlocked(TestSupport.temporaryDirectory()))
        #expect(!VaultLocation.isBlocked(URL(filePath: Self.home + "/Documents/dev/cortex-os/vault-copia")))
    }

    @Test("O histórico nunca fica em Mobile Documents nem numa pasta que a contém")
    func historyNeverInICloud() {
        let vault = TestSupport.temporaryDirectory()
        for path in [Self.home + "/library/mobile documents/historico", Self.home + "/Library", Self.home] {
            #expect(!VaultHistory(root: URL(filePath: path)).isSafe(for: vault))
        }
    }
}
