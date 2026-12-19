import Carbon.HIToolbox
import os

/// Atalho global pelo `RegisterEventHotKey` do Carbon: o macOS entrega só a combinação registrada ao app,
/// sem ver as outras teclas, então não pede permissão de Acessibilidade nem de Monitoramento de entrada.
@MainActor
final class GlobalHotKey {
    enum RegistrationError: Error, Equatable {
        /// Outro app já registrou a mesma combinação.
        case inUse
        case failed(OSStatus)
    }

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private let id: UInt32
    private nonisolated static let signature: OSType = 0x4378_4F53 // "CxOS"
    private static let log = Logger(subsystem: "local.cortexos.CortexOS", category: "captura")

    init(action: @escaping () -> Void) {
        self.action = action
        id = Self.nextID
        Self.nextID += 1
    }

    isolated deinit {
        unregister()
        if let handler { RemoveEventHandler(handler) }
    }

    var isRegistered: Bool { hotKey != nil }

    /// Registra a combinação. `kEventHotKeyExclusive`: se outro app já a tem, falha em vez de dividir.
    func register(_ shortcut: CaptureShortcut) throws(RegistrationError) {
        unregister()
        try installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        switch status {
        case noErr:
            hotKey = ref
            Self.actions[id] = action
        case OSStatus(eventHotKeyExistsErr):
            throw .inUse
        default:
            Self.log.error("RegisterEventHotKey falhou: \(status, privacy: .public)")
            throw .failed(status)
        }
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        Self.actions[id] = nil
    }

    private func installHandlerIfNeeded() throws(RegistrationError) {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == GlobalHotKey.signature else { return OSStatus(eventNotHandledErr) }
            // O Carbon entrega os eventos do app na thread principal.
            MainActor.assumeIsolated { GlobalHotKey.actions[hotKeyID.id]?() }
            return noErr
        }, 1, &type, nil, &handler)
        guard status == noErr else { throw .failed(status) }
    }
}
