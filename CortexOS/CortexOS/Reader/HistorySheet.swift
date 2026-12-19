import AppKit
import SwiftUI

extension WriteAction {
    /// A versão guardada é o que a nota era antes desta ação.
    var historyLabel: String {
        switch self {
        case .edit: "antes de uma edição"
        case .properties: "antes de mudar as propriedades"
        case .kanban: "antes de mover o card no kanban"
        case .favorite: "antes de mudar o favorito"
        case .capture: "antes de uma captura rápida"
        case .trash: "antes de ir para a lixeira"
        case .restore: "antes de restaurar outra versão"
        case .keepMine: "antes de “Manter a minha” num conflito"
        }
    }
}

/// Regra 12: as versões anteriores da nota, com a prévia do texto, "Restaurar" e "Mostrar no Finder".
struct HistorySheet: View {
    @Environment(VaultModel.self) private var vault
    @Environment(\.dismiss) private var dismiss
    let path: String

    @State private var versions: [HistoryVersion] = []
    @State private var loaded = false
    @State private var selection: HistoryVersion.ID?
    @State private var preview = ""
    @State private var confirmRestore = false
    @State private var error: String?

    private var selected: HistoryVersion? { versions.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Histórico de “\(VaultPath.displayName(path))”").font(.headline)
                Text("Antes de cada gravação do app, a versão anterior fica guardada neste Mac por 30 dias.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            content
            Divider()
            HStack {
                Button("Mostrar no Finder") { showInFinder() }
                    .help("Abre a pasta do histórico desta nota no Finder")
                Spacer()
                Button("Fechar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Restaurar esta versão…") { confirmRestore = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
            }
            .padding(12)
        }
        .frame(width: 780, height: 500)
        .task {
            versions = await vault.historyVersions(of: path)
            selection = versions.first?.id
            loaded = true
        }
        .onChange(of: selection, initial: true) { loadPreview() }
        .confirmationDialog(restoreTitle, isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Restaurar") { restore() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A nota volta a ficar como estava. A versão de agora vai antes para o histórico, então dá para desfazer daqui mesmo.")
        }
        .alert("Não foi possível restaurar", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if !loaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if versions.isEmpty {
            ContentUnavailableView {
                Label("Nenhuma versão guardada", systemImage: "clock.arrow.circlepath")
            } description: {
                Text("A primeira gravação do app nesta nota guarda a versão de antes aqui.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                List(versions, selection: $selection) { version in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(version.date.formatted(date: .abbreviated, time: .standard))
                        Text(label(for: version))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
                .frame(width: 270)
                .accessibilityLabel("Versões")
                Divider()
                ScrollView {
                    Text(preview)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(12)
                }
                .accessibilityLabel("Texto da versão")
            }
        }
    }

    private func label(for version: HistoryVersion) -> String {
        let action = WriteAction(rawValue: version.action)?.historyLabel ?? version.action
        return "\(action) · \(version.size.formatted(.byteCount(style: .file)))"
    }

    private var restoreTitle: String {
        guard let selected else { return "Restaurar a versão?" }
        return "Restaurar a versão de \(selected.date.formatted(date: .abbreviated, time: .standard))?"
    }

    private func loadPreview() {
        guard let selected, let data = FileManager.default.contents(atPath: selected.url.path) else {
            preview = ""
            return
        }
        preview = String(decoding: data, as: UTF8.self)
    }

    private func restore() {
        guard let selected else { return }
        do {
            try vault.restore(selected, of: path)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func showInFinder() {
        if let selected {
            NSWorkspace.shared.activateFileViewerSelecting([selected.url])
        } else if let folder = vault.historyFolder(for: path) {
            // Sem versões ainda: a pasta mais próxima que existe.
            var url = folder
            while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
                url.deleteLastPathComponent()
            }
            NSWorkspace.shared.open(url)
        }
    }
}
