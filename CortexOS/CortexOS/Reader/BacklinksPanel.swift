import SwiftUI

/// Painel direito: propriedades da nota e as notas que apontam para ela, com a linha de contexto.
struct BacklinksPanel: View {
    @Environment(VaultModel.self) private var vault
    /// Os trechos são redesenhados quando o tema muda (os links usam a cor de destaque do tema).
    @AppStorage(CortexTheme.storageKey) private var themeID = CortexTheme.fallback.rawValue
    let nav: Navigator
    let workspace: NoteWorkspace

    @State private var backlinks: [Backlink] = []
    @State private var loadedPath: String?

    private struct LoadKey: Equatable {
        let path: String?
        let revision: Int
    }

    private struct Group: Identifiable {
        let sourcePath: String
        let items: [Backlink]
        var id: String { sourcePath }
    }

    var body: some View {
        let groups = Dictionary(grouping: backlinks, by: \.sourcePath)
            .map { Group(sourcePath: $0.key, items: $0.value) }
            .sorted { $0.sourcePath.localizedStandardCompare($1.sourcePath) == .orderedAscending }
        List {
            PropertiesSection(nav: nav, workspace: workspace)
            Section {
                if nav.currentFile == nil {
                    Text("Abra uma nota para ver quem aponta para ela.").foregroundStyle(.secondary)
                } else if groups.isEmpty && loadedPath == nav.currentFile {
                    Text("Nenhuma nota aponta para esta.").foregroundStyle(.secondary)
                }
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(VaultPath.displayName(group.sourcePath), systemImage: "doc.text")
                            .font(.headline)
                            .lineLimit(1)
                            .help(group.sourcePath)
                        ForEach(group.items) { item in
                            Button { open(item) } label: { contextRow(item) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 3)
                }
            } header: {
                Text("Backlinks" + (backlinks.isEmpty ? "" : " (\(backlinks.count))"))
            }
        }
        .listStyle(.sidebar)
        // Vidro: o material da janela aparece atrás do painel.
        .scrollContentBackground(.hidden)
        .task(id: LoadKey(path: nav.currentFile, revision: vault.revision)) {
            guard let path = nav.currentFile else {
                backlinks = []
                loadedPath = nil
                return
            }
            let result = await vault.backlinks(to: path)
            guard !Task.isCancelled else { return }
            backlinks = result
            loadedPath = path
        }
    }

    private func contextRow(_ item: Backlink) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if item.inFrontmatter {
                Image(systemName: "list.bullet.rectangle").help("Link numa propriedade")
            }
            Text(item.context.isEmpty ? AttributedString("(linha vazia)") : readable(item.context, theme: themeID))
                .lineLimit(3)
                .id(themeID)
                .multilineTextAlignment(.leading)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    /// A linha de contexto sem a sintaxe, como na prévia do editor: sem `**`, `[[ ]]`, marcadores de lista,
    /// e uma linha de tabela vira as células separadas por "·".
    private func readable(_ line: String, theme: String) -> AttributedString {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") {
            text = MarkdownTable.cells(text).filter { !$0.isEmpty }.joined(separator: " · ")
        } else if let prefix = text.range(of: #"^(?:>\s?)*(?:#{1,6}\s+|[-*+]\s+(?:\[.\]\s+)?|\d{1,9}[.)]\s+)?"#,
                                          options: .regularExpression) {
            text.removeSubrange(prefix)
        }
        let highlighter = MarkdownHighlighter(path: "", resolver: vault.resolver, isEditable: false)
        let rendered = NSMutableAttributedString(
            attributedString: highlighter.renderedInline(text, font: .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize)))
        // A cor vem do painel (secundária); só os links e o destaque mantêm a sua.
        rendered.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: rendered.length)) { value, range, _ in
            if value as? NSColor == NSColor.textColor { rendered.removeAttribute(.foregroundColor, range: range) }
        }
        return (try? AttributedString(rendered, including: \.appKit)) ?? AttributedString(text)
    }

    private func open(_ item: Backlink) {
        nav.open(item.sourcePath, anchor: item.inFrontmatter ? nil : .line(item.line))
    }
}
