import SwiftUI

/// Painel de propriedades: o YAML da nota como formulário (seção 🧾 da especificação).
/// Cada mudança troca só as linhas daquela chave (regra 4); os avisos de contrato nunca impedem salvar (regra 11).
struct PropertiesSection: View {
    @Environment(VaultModel.self) private var vault
    let nav: Navigator
    let workspace: NoteWorkspace

    var body: some View {
        if let path = nav.current?.path, VaultItemKind(path: path) == .note {
            Section {
                if let document = workspace.document, document.path == path {
                    content(document)
                } else {
                    ProgressView().controlSize(.small)
                }
            } header: {
                Text("Propriedades")
            }
        }
    }

    @ViewBuilder
    private func content(_ document: NoteDocument) -> some View {
        if let frontmatter = document.frontmatter {
            let warnings = VaultContract.warnings(for: frontmatter, path: document.path)
            ForEach(warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            let type = frontmatter.text("type")
            ForEach(Array(frontmatter.entries.enumerated()), id: \.offset) { _, entry in
                PropertyRow(entry: entry, type: type, path: document.path, isEditable: document.isEditable) { value in
                    document.setProperty(entry.key, to: value)
                }
            }
            if frontmatter.entries.isEmpty {
                Text("O frontmatter está vazio.").foregroundStyle(.secondary)
            }
        } else {
            AddPropertiesView(document: document)
        }
        if let reason = document.readOnlyReason {
            Label(reason, systemImage: "lock")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Uma propriedade: menu para valores fechados, data, interruptor, etiquetas ou texto.
private struct PropertyRow: View {
    let entry: FrontmatterEntry
    let type: String?
    let path: String
    let isEditable: Bool
    let onChange: (FrontmatterValue) -> Void

    private static let dateKeys: Set<String> = ["created", "updated", "due", "completed", "data", "date",
                                                "inicio", "conclusao", "deadline", "start", "end"]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.key)
                .font(.caption)
                .foregroundStyle(.secondary)
            editor
                .disabled(!isEditable)
        }
        .padding(.vertical, 2)
    }

    private var text: String {
        if case .text(let value) = entry.value { return value }
        return ""
    }

    @ViewBuilder
    private var editor: some View {
        let allowed = VaultContract.allowedValues(key: entry.key, type: type, path: path)
        switch entry.value {
        case .complex(let raw):
            VStack(alignment: .leading, spacing: 2) {
                Text(raw.components(separatedBy: "\n").dropFirst().joined(separator: "\n").isEmpty
                     ? raw : raw.components(separatedBy: "\n").dropFirst().joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .lineLimit(6)
                Text("Formato complexo: preservado, editável no Obsidian.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        case .list(let items):
            ChipsEditor(items: items, isTags: entry.key == "tags") { onChange(.list($0)) }
        case .empty, .text:
            if let allowed {
                ClosedValuePicker(current: text, allowed: allowed, onChange: onChange)
            } else if text == "true" || text == "false" {
                Toggle("", isOn: Binding(get: { text == "true" }, set: { onChange(.text($0 ? "true" : "false")) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            } else if VaultDate.parse(text) != nil || (text.isEmpty && Self.dateKeys.contains(entry.key)) {
                DateValueField(text: text, onChange: onChange)
            } else if text.isEmpty && entry.key == "tags" {
                ChipsEditor(items: [], isTags: true) { onChange(.list($0)) }
            } else {
                CommitTextField(value: text) { onChange($0.isEmpty ? .empty : .text($0)) }
            }
        }
    }
}

private struct ClosedValuePicker: View {
    let current: String
    let allowed: [String]
    let onChange: (FrontmatterValue) -> Void

    var body: some View {
        Picker("", selection: Binding(get: { current }, set: { onChange($0.isEmpty ? .empty : .text($0)) })) {
            Text("—").tag("")
            ForEach(allowed, id: \.self) { Text($0).tag($0) }
            if !current.isEmpty && !allowed.contains(current) {
                Text("\(current) (fora da lista)").tag(current)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
    }
}

private struct DateValueField: View {
    let text: String
    let onChange: (FrontmatterValue) -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let date = VaultDate.parse(text) {
                DatePicker("", selection: Binding(get: { date }, set: { onChange(.text(VaultDate.string($0))) }),
                           displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                Button { onChange(.empty) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.tertiary)
                    .help("Limpar a data")
            } else {
                Button("Definir como hoje") { onChange(.text(VaultDate.string())) }
                    .controlSize(.small)
            }
        }
    }
}

/// Texto que só grava ao confirmar (Enter) ou ao sair do campo.
private struct CommitTextField: View {
    let value: String
    let onCommit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("vazio", text: $text, axis: .vertical)
            .lineLimit(1...4)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { text = value }
            .onSubmit(commit)
            .onChange(of: focused) { if !focused { commit() } }
    }

    private func commit() {
        if text != value { onCommit(text) }
    }
}

/// Listas como etiquetas: remover com ×, acrescentar digitando.
private struct ChipsEditor: View {
    let items: [String]
    let isTags: Bool
    let onChange: ([String]) -> Void
    @State private var newItem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !items.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        HStack(spacing: 2) {
                            Text(isTags ? "#" + item : item).lineLimit(1)
                            Button {
                                var updated = items
                                updated.remove(at: index)
                                onChange(updated)
                            } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.borderless)
                            .help("Remover")
                        }
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                    }
                }
            }
            TextField(isTags ? "Adicionar tag" : "Adicionar item", text: $newItem)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .onSubmit {
                    var item = newItem.trimmingCharacters(in: .whitespaces)
                    if isTags { item = String(item.drop { $0 == "#" }) }
                    newItem = ""
                    guard !item.isEmpty, !items.contains(item) else { return }
                    onChange(items + [item])
                }
        }
    }
}

/// "Adicionar propriedades": sugere o `type` pela pasta e usa o frontmatter do template do tipo.
private struct AddPropertiesView: View {
    @Environment(VaultModel.self) private var vault
    let document: NoteDocument
    @State private var type = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Esta nota não tem propriedades.")
                .foregroundStyle(.secondary)
            Picker("Tipo", selection: $type) {
                Text("Escolha…").tag("")
                ForEach(VaultContract.types, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()
            Button("Adicionar propriedades") {
                let templates = TemplateLibrary.load(vaultURL: vault.vaultURL, paths: vault.files.map(\.path))
                document.addFrontmatter(TemplateLibrary.frontmatter(type: type, notePath: document.path,
                                                                    templates: templates))
            }
            .disabled(type.isEmpty || !document.isEditable)
            Text("Usa o frontmatter do template do tipo. Os campos obrigatórios ficam vazios para você escolher.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .onAppear { type = VaultContract.suggestedType(for: document.path) ?? "" }
    }
}

/// Etiquetas lado a lado, quebrando a linha quando falta espaço.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
