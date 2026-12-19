import AppKit
import SwiftUI

/// Item da árvore da barra lateral.
nonisolated struct SidebarNode: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    /// `nil` para pastas.
    let kind: VaultItemKind?
    var children: [SidebarNode]?

    var isFolder: Bool { kind == nil }
    var systemImage: String { kind?.systemImage ?? "folder" }

    static func folderID(_ path: String) -> String { "pasta:" + path }
    static func isFolderID(_ id: String) -> Bool { id.hasPrefix("pasta:") }
    /// Linha da seção Bases (o mesmo arquivo também aparece na árvore, com o caminho como id).
    static func baseID(_ path: String) -> String { "base:" + path }
    /// Prompt favorito na seção Prompts (o arquivo também aparece na árvore).
    static func promptID(_ path: String) -> String { "prompt:" + path }
    /// Caminho do arquivo de uma linha (da árvore ou das seções Bases e Prompts).
    static func path(fromID id: String) -> String {
        for prefix in ["base:", "prompt:"] where id.hasPrefix(prefix) { return String(id.dropFirst(prefix.count)) }
        return id
    }
    /// A linha selecionada é a desse arquivo numa das seções de cima (Bases ou Prompts).
    static func isSectionRow(_ id: String?, for file: String) -> Bool {
        guard let id, id != file else { return false }
        return path(fromID: id) == file
    }
}

/// Monta a árvore de pastas na ordem do vault (alfabética, pastas antes de arquivos, como o Obsidian).
nonisolated enum SidebarTree {
    static func build(files: [IndexedFile], showArchive: Bool) -> [SidebarNode] {
        final class Folder {
            var folders: [String: Folder] = [:]
            var files: [IndexedFile] = []
        }
        let root = Folder()
        for file in files where isVisible(file, showArchive: showArchive) {
            var folder = root
            for part in file.folder.split(separator: "/") {
                let key = String(part)
                if let next = folder.folders[key] {
                    folder = next
                } else {
                    let next = Folder()
                    folder.folders[key] = next
                    folder = next
                }
            }
            folder.files.append(file)
        }

        func nodes(_ folder: Folder, prefix: String) -> [SidebarNode] {
            let subfolders = folder.folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { name -> SidebarNode in
                    let path = prefix.isEmpty ? name : prefix + "/" + name
                    return SidebarNode(id: SidebarNode.folderID(path), name: name, path: path, kind: nil,
                                       children: nodes(folder.folders[name]!, prefix: path))
                }
            let leaves = folder.files
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { SidebarNode(id: $0.path, name: $0.displayName, path: $0.path, kind: $0.kind, children: nil) }
            return subfolders + leaves
        }
        return nodes(root, prefix: "")
    }

    static func isVisible(_ file: IndexedFile, showArchive: Bool) -> Bool {
        file.kind.appearsInSidebar && !file.isHidden && (showArchive || !file.isArchived)
    }
}

struct SidebarView: View {
    @Environment(VaultModel.self) private var vault
    @Bindable var nav: Navigator
    @Binding var showArchive: Bool
    var onNewNote: (String) -> Void = { _ in }
    var onTrash: (String) -> Void = { _ in }

    /// Pastas abertas. A pasta da nota aberta abre sozinha (e as acima dela).
    @State private var expanded: Set<String> = []
    @AppStorage(CortexTheme.storageKey) private var themeID = CortexTheme.fallback.rawValue
    private var theme: CortexTheme { CortexTheme(rawValue: themeID) ?? .fallback }
    /// Prompts favoritos, embaixo da galeria (lidos de novo quando o vault muda).
    @State private var favorites: [PromptItem] = []

