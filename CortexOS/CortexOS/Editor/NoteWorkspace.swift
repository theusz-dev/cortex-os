import Foundation
import Observation

/// A nota aberta numa janela. O editor e o painel de propriedades trabalham sobre o mesmo documento.
@MainActor @Observable
final class NoteWorkspace {
    private(set) var document: NoteDocument?
    private(set) var loadError: (path: String, message: String)?
    /// Regra 13: a nota que está sendo baixada do iCloud antes de abrir.
    private(set) var downloadingPath: String?
    @ObservationIgnored private var loadingPath: String?

    /// Abre a nota do caminho (ou nenhuma). A nota anterior é gravada antes (regra 1).
    func show(_ path: String?, vault: VaultModel) async {
        if let document, document.path == path { return }
        document?.saveBeforeLeaving()
        loadingPath = path
        guard let path, VaultItemKind(path: path) == .note, let writer = vault.writer else {
            document = nil
            loadError = nil
            return
        }
        defer { if downloadingPath == path { downloadingPath = nil } }
        do {
            let opened = try await NoteDocument.open(path, writer: writer) { [weak self] in
                if self?.loadingPath == path { self?.downloadingPath = path }
            }
            guard loadingPath == path else { return }
            opened.onSaved = { [weak vault] in vault?.requestSync() }
            opened.onConflictCopyWhenLeaving = { [weak vault] copy in vault?.conflictCopyCreated(copy) }
            vault.documentOpened(opened)
            document = opened
            loadError = nil
        } catch {
            guard loadingPath == path else { return }
            document = nil
            loadError = (path, vault.file(at: path) == nil ? "A nota não existe mais no vault." : error.localizedDescription)
        }
    }

    /// O índice viu arquivos mudarem no disco.
    func vaultChanged(_ report: SyncReport) {
        guard let document else { return }
        if report.touched.contains(document.path) { document.diskMayHaveChanged() }
    }

    /// Grava o que estiver pendente (janela fechando).
    func saveBeforeLeaving() { document?.saveBeforeLeaving() }
}
