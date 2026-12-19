import AppKit
import Carbon.HIToolbox
import Observation
import os

/// A captura rápida do app inteiro: o atalho global, a janelinha e a gravação no Inbox.
/// Vive enquanto o app vive, com ou sem janela principal aberta.
@MainActor @Observable
final class QuickCaptureController {
    enum Status: Equatable {
        case off
        case active
        /// O atalho já é um atalho do macOS: o app não o registra.
        case systemConflict
        /// Outro app já registrou o atalho.
        case inUse
        case failed(String)
    }

    private(set) var shortcut: CaptureShortcut
    private(set) var status: Status = .off
    private(set) var isRecording = false
    /// Mensagem do gravador de atalho nos Ajustes.
    private(set) var recorderMessage: String?
    /// "Agora não" no aviso da janela principal (volta na próxima execução).
    var bannerDismissed = false

    @ObservationIgnored let vault: VaultModel
    @ObservationIgnored private let defaults: SettingsStore
    @ObservationIgnored private var hotKey: GlobalHotKey?
    @ObservationIgnored private var panel: CapturePanelController?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored var systemHotKeys: () -> [CaptureShortcut.SystemHotKey] = CaptureShortcut.systemHotKeys
    private static let log = Logger(subsystem: "local.cortexos.CortexOS", category: "captura")

    init(vault: VaultModel, defaults: SettingsStore = UserDefaults.standard) {
        self.vault = vault
        self.defaults = defaults
        shortcut = CaptureShortcut.load(from: defaults)
    }

    /// Registra o atalho salvo (ou o padrão).
    func start() {
        if hotKey == nil { hotKey = GlobalHotKey { [weak self] in self?.togglePanel() } }
        status = register(shortcut)
    }

    /// O atalho global não está funcionando por causa de um conflito ou erro.
    var hasProblem: Bool {
        switch status {
        case .off, .active: false
        case .systemConflict, .inUse, .failed: true
        }
    }

    /// Versão curta para o aviso da janela principal e o menu.
    var shortProblem: String? {
        switch status {
        case .off, .active: nil
        case .systemConflict: "\(shortcut.display) já é um atalho do macOS"
        case .inUse: "\(shortcut.display) já é usado por outro app"
        case .failed: "não deu para registrar \(shortcut.display)"
        }
    }

    var statusMessage: String {
        switch status {
        case .off: "O atalho global está desligado."
        case .active: "Ativo: \(shortcut.display) abre a captura em qualquer app."
        case .systemConflict:
            "\(shortcut.display) já é um atalho do macOS (Ajustes do Sistema › Teclado › Atalhos de Teclado). "
                + "O app não o usa: escolha outro atalho aqui ou desligue o do macOS e tente de novo."
        case .inUse: "\(shortcut.display) já é usado por outro app. Escolha outro atalho."
        case .failed(let reason): "Não deu para registrar \(shortcut.display): \(reason)."
        }
    }

    // MARK: Janelinha

    func showPanel() {
        panelController.show()
    }

    func togglePanel() {
        panelController.toggle()
    }

    private var panelController: CapturePanelController {
        if let panel { return panel }
        let panel = CapturePanelController { [weak self] text in
            guard let self else { return }
            try self.vault.capture(text)
        }
        self.panel = panel
        return panel
    }

    // MARK: Trocar o atalho

    /// Grava o próximo atalho apertado. Enquanto grava, o atalho atual fica desligado (senão ele
    /// abriria a captura em vez de ser gravado).
    func startRecording() {
        guard !isRecording else { return }
        hotKey?.unregister()
        isRecording = true
        recorderMessage = "Aperte o novo atalho (esc cancela)."
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            self.record(event)
            return nil
        }
    }

    func cancelRecording() {
        guard isRecording else { return }
        stopRecording()
        recorderMessage = nil
        status = register(shortcut)
    }

    func restoreDefault() {
        if isRecording { stopRecording() }
        recorderMessage = nil
        shortcut = .standard
        shortcut.save(to: defaults)
        status = register(shortcut)
    }

    /// De novo (o usuário pode ter desligado o atalho do macOS).
    func retry() {
        guard !isRecording else { return }
        status = register(shortcut)
    }

    private func record(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if Int(event.keyCode) == kVK_Escape && flags.isDisjoint(with: [.command, .control, .option, .shift]) {
            return cancelRecording()
        }
        guard let candidate = CaptureShortcut(event: event) else { return }
        if let problem = problem(registering: candidate) {
            recorderMessage = problem
            return
        }
        stopRecording()
        shortcut = candidate
        shortcut.save(to: defaults)
        status = .active
        recorderMessage = nil
        Self.log.info("Atalho da captura trocado")
    }

    /// Confere e registra um atalho novo; devolve o problema, se houver. Um atalho em uso não é salvo:
    /// o gravador continua esperando outro.
    private func problem(registering candidate: CaptureShortcut) -> String? {
        guard candidate.hasRequiredModifier else { return "Use ⌘, ⌃ ou ⌥ junto com a tecla." }
        if candidate.conflicts(with: systemHotKeys()) {
            return "\(candidate.display) já é um atalho do macOS. Escolha outro."
        }
        do throws(GlobalHotKey.RegistrationError) {
            try hotKey?.register(candidate)
            return nil
        } catch .inUse {
            return "\(candidate.display) já é usado por outro app. Escolha outro."
        } catch {
            return "Não deu para registrar \(candidate.display)."
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
    }

    private func register(_ shortcut: CaptureShortcut) -> Status {
        guard let hotKey else { return .off }
        hotKey.unregister()
        if shortcut.conflicts(with: systemHotKeys()) {
            Self.log.info("Atalho da captura já é um atalho do macOS: não registrado")
            return .systemConflict
        }
        do throws(GlobalHotKey.RegistrationError) {
            try hotKey.register(shortcut)
            return .active
        } catch {
            switch error {
            case .inUse: return .inUse
            case .failed(let code): return .failed("erro \(code)")
            }
        }
    }
}