    var body: some View {
        let nodes = SidebarTree.build(files: vault.files, showArchive: showArchive)
        let bases = vault.files
            .filter { $0.kind == .base && SidebarTree.isVisible($0, showArchive: showArchive) }
            .sorted { VaultPath.baseName($0.path).localizedStandardCompare(VaultPath.baseName($1.path)) == .orderedAscending }
        ScrollViewReader { proxy in
            List(selection: $nav.sidebarSelection) {
                if !bases.isEmpty {
                    Section("Bases") {
                        // Id próprio ("base:" + caminho): com o mesmo id da árvore, as duas linhas ficariam marcadas.
                        ForEach(bases.map { SidebarNode.baseID($0.path) }, id: \.self) { id in
                            let path = SidebarNode.path(fromID: id)
                            Label { Text(VaultPath.baseName(path)) } icon: {
                                Image(systemName: "tablecells").foregroundStyle(SidebarTint.base(theme))
                            }
                                .help(path)
                                .tag(Optional(id))
                        }
                    }
                }
                Section("Prompts") {
                    // Num ForEach, como as outras linhas: assim a linha também é selecionável pela acessibilidade.
                    ForEach([PromptLibrary.galleryPath], id: \.self) { id in
                        Label { Text("Galeria de prompts") } icon: {
                            Image(systemName: "square.grid.2x2").foregroundStyle(SidebarTint.gallery)
                        }
                            .help("Prompts de " + PromptLibrary.folder)
                            .tag(Optional(id))
                    }
                    ForEach(favorites.map { SidebarNode.promptID($0.path) }, id: \.self) { id in
                        let path = SidebarNode.path(fromID: id)
                        Label { Text(favorites.first { $0.path == path }?.title ?? VaultPath.displayName(path)) } icon: {
                            Image(systemName: "sparkles").foregroundStyle(SidebarTint.favorite)
                        }
                            .help(path)
                            .tag(Optional(id))
                    }
                }
                Section("Arquivos") {
                    ForEach(nodes) { node in
                        SidebarRow(node: node, expanded: $expanded)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .onChange(of: nav.current?.path, initial: true) { _, path in
                reveal(path, proxy: proxy)
            }
            .onChange(of: showArchive) { reveal(nav.current?.path, proxy: proxy) }
        }
        .task(id: vault.revision) { await loadFavorites() }
        .contextMenu(forSelectionType: String.self) { ids in
            if let selected = ids.first {
                let id = SidebarNode.path(fromID: selected)
                if PromptLibrary.isGallery(id) {
                    Button("Novo prompt…") { onNewNote(PromptLibrary.folder) }
                } else if SidebarNode.isFolderID(id) {
                    let folder = String(id.dropFirst("pasta:".count))
                    Button("Nova nota aqui…") { onNewNote(folder) }
                        .disabled(!WriteProtection.isWritable(folder + "/x.md"))
                } else {
                    Button("Nova nota nesta pasta…") { onNewNote(VaultPath.folder(id)) }
                        .disabled(!WriteProtection.isWritable(VaultPath.folder(id) + "/x.md"))
                    Button("Abrir no Obsidian") { vault.openInObsidian(id) }
                    Divider()
                    Button("Mover para a lixeira…") { onTrash(id) }
                        .disabled(!WriteProtection.isWritable(id))
                }
            }
        } primaryAction: { ids in
            // Duplo clique ou Return: abre no app. Desenhos e canvas mostram o aviso com o botão
            // "Abrir no Obsidian"; o app nunca abre o Obsidian sozinho.
            guard let id = ids.first else { return }
            if SidebarNode.isFolderID(id) {
                // O clique simples já abriu ou fechou a pasta; aqui só o Return.
                if NSApp.currentEvent?.type == .keyDown { toggle(id) }
            } else {
                nav.sidebarSelected(id)
            }
        }
        .onChange(of: nav.sidebarSelection) { previous, selection in
            // Clique numa pasta: abre ou fecha, sem precisar acertar a setinha. A seleção volta para a
            // nota aberta, para o próximo clique na mesma pasta também funcionar. (Pelas setas do teclado
            // a pasta só fica selecionada, como antes.)
            if let selection, SidebarNode.isFolderID(selection), Self.isMouseClick {
                toggle(selection)
                nav.sidebarSelection = previous
                return
            }
            nav.sidebarSelected(selection)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Toggle("Mostrar arquivo", isOn: $showArchive)
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("Mostra 4. Arquivo e 3. Recursos/Templates na barra lateral e na busca")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    /// A seleção não veio do teclado (setas): veio de um clique. (O SwiftUI pode avisar da mudança um
    /// instante depois do clique; o último evento ainda é o do mouse, e não uma tecla.)
    private static var isMouseClick: Bool {
        NSApp.currentEvent?.type != .keyDown
    }

    private func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    private func loadFavorites() async {
        let paths = vault.files.map(\.path).filter(PromptLibrary.isCandidate)
        let vaultURL = vault.vaultURL
        let loaded = await Task.detached(priority: .utility) {
            PromptLibrary.arranged(PromptLibrary.load(vaultURL: vaultURL, paths: paths)).filter(\.isFavorite)
        }.value
        guard !Task.isCancelled else { return }
        if loaded != favorites { favorites = loaded }
    }

    /// Abre as pastas até a nota e rola até ela.
    private func reveal(_ path: String?, proxy: ScrollViewProxy) {
        // Base aberta pela seção Bases: a seleção fica lá, a árvore não precisa abrir até o arquivo.
        guard let path, !PromptLibrary.isGallery(path), !SidebarNode.isSectionRow(nav.sidebarSelection, for: path) else { return }
        var folder = VaultPath.folder(path)
        var added = false
        while !folder.isEmpty {
            if expanded.insert(SidebarNode.folderID(folder)).inserted { added = true }
            folder = VaultPath.folder(folder)
        }
        // Depois que as pastas abriram, a linha da nota existe e dá para rolar até ela.
        DispatchQueue.main.asyncAfter(deadline: .now() + (added ? 0.05 : 0)) {
            proxy.scrollTo(path)
        }
    }
}

/// Uma linha da árvore: pasta (com as filhas) ou arquivo.
private struct SidebarRow: View {
    let node: SidebarNode
    @Binding var expanded: Set<String>
    @AppStorage(CortexTheme.storageKey) private var themeID = CortexTheme.fallback.rawValue
    private var theme: CortexTheme { CortexTheme(rawValue: themeID) ?? .fallback }

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: Binding(
                get: { expanded.contains(node.id) },
                set: { open in if open { expanded.insert(node.id) } else { expanded.remove(node.id) } })) {
                ForEach(children) { child in
                    SidebarRow(node: child, expanded: $expanded)
                }
            } label: {
                label
            }
        } else {
            label
        }
    }

    private var label: some View {
        Label { Text(node.name) } icon: {
            Image(systemName: node.isFolder ? "folder.fill" : node.systemImage)
                .foregroundStyle(node.isFolder ? SidebarTint.folder(node.path) : SidebarTint.file(node.kind, theme: theme))
        }
            .help(node.path)
            .tag(Optional(node.id))
            .id(node.id)
    }
}
