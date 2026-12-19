import SwiftUI

/// Nova nota (regra 6): nome, tipo/template de `3. Recursos/Templates/` e pasta de destino.
struct NewNoteSheet: View {
    @Environment(VaultModel.self) private var vault
    @Environment(\.dismiss) private var dismiss
    let initialFolder: String
    let onCreated: (String) -> Void

    @State private var title = ""
    @State private var folder = ""
    @State private var templatePath = ""
    @State private var templates: [NoteTemplate] = []
    @State private var createError: String?
    @FocusState private var titleFocused: Bool

    private static let noTemplate = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nova nota").font(.title2.bold())
            Form {
                TextField("Nome", text: $title, prompt: Text("Nome do arquivo, sem .md"))
                    .focused($titleFocused)
                    .onSubmit(create)
                Picker("Tipo e template", selection: $templatePath) {
                    Text("Nota vazia (sem template)").tag(Self.noTemplate)
                    ForEach(groups, id: \.type) { group in
                        Section(group.type) {
                            ForEach(group.templates) { template in
                                Text(template.name).tag(template.path)
                            }
                        }
                    }
                }
                Picker("Pasta", selection: $folder) {
                    ForEach(folders, id: \.self) { folder in
                        Text(folder.isEmpty ? "(raiz do vault)" : folder).tag(folder)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 170)

            if let message = validationMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .font(.callout)
            } else if let warning = sameNameWarning {
                Label(warning, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            HStack {
                Text(previewPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Criar", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(pathResult == nil || validationMessage != nil)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            templates = vault.templates()
            folder = folders.contains(initialFolder) ? initialFolder : (folders.contains("0. Inbox") ? "0. Inbox" : "")
            templatePath = suggestedTemplate(for: folder)?.path ?? Self.noTemplate
            titleFocused = true
        }
        .onChange(of: title) { createError = nil }
        .onChange(of: folder) { _, newFolder in
            createError = nil
            if let suggested = suggestedTemplate(for: newFolder) { templatePath = suggested.path }
        }
    }

    // MARK: Dados

    private var folders: [String] { vault.writableFolders }

    private var groups: [(type: String, templates: [NoteTemplate])] {
        Dictionary(grouping: templates, by: { $0.type ?? "sem type" })
            .map { ($0.key, $0.value) }
            .sorted { $0.type.localizedStandardCompare($1.type) == .orderedAscending }
    }

    private var selectedTemplate: NoteTemplate? { templates.first { $0.path == templatePath } }

    private func suggestedTemplate(for folder: String) -> NoteTemplate? {
        guard let type = VaultContract.suggestedType(for: folder + "/x.md") else { return nil }
        return TemplateLibrary.template(for: type, in: templates)
    }

    private var pathResult: Result<String, Error>? {
        title.trimmingCharacters(in: .whitespaces).isEmpty ? nil : vault.newNotePath(title: title, folder: folder)
    }

    private var validationMessage: String? {
        if let createError { return createError }
        guard case .failure(let error)? = pathResult else { return nil }
        return error.localizedDescription
    }

    private var previewPath: String {
        if case .success(let path)? = pathResult { return path }
        return folder.isEmpty ? "(raiz do vault)" : folder + "/"
    }

    /// Mesmo nome em outra pasta: permitido, mas os [[links]] pelo nome ficam ambíguos.
    private var sameNameWarning: String? {
        guard case .success(let path)? = pathResult else { return nil }
        let name = VaultPath.name(path).lowercased()
        guard let other = vault.files.first(where: { VaultPath.name($0.path).lowercased() == name }) else { return nil }
        return "Já existe uma nota com este nome em \(VaultPath.folder(other.path).isEmpty ? "(raiz)" : VaultPath.folder(other.path)): os [[links]] para ela podem ficar ambíguos."
    }

    private func create() {
        createError = nil
        guard pathResult != nil, validationMessage == nil else { return }
        do {
            let path = try vault.createNote(title: title, folder: folder, template: selectedTemplate)
            dismiss()
            onCreated(path)
        } catch {
            createError = error.localizedDescription
        }
    }
}
