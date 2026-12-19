import AppKit
import SwiftUI

@main
struct CortexOSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var app

    /// Nos testes automáticos o app só hospeda os testes: não indexa, não vigia nada e não registra atalho.
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        WindowGroup("Cortex OS", id: "principal") {
            if Self.isRunningTests {
                Text("Rodando testes…").frame(width: 300, height: 120)
            } else {
                ContentView()
                    .environment(app.vault)
                    .environment(app.capture)
                    .frame(minWidth: 900, minHeight: 560)
            }
        }
        .commands {
            SidebarCommands()
            CortexCommands(capture: app.capture)
        }
        Settings {
            CaptureSettingsView()
                .environment(app.capture)
        }
        // Captura rápida (seção 4): o ícone fica na barra de menus mesmo com a janela principal fechada.
        MenuBarExtra("Cortex OS", systemImage: "brain", isInserted: .constant(!Self.isRunningTests)) {
            CaptureMenu()
                .environment(app.capture)
        }
    }
}

/// Dono do estado do app inteiro: o vault e a captura rápida vivem com ou sem janela aberta.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Regra 12: o app de verdade guarda o histórico em ~/Library/Application Support/CortexOS/historico/.
    let vault = VaultModel(history: .standard)
    private(set) lazy var capture = QuickCaptureController(vault: vault)

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !CortexOSApp.isRunningTests else { return }
        capture.start()
        Task { await vault.start() }
    }

    /// Fechar a janela principal não encerra o app: ele continua na barra de menus.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
