import SwiftUI

/// Ações da janela em foco, usadas pelos menus (⌘K, ⌘[, ⌘]…).
struct WindowActions {
    var search: () -> Void
    var back: () -> Void
    var forward: () -> Void
    var openInObsidian: () -> Void
    var toggleBacklinks: () -> Void
    var newNote: () -> Void
    var trashNote: () -> Void
    var showHistory: () -> Void
    var canGoBack: Bool
    var canGoForward: Bool
    var hasNote: Bool
    /// A nota aberta pode ir para a lixeira (nota Markdown fora das áreas protegidas).
    var canTrash: Bool
    /// A nota aberta tem histórico local (regra 12).
    var canShowHistory: Bool
}

extension FocusedValues {
    @Entry var windowActions: WindowActions?
}

/// Janela: barra lateral, leitor e painel de backlinks recolhível.
struct ContentView: View {
    @Environment(VaultModel.self) private var vault
    @State private var nav = Navigator()
    @State private var workspace = NoteWorkspace()
    @State private var showSearch = false
    @State private var showBacklinks = true
    @State private var showThemes = false
    @State private var newNoteFolder: String?
    @State private var trashCandidate: String?
    @State private var actionError: String?
    @State private var historyPath: String?
    @AppStorage("mostrarArquivo") private var showArchive = false
    @AppStorage(CortexTheme.storageKey) private var themeID = CortexTheme.fallback.rawValue

