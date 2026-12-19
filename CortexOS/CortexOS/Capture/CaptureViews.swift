import AppKit
import SwiftUI

/// Menu do ícone na barra de menus.
struct CaptureMenu: View {
    @Environment(QuickCaptureController.self) private var capture
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Captura rápida") { capture.showPanel() }
        if let problem = capture.shortProblem {
            Text("Atalho desligado: " + problem)
            Button("Escolher outro atalho…") { showSettings() }
        } else if capture.status == .active {
            Text("Atalho: " + capture.shortcut.display)
        }
        Divider()
        Button("Abrir Cortex OS") { openMainWindow() }
        Button("Ajustes…") { showSettings() }
        Divider()
        Button("Encerrar Cortex OS") { NSApp.terminate(nil) }
    }

    private func showSettings() {
        NSApp.activate()
        openSettings()
    }

    /// Traz a janela principal que já existe; sem nenhuma, abre uma.
    private func openMainWindow() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: Self.isMainWindow) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "principal")
        }
    }

    static func isMainWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix("principal") == true && (window.isVisible || window.isMiniaturized)
    }
}

/// Ajustes (⌘,): o atalho global da captura.
struct CaptureSettingsView: View {
    @Environment(QuickCaptureController.self) private var capture

    var body: some View {
        Form {
            Section("Captura rápida") {
                LabeledContent("Atalho global") {
                    HStack(spacing: 8) {
                        Text(capture.isRecording ? "Aperte o atalho…" : capture.shortcut.display)
                            .font(.body.monospaced())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                            .accessibilityLabel("Atalho atual")
                        if capture.isRecording {
                            Button("Cancelar") { capture.cancelRecording() }
                        } else {
                            Button("Gravar novo atalho") { capture.startRecording() }
                        }
                        Button("Restaurar padrão") { capture.restoreDefault() }
                            .disabled(capture.shortcut == .standard && !capture.isRecording)
                            .help("Volta para " + CaptureShortcut.standard.display)
                    }
                }
                if let message = capture.recorderMessage {
                    Text(message)
                        .foregroundStyle(.secondary)
                }
                Label {
                    Text(capture.statusMessage)
                } icon: {
                    Image(systemName: capture.hasProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(capture.hasProblem ? .orange : .green)
                }
                if capture.hasProblem && !capture.isRecording {
                    Button("Tentar de novo") { capture.retry() }
                }
                Text("Abre uma janelinha em qualquer app, mesmo com a janela do Cortex OS fechada. "
                     + "Enter grava o texto como item no fim de \(QuickCapture.inboxPath), ⇧Enter quebra a linha e Esc fecha.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("O app confere os atalhos do macOS e os de apps que registram atalhos do jeito comum. "
                     + "Apps que leem o teclado inteiro (de automação ou de remapear teclas, por exemplo) não são "
                     + "detectados: se o atalho não abrir a captura, escolha outro.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { capture.retry() }
        .onDisappear { capture.cancelRecording() }
    }
}

/// Aviso na janela principal quando o atalho global não pôde ser ligado.
struct CaptureShortcutBanner: View {
    @Environment(QuickCaptureController.self) private var capture: QuickCaptureController?
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let capture, let problem = capture.shortProblem, !capture.bannerDismissed {
            HStack(spacing: 8) {
                Image(systemName: "keyboard").foregroundStyle(.orange)
                Text("Captura rápida: \(problem), então o atalho global está desligado.")
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Escolher atalho…") { openSettings() }
                Button { capture.bannerDismissed = true } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Agora não")
            }
            .cortexBanner()
        }
    }
}
