import SwiftUI

/// Busca ⌘K: nome do arquivo e `# H1` primeiro, depois texto completo. Enter abre.
struct SearchPalette: View {
    @Environment(VaultModel.self) private var vault
    @Binding var isPresented: Bool
    let includeArchived: Bool
    let onOpen: (String) -> Void

    @State private var query = ""
    @State private var results = SearchResults()
    /// A busca a que `results` responde (evita "Nada encontrado" enquanto a nova busca roda).
    @State private var resultsQuery = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Buscar por nome, título ou texto", text: $query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($focused)
                        .onSubmit(openSelected)
                        .onKeyPress(.downArrow) { move(1); return .handled }
                        .onKeyPress(.upArrow) { move(-1); return .handled }
                        .onExitCommand { isPresented = false }
                }
                .padding(14)
                Divider()
                resultsList
                Divider()
                footer
            }
            .frame(width: 640)
            .frame(maxHeight: 480)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
            .padding(.top, 56)
        }
        .onAppear { focused = true }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let found = await vault.search(query, includeArchived: includeArchived)
            guard !Task.isCancelled else { return }
            results = found
            resultsQuery = query
            selection = 0
        }
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        hint("Digite para buscar no vault.")
                    } else if results.all.isEmpty && resultsQuery == query {
                        hint("Nada encontrado.")
                    }
                    if !results.titleHits.isEmpty {
                        sectionHeader("Títulos")
                        ForEach(Array(results.titleHits.enumerated()), id: \.element.id) { offset, hit in
                            row(hit, index: offset)
                        }
                    }
                    if !results.textHits.isEmpty {
                        sectionHeader("Texto")
                        ForEach(Array(results.textHits.enumerated()), id: \.element.id) { offset, hit in
                            row(hit, index: results.titleHits.count + offset)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .onChange(of: selection) { _, index in
                let all = results.all
                if all.indices.contains(index) { proxy.scrollTo(all[index].id) }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("↑↓ escolher · Enter abrir · Esc fechar")
            Spacer()
            Text(includeArchived ? "Inclui Arquivo e Templates" : "Arquivo e Templates fora da busca (Mostrar arquivo)")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func hint(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).padding(14)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func row(_ hit: SearchHit, index: Int) -> some View {
        let isSelected = index == selection
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: hit.kind.systemImage)
                .foregroundStyle(isSelected ? .white : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(hit.displayName).fontWeight(.medium).lineLimit(1)
                    if let title = hit.title, title != hit.displayName {
                        Text("# \(title)").lineLimit(1).opacity(0.7)
                    }
                }
                Text(VaultPath.folder(hit.path).isEmpty ? "raiz do vault" : VaultPath.folder(hit.path))
                    .font(.caption)
                    .lineLimit(1)
                    .opacity(0.7)
                if let snippet = hit.snippet {
                    Text(Self.highlighted(snippet))
                        .font(.callout)
                        .lineLimit(2)
                        .opacity(0.85)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(isSelected ? .white : .primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            selection = index
            openSelected()
        }
        .id(hit.id)
    }

    private func move(_ delta: Int) {
        let count = results.all.count
        guard count > 0 else { return }
        selection = min(max(selection + delta, 0), count - 1)
    }

    private func openSelected() {
        guard resultsQuery == query else {
            // Enter antes de a busca terminar: busca agora e abre o primeiro resultado.
            let current = query
            Task {
                results = await vault.search(current, includeArchived: includeArchived)
                resultsQuery = current
                selection = 0
                openCurrent()
            }
            return
        }
        openCurrent()
    }

    private func openCurrent() {
        let all = results.all
        guard all.indices.contains(selection) else { return }
        isPresented = false
        onOpen(all[selection].path)
    }

    /// Termos entre `\u{1}` e `\u{2}` (marcados pelo FTS5) ficam em negrito.
    static func highlighted(_ snippet: String) -> AttributedString {
        var result = AttributedString()
        var bold = false
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            var part = AttributedString(buffer)
            if bold { part.inlinePresentationIntent = .stronglyEmphasized }
            result += part
            buffer = ""
        }
        for character in snippet {
            if character == "\u{1}" { flush(); bold = true }
            else if character == "\u{2}" { flush(); bold = false }
            else { buffer.append(character) }
        }
        flush()
        return result
    }
}
