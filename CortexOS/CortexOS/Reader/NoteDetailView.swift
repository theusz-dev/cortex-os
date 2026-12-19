import os
import QuickLook
import SwiftUI

/// Coluna central: o editor da nota aberta.
struct NoteDetailView: View {
    @Environment(VaultModel.self) private var vault
    let nav: Navigator
    let workspace: NoteWorkspace
    var onShowHistory: (String) -> Void = { _ in }

    @State private var openMillis: String?
    @State private var quickLookURL: URL?
    /// "Decidir depois": o aviso de conflito some até o usuário pedir de novo pela barra de estado.
    @State private var conflictDeferred = false
    @State private var cloudError: String?

    private static let log = Logger(subsystem: "local.cortexos.CortexOS", category: "editor")

    var body: some View {
        // ZStack, não Group: num Group o `.task` iria para cada filho e recomeçaria (recarregando
        // a nota) quando o indicador de progresso dá lugar ao texto.
        ZStack {
            if let path = nav.current?.path {
                let kind = VaultItemKind(path: path)
                if PromptLibrary.isGallery(path) {
                    PromptGallery(nav: nav)
                } else if kind == .note {
                    noteView(path: path)
                } else if kind == .base {
                    BaseScreen(path: path, nav: nav)
                        .id(path)
                } else {
                    ExternalFileView(path: path, kind: kind)
                }
            } else {
                ContentUnavailableView {
                    Label("Nenhuma nota aberta", systemImage: "doc.text")
                } description: {
                    Text("Escolha uma nota na barra lateral, busque com ⌘K ou crie uma com ⌘N.\n\(vault.indexSummary)")
                }
            }
        }
        // A coluna inteira: sem isso, com a tela vazia, os avisos ficariam no meio dela.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                CaptureShortcutBanner()
                conflictCopyBanner
                cloudConflictsBanner
            }
        }
        .cortexPage()
        .alert("Não foi possível guardar a cópia", isPresented: Binding(get: { cloudError != nil },
                                                                      set: { if !$0 { cloudError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(cloudError ?? "")
        }
        .task(id: nav.current?.path) { await workspace.show(nav.current?.path, vault: vault) }
        .onChange(of: vault.revision) { workspace.vaultChanged(vault.lastReport) }
        .quickLookPreview($quickLookURL)
        .onChange(of: workspace.document?.conflict) { _, conflict in
            if conflict == nil { conflictDeferred = false }
        }
    }

    @ViewBuilder
    private func noteView(path: String) -> some View {
        if let document = workspace.document, document.path == path {
            if document.isDeletedOnDisk && document.conflict == nil {
                ContentUnavailableView {
                    Label("A nota não está mais no disco", systemImage: "doc.questionmark")
                } description: {
                    Text("Ela foi apagada, movida ou renomeada fora do app.")
                }
            } else {
                MarkdownEditorView(document: document, resolver: vault.resolver,
                                   fileSetRevision: vault.fileSetRevision,
                                   scrollRequest: scrollRequest(for: document),
                                   onOpenLink: open, onDisplayed: displayed)
                    .safeAreaInset(edge: .top, spacing: 0) { cloudVersionsBanner(document) }
                    // Barra de estado: uma cápsula de vidro no canto, por cima do texto.
                    .overlay(alignment: .bottomTrailing) { statusBar(document) }
                    .alert(conflictTitle(document), isPresented: conflictBinding(document),
                           presenting: document.conflict) { conflict in
                        conflictButtons(document, conflict)
                    } message: { conflict in
                        Text(conflict == .changedOnDisk
                             ? "A nota foi alterada fora do app (no Obsidian, por exemplo) e você também tem mudanças não gravadas."
                             : "A nota foi apagada ou movida fora do app e você tem mudanças não gravadas.")
                    }
            }
        } else if let error = workspace.loadError, error.path == path {
            ContentUnavailableView {
                Label("Não foi possível abrir a nota", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error.message)
            }
        } else if workspace.downloadingPath == path {
            VStack(spacing: 10) {
                ProgressView()
                Text("Baixando do iCloud…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: iCloud (regra 13)

    /// Esta nota tem versões em conflito guardadas pelo iCloud (gravadas em outro aparelho ao mesmo tempo).
    @ViewBuilder
    private func cloudVersionsBanner(_ document: NoteDocument) -> some View {
        let versions = document.cloudConflicts
        if !versions.isEmpty {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.icloud.fill").foregroundStyle(.orange)
                    Text(cloudVersionsText(versions)).lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Guardar como cópia") {
                        do {
                            try document.saveCloudConflictCopies()
                        } catch {
                            cloudError = error.localizedDescription
                        }
                    }
                    .help("Salva a outra versão ao lado da nota, sem mudar a nota, e marca o conflito como resolvido")
                }
                .cortexBanner()
            }
        }
    }

    private func cloudVersionsText(_ versions: [CloudConflictVersion]) -> String {
        let devices = Set(versions.compactMap(\.device)).sorted()
        let from = devices.isEmpty ? "outro aparelho" : devices.map { "“\($0)”" }.joined(separator: ", ")
        return versions.count == 1
            ? "O iCloud guardou uma versão desta nota feita em \(from) ao mesmo tempo que esta (conflito)."
            : "O iCloud guardou \(versions.count) versões desta nota feitas em \(from) ao mesmo tempo que esta (conflito)."
    }

    /// No vault inteiro: cópias "Nome 2.md" e notas com versões em conflito.
    @ViewBuilder
    private var cloudConflictsBanner: some View {
        let duplicates = vault.cloudDuplicates
        let conflicts = vault.cloudConflictPaths
        if !duplicates.isEmpty || !conflicts.isEmpty {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.icloud.fill").foregroundStyle(.orange)
                    Text(cloudSummary(duplicates: duplicates.count, conflicts: conflicts.count)).lineLimit(2)
                    Spacer(minLength: 8)
                    Menu("Ver") {
                        ForEach(conflicts, id: \.self) { path in
                            Button("“\(VaultPath.displayName(path))”: versões em conflito") { nav.open(path) }
                        }
                        if !conflicts.isEmpty && !duplicates.isEmpty { Divider() }
                        ForEach(duplicates, id: \.self) { candidate in
                            Menu("“\(VaultPath.displayName(candidate.copy))” (de “\(VaultPath.displayName(candidate.original))”)") {
                                Button("Abrir a cópia") { nav.open(candidate.copy) }
                                Button("Abrir a original") { nav.open(candidate.original) }
                                Divider()
                                Button("Não é conflito") { vault.dismissCloudDuplicate(candidate) }
                            }
                        }
                    }
                    .fixedSize()
                }
                .cortexBanner()
            }
        }
    }

    private func cloudSummary(duplicates: Int, conflicts: Int) -> String {
        var parts: [String] = []
        if conflicts > 0 {
            parts.append(conflicts == 1 ? "1 nota tem versões em conflito no iCloud" : "\(conflicts) notas têm versões em conflito no iCloud")
        }
        if duplicates > 0 {
            parts.append(duplicates == 1 ? "1 arquivo parece uma cópia de conflito do iCloud (“Nome 2”)"
                                         : "\(duplicates) arquivos parecem cópias de conflito do iCloud (“Nome 2”)")
        }
        return parts.joined(separator: " e ") + "."
    }

    // MARK: Conflito (regra 3)

    /// Aviso das cópias criadas ao sair de uma nota sem resolver o conflito. Clicar abre a cópia.
    @ViewBuilder
    private var conflictCopyBanner: some View {
        let copies = vault.visibleConflictCopies
        if !copies.isEmpty {
            VStack(spacing: 0) {
                ForEach(copies, id: \.self) { copy in
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Button { openConflictCopy(copy) } label: {
                            Text("Você saiu de uma nota sem resolver o conflito. A sua versão está em “\(VaultPath.displayName(copy))”.")
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }
                        .buttonStyle(.plain)
                        .help("Abrir a cópia")
                        Spacer(minLength: 8)
                        Button("Abrir") { openConflictCopy(copy) }
                        Button { vault.dismissConflictCopy(copy) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .help("Dispensar o aviso")
                    }
                    .cortexBanner()
                }
            }
        }
    }

    private func openConflictCopy(_ copy: String) {
        vault.dismissConflictCopy(copy)
        nav.open(copy)
    }

    private func conflictTitle(_ document: NoteDocument) -> String {
        "“\(VaultPath.displayName(document.path))” mudou no disco"
    }

    private func conflictBinding(_ document: NoteDocument) -> Binding<Bool> {
        // Lido aqui, durante o `body`: só assim a view se redesenha quando `conflictDeferred` muda.
        let present = document.conflict != nil && !conflictDeferred
        // O aviso fechou e o conflito continua aberto ("Decidir depois"): fica para a barra de estado.
        return Binding(get: { present }, set: { shown in
            if !shown, document.conflict != nil { conflictDeferred = true }
        })
    }

    @ViewBuilder
    private func conflictButtons(_ document: NoteDocument, _ conflict: SaveConflict) -> some View {
        Button(conflict == .changedOnDisk ? "Manter a minha" : "Recriar com a minha") {
            document.resolveConflict(.keepMine)
        }
        Button(conflict == .changedOnDisk ? "Manter a do disco" : "Descartar a minha", role: .destructive) {
            document.resolveConflict(.keepDisk)
        }
        Button("Salvar a minha como cópia") { document.resolveConflict(.saveCopy) }
        Button("Decidir depois", role: .cancel) {}  // o `set` do binding guarda o adiamento
    }

    // MARK: Barra de estado

    private func statusBar(_ document: NoteDocument) -> some View {
        let links = document.outline.links
        let unresolved = links.filter { vault.resolver.resolve($0.linkpath, from: document.path) == nil }.count
        // Discreta: só o estado da gravação (e links quebrados, se houver); o resto fica na dica.
        var details = "\(links.count) links"
        if unresolved > 0 { details += " · \(unresolved) para notas inexistentes" }
        if let openMillis { details += " · aberta em \(openMillis)" }
        return HStack(spacing: 10) {
            if unresolved > 0 {
                Label("\(unresolved)", systemImage: "link.badge.plus")
                    .foregroundStyle(.red.opacity(0.8))
                    .help(unresolved == 1 ? "1 link para nota inexistente" : "\(unresolved) links para notas inexistentes")
            }
            saveStatus(document)
                .help(details)
            if vault.history != nil {
                Button { onShowHistory(document.path) } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .buttonStyle(.borderless)
                .help("Histórico da nota: versões anteriores guardadas neste Mac")
                .accessibilityLabel("Histórico da nota")
            }
        }
        .cortexPill()
        .padding(10)
    }

    @ViewBuilder
    private func saveStatus(_ document: NoteDocument) -> some View {
        if document.conflict != nil {
            Button { conflictDeferred = false } label: {
                Label("Conflito: resolver…", systemImage: "exclamationmark.triangle")
            }
            .buttonStyle(.link)
            .foregroundStyle(.orange)
            .help("Nada é gravado até você escolher. Se sair da nota antes, a sua versão vira uma cópia de conflito.")
        } else if let error = document.saveError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .lineLimit(1)
                .help(error)
        } else if let reason = document.readOnlyReason {
            Label("Somente leitura", systemImage: "lock.fill").help(reason)
        } else if let notice = document.notice {
            Text(notice).lineLimit(1).help(notice)
        } else if document.hasUnsavedEdits {
            Text("Editando…")
        } else if let saved = document.lastSaved {
            Text("Salvo às \(saved.formatted(date: .omitted, time: .standard))")
        } else {
            Text("Sem alterações")
        }
    }

    private func scrollRequest(for document: NoteDocument) -> ScrollRequest? {
        guard let current = nav.current, current.path == document.path,
              let anchor = current.anchor, let line = document.line(for: anchor) else { return nil }
        return ScrollRequest(line: line, token: current.token)
    }

    private func displayed() {
        let elapsed = ContinuousClock.now - nav.openedAt
        let text = VaultModel.format(elapsed)
        DispatchQueue.main.async { openMillis = text }
        Self.log.info("Nota aberta em \(text, privacy: .public)")
    }

    /// ⌘-clique num link: nota (com âncora), anexo no Quick Look, desenho/canvas/Base no aviso, URL no navegador.
    private func open(_ link: EditorLink) {
        if let url = link.url {
            NSWorkspace.shared.open(url)
            return
        }
        guard let target = link.target else { return }
        switch VaultItemKind(path: target) {
        case .attachment:
            quickLookURL = vault.url(for: target)
        case .note:
            nav.open(target, anchor: link.wikilink?.subpath.map { .subpath($0) })
        default:
            nav.open(target)
        }
    }
}

/// Desenhos, canvas e Bases abrem no Obsidian; anexos, no app padrão do Mac.
struct ExternalFileView: View {
    @Environment(VaultModel.self) private var vault
    let path: String
    let kind: VaultItemKind

    var body: some View {
        ContentUnavailableView {
            Label(VaultPath.displayName(path), systemImage: kind.systemImage)
        } description: {
            if vault.file(at: path) == nil {
                Text("Este arquivo não existe no vault.")
            } else if kind.opensInObsidian {
                Text("\(kind.label): este tipo de arquivo abre no Obsidian.")
            } else {
                Text("\(kind.label): abre no app padrão do Mac.")
            }
        } actions: {
            if vault.file(at: path) != nil {
                if kind.opensInObsidian {
                    Button("Abrir no Obsidian") { vault.openInObsidian(path) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Abrir") { vault.openWithDefaultApp(path) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}