    var body: some View {
        ZStack {
            switch vault.phase {
            case .idle, .loading:
                ProgressView("Indexando o vault…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let title, let detail):
                ContentUnavailableView {
                    Label(title, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(detail)
                }
            case .ready:
                browser
            }
        }
        // Vidro nas bordas: a janela é translúcida; o texto das notas fica numa página lisa (`cortexPage`).
        .background(WindowBackdrop())
        .tint(Color(nsColor: (CortexTheme(rawValue: themeID) ?? .fallback).accent))
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .task { await vault.start() }
        // Regra 1: ao fechar a janela, grava o que estiver pendente.
        .onDisappear { workspace.saveBeforeLeaving() }
    }

    private var browser: some View {
        NavigationSplitView {
            SidebarView(nav: nav, showArchive: $showArchive,
                        onNewNote: { folder in newNoteFolder = folder },
                        onTrash: { path in trashCandidate = path })
                .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 420)
        } detail: {
            NoteDetailView(nav: nav, workspace: workspace, onShowHistory: { historyPath = $0 })
                .inspector(isPresented: $showBacklinks) {
                    BacklinksPanel(nav: nav, workspace: workspace)
                        .inspectorColumnWidth(min: 220, ideal: 290, max: 460)
                }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { nav.goBack() } label: { Label("Voltar", systemImage: "chevron.left") }
                    .disabled(!nav.canGoBack)
                    .help("Voltar (⌘[)")
                Button { nav.goForward() } label: { Label("Avançar", systemImage: "chevron.right") }
                    .disabled(!nav.canGoForward)
                    .help("Avançar (⌘])")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showSearch.toggle() } label: { Label("Buscar", systemImage: "magnifyingglass") }
                    .help("Buscar (⌘K)")
                Button { openCurrentInObsidian() } label: {
                    Label("Abrir no Obsidian", systemImage: "arrow.up.forward.app")
                }
                .disabled(nav.currentFile == nil)
                .help("Abrir no Obsidian (⇧⌘O)")
                Button { showThemes.toggle() } label: { Label("Tema de cores", systemImage: "paintpalette") }
                    .help("Escolher o tema de cores")
                    .popover(isPresented: $showThemes, arrowEdge: .bottom) { ThemePicker() }
                Button { showBacklinks.toggle() } label: {
                    Label("Propriedades e backlinks", systemImage: "sidebar.right")
                }
                .help("Mostrar ou esconder propriedades e backlinks (⌥⌘B)")
            }
        }
        .overlay {
            if showSearch {
                SearchPalette(isPresented: $showSearch, includeArchived: showArchive) { path in
                    nav.open(path)
                }
            }
        }
        .sheet(isPresented: Binding(get: { newNoteFolder != nil }, set: { if !$0 { newNoteFolder = nil } })) {
            NewNoteSheet(initialFolder: newNoteFolder ?? "") { path in nav.open(path) }
        }
        .sheet(isPresented: Binding(get: { historyPath != nil }, set: { if !$0 { historyPath = nil } })) {
            if let historyPath { HistorySheet(path: historyPath) }
        }
        .confirmationDialog(trashTitle, isPresented: Binding(get: { trashCandidate != nil },
                                                             set: { if !$0 { trashCandidate = nil } }),
                            titleVisibility: .visible, presenting: trashCandidate) { path in
            Button("Mover para a lixeira", role: .destructive) { trash(path) }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("A nota vai para a pasta .trash do vault, de onde pode ser recuperada.")
        }
        .alert("Não foi possível concluir", isPresented: Binding(get: { actionError != nil },
                                                                set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .focusedSceneValue(\.windowActions, WindowActions(
            search: { showSearch.toggle() },
            back: { nav.goBack() },
            forward: { nav.goForward() },
            openInObsidian: { openCurrentInObsidian() },
            toggleBacklinks: { showBacklinks.toggle() },
            newNote: { newNoteFolder = nav.selectedFolder ?? "0. Inbox" },
            trashNote: { trashCandidate = nav.currentFile },
            showHistory: { if canShowHistory { historyPath = nav.currentFile } },
            canGoBack: nav.canGoBack,
            canGoForward: nav.canGoForward,
            hasNote: nav.currentFile != nil,
            canTrash: nav.currentFile.map(WriteProtection.isWritable) ?? false,
            canShowHistory: canShowHistory))
    }

    private var canShowHistory: Bool {
        vault.history != nil && nav.currentFile.map { VaultItemKind(path: $0) == .note } == true
    }

    private var trashTitle: String {
        "Mover “\(trashCandidate.map(VaultPath.displayName) ?? "")” para a lixeira?"
    }

    /// Regra 8: grava o que estiver pendente, fecha a nota e move o arquivo para a `.trash/`.
    private func trash(_ path: String) {
        if workspace.document?.path == path { workspace.document?.close() }
        do {
            try vault.moveToTrash(path)
            nav.forget(path)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private var title: String {
        if PromptLibrary.isGallery(nav.current?.path) { return "Prompts" }
        return nav.current.map { VaultPath.displayName($0.path) } ?? "Cortex OS"
    }

    private var subtitle: String {
        if PromptLibrary.isGallery(nav.current?.path) { return PromptLibrary.folder }
        guard let path = nav.current?.path else { return vault.vaultName }
        let folder = VaultPath.folder(path)
        return folder.isEmpty ? vault.vaultName : folder
    }

    private func openCurrentInObsidian() {
        guard let path = nav.currentFile else { return }
        vault.openInObsidian(path)
    }
}

/// Menus "Arquivo", "Navegar" e "Visualizar".
struct CortexCommands: Commands {
    let capture: QuickCaptureController
    @FocusedValue(\.windowActions) private var actions
    @AppStorage("mostrarArquivo") private var showArchive = false
    @AppStorage(CortexTheme.storageKey) private var themeID = CortexTheme.fallback.rawValue
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nova nota…") { actions?.newNote() }
                .keyboardShortcut("n")
                .disabled(actions == nil)
            Button("Nova janela") { openWindow(id: "principal") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            // Sem atalho aqui: o atalho global (Ajustes) já abre a captura de qualquer app.
            Button("Captura rápida") { capture.showPanel() }
            Divider()
            Button("Histórico da nota…") { actions?.showHistory() }
                .disabled(actions?.canShowHistory != true)
            Button("Mover nota para a lixeira…") { actions?.trashNote() }
                .disabled(actions?.canTrash != true)
        }
        CommandMenu("Navegar") {
            Button("Buscar…") { actions?.search() }
                .keyboardShortcut("k")
                .disabled(actions == nil)
            Divider()
            Button("Voltar") { actions?.back() }
                .keyboardShortcut("[")
                .disabled(actions?.canGoBack != true)
            Button("Avançar") { actions?.forward() }
                .keyboardShortcut("]")
                .disabled(actions?.canGoForward != true)
            Divider()
            Button("Abrir no Obsidian") { actions?.openInObsidian() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(actions?.hasNote != true)
        }
        CommandGroup(after: .sidebar) {
            Picker("Tema de cores", selection: Binding(
                get: { CortexTheme(rawValue: themeID) ?? .fallback },
                set: { CortexTheme.select($0) })) {
                ForEach(CortexTheme.allCases) { theme in Text(theme.name).tag(theme) }
            }
            Toggle("Mostrar arquivo", isOn: $showArchive)
            Button("Mostrar ou esconder propriedades e backlinks") { actions?.toggleBacklinks() }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(actions == nil)
        }
    }
}
