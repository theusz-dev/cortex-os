import os
import SwiftUI

/// A galeria de prompts (seção 3 da especificação): cards com título, `category` e `use_case`,
/// favoritos primeiro, filtro por categoria e busca. Ações: Copiar, Abrir nota e favorito.
struct PromptGallery: View {
    @Environment(VaultModel.self) private var vault
    @Bindable var nav: Navigator

    @State private var items: [PromptItem]?
    @State private var filling: PromptItem?
    @State private var toast: Toast?
    @State private var actionError: String?

    private static let log = Logger(subsystem: "local.cortexos.CortexOS", category: "prompts")

    private struct Toast: Equatable {
        let id = UUID()
        let message: String
    }

    var body: some View {
        ZStack {
            if let items {
                content(items)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: vault.revision) { await load() }
        .sheet(item: $filling) { item in
            if let block = item.block {
                PromptFillSheet(item: item, block: block) { text, empty in copy(text, from: item, emptyFields: empty) }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Label(toast.message, systemImage: "checkmark.circle.fill")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
                    .padding(.bottom, 18)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: toast)
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { toast = nil }
        }
        .alert("Não foi possível gravar o favorito", isPresented: Binding(get: { actionError != nil },
                                                                         set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: Carregar

    private func load() async {
        let paths = vault.files.map(\.path).filter(PromptLibrary.isCandidate)
        let vaultURL = vault.vaultURL
        let clock = ContinuousClock()
        let start = clock.now
        let loaded = await Task.detached(priority: .userInitiated) {
            PromptLibrary.load(vaultURL: vaultURL, paths: paths)
        }.value
        guard !Task.isCancelled else { return }
        if loaded != items { items = loaded }
        let elapsed = VaultModel.format(clock.now - start)
        Self.log.info("Prompts lidos: \(loaded.count, privacy: .public) em \(elapsed, privacy: .public)")
    }

    // MARK: Conteúdo

    @ViewBuilder
    private func content(_ items: [PromptItem]) -> some View {
        let categories = PromptLibrary.categories(items)
        let category = nav.promptCategory.flatMap { categories.contains($0) ? $0 : nil }
        let shown = PromptLibrary.arranged(items, category: category, search: nav.promptSearch)
        VStack(spacing: 0) {
            filterBar(categories: categories, category: category, shown: shown.count, total: items.count)
            Divider()
            if items.isEmpty {
                ContentUnavailableView {
                    Label("Nenhum prompt", systemImage: "text.bubble")
                } description: {
                    Text("As notas com type: prompt em \(PromptLibrary.folder)/ aparecem aqui.")
                }
            } else if shown.isEmpty {
                ContentUnavailableView {
                    Label("Nenhum prompt encontrado", systemImage: "magnifyingglass")
                } description: {
                    Text("Nenhum prompt combina com a busca e a categoria escolhidas.")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 420), spacing: 12, alignment: .top)],
                              alignment: .leading, spacing: 12) {
                        ForEach(shown) { item in
                            PromptCardView(item: item,
                                           onCopy: { start(item) },
                                           onOpen: { nav.open(item.path) },
                                           onToggleFavorite: { toggleFavorite(item) })
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private func filterBar(categories: [String], category: String?, shown: Int, total: Int) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Buscar nos prompts", text: $nav.promptSearch)
                    .textFieldStyle(.plain)
                if !nav.promptSearch.isEmpty {
                    Button { nav.promptSearch = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Limpar a busca")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            .frame(maxWidth: 320)
            Picker("Categoria", selection: Binding(get: { category }, set: { nav.promptCategory = $0 })) {
                Text("Todas as categorias").tag(String?.none)
                if !categories.isEmpty { Divider() }
                ForEach(categories, id: \.self) { Text($0).tag(Optional($0)) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .help("Filtrar pela category")
            Spacer()
            Text(shown == total ? count(total) : "\(shown) de \(count(total))")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .cortexStrip()
    }

    private func count(_ n: Int) -> String { n == 1 ? "1 prompt" : "\(n) prompts" }

    // MARK: Ações

    /// Sem variáveis, copia direto; com variáveis, abre o formulário.
    private func start(_ item: PromptItem) {
        guard let block = item.block else { return }
        if block.variables.isEmpty {
            copy(block.text, from: item)
        } else {
            filling = item
        }
    }

    private func copy(_ text: String, from item: PromptItem, emptyFields: Int = 0) {
        PromptLibrary.copy(text)
        var message = "Prompt copiado: \(text.count.formatted()) caracteres"
        if emptyFields > 0 { message += " · " + PromptFillSheet.emptyLabel(emptyFields) }
        if item.block?.isUnclosed == true { message += " · bloco sem fechamento" }
        toast = Toast(message: message)
        Self.log.info("Prompt copiado (\(text.count, privacy: .public) caracteres, \(emptyFields, privacy: .public) campos vazios)")
    }

    private func toggleFavorite(_ item: PromptItem) {
        do {
            try vault.setFavorite(item.path, to: !item.isFavorite)
        } catch {
            actionError = error.localizedDescription
        }
    }
}

/// Um card da galeria.
struct PromptCardView: View {
    let item: PromptItem
    let onCopy: () -> Void
    let onOpen: () -> Void
    let onToggleFavorite: () -> Void

    var body: some View {
        let variables = item.block?.variables.count ?? 0
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.title)
                    .font(.headline)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onToggleFavorite) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(item.isFavorite ? SidebarTint.favorite : Color.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(item.isFavorite ? "Desmarcar favorito" : "Marcar como favorito")
                .help(item.isFavorite ? "Desmarcar favorito (grava favorito: false na nota)"
                                      : "Marcar como favorito (grava favorito: true na nota)")
            }
            if item.category != nil || (item.status ?? "active") != "active" {
                HStack(spacing: 4) {
                    if let category = item.category { chip(category, color: .accentColor) }
                    if let status = item.status, status != "active" { chip(status, color: .gray) }
                }
            }
            if let useCase = item.useCase {
                Text(useCase)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            if case .failure(let problem) = item.prompt {
                Label(problem.message, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if item.block?.isUnclosed == true {
                Label("O bloco do prompt não tem cerca de fechamento: a cópia vai até o fim da nota.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 8) {
                Button(action: onCopy) {
                    Label(variables == 0 ? "Copiar" : "Copiar…", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .disabled(item.block == nil)
                .help(variables == 0 ? "Copia o prompt para a área de transferência"
                                     : "Preencha as variáveis e copie o prompt")
                Button(action: onOpen) { Label("Abrir nota", systemImage: "doc.text") }
                    .help(item.path)
                Spacer(minLength: 0)
                if variables > 0 {
                    Text(variables == 1 ? "1 variável" : "\(variables) variáveis")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)))
    }

    private func chip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
    }
}

/// O formulário das variáveis: um campo por `{{NOME}}`, na ordem em que aparecem no prompt.
struct PromptFillSheet: View {
    let item: PromptItem
    let block: PromptBlock
    /// O texto preenchido e quantos campos ficaram vazios.
    let onCopy: (String, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var showPreview = false
    @FocusState private var focused: String?

    /// Só os campos com texto: os vazios ficam como `{{NOME}}` no texto copiado.
    private var filledValues: [String: String] {
        values.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var empty: [String] {
        let filled = filledValues
        return block.variables.map(\.name).filter { filled[$0] == nil }
    }

    static func emptyLabel(_ count: Int) -> String {
        count == 1 ? "1 campo vazio" : "\(count) campos vazios"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.title3.weight(.semibold))
                Text("Preencha as variáveis para copiar o prompt.").foregroundStyle(.secondary)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(block.variables) { variable in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(variable.name)
                                .font(.system(.body, design: .monospaced).weight(.medium))
                            if let description = variable.description {
                                Text(Self.inlineMarkdown(description))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            TextField(variable.name, text: binding(variable.name), axis: .vertical)
                                .lineLimit(1...8)
                                .textFieldStyle(.roundedBorder)
                                .focused($focused, equals: variable.name)
                                .accessibilityLabel(variable.name)
                        }
                    }
                    DisclosureGroup("Prévia do prompt", isExpanded: $showPreview) {
                        Text(block.filled(filledValues))
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(20)
            }
            Divider()
            HStack(spacing: 10) {
                let empty = self.empty
                if !empty.isEmpty {
                    Label(Self.emptyLabel(empty.count) + ": "
                          + empty.map { "{{\($0)}}" }.joined(separator: ", ")
                          + (empty.count == 1 ? " fica" : " ficam") + " no texto copiado.",
                          systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Copiar") {
                    onCopy(block.filled(filledValues), empty.count)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 540)
        .frame(minHeight: 280, idealHeight: 460, maxHeight: 720)
        .onAppear { focused = block.variables.first?.name }
    }

    private func binding(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }

    static func inlineMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
