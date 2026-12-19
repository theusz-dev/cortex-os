import AppKit
import Carbon.HIToolbox

/// Onde o app guarda ajustes pequenos: o `UserDefaults` no app, um dicionário nos testes (assim os testes
/// não deixam arquivos em ~/Library/Preferences).
nonisolated protocol SettingsStore: AnyObject {
    func object(forKey defaultName: String) -> Any?
    func data(forKey defaultName: String) -> Data?
    func stringArray(forKey defaultName: String) -> [String]?
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
}

extension UserDefaults: SettingsStore {}

/// O atalho global da captura rápida: código da tecla e modificadores no formato do Carbon
/// (`RegisterEventHotKey`), mais o nome da tecla para mostrar.
nonisolated struct CaptureShortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32
    var key: String

    /// Padrão da especificação: ⌃⌥⌘Espaço (⌃⌥Espaço já é do macOS).
    static let standard = CaptureShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey | cmdKey),
                                          key: "Espaço")

    /// Os quatro modificadores que contam (o fn das setas e teclas F vem junto sozinho).
    static let modifierMask = UInt32(cmdKey | shiftKey | optionKey | controlKey)

    /// Na ordem que o macOS mostra: ⌃⌥⇧⌘.
    var display: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + key
    }

    /// Precisa de ⌘, ⌃ ou ⌥: só ⇧ (ou nada) atrapalharia a digitação em todos os apps.
    var hasRequiredModifier: Bool { modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 }

    // MARK: Gravar a partir de uma tecla

    /// O atalho de uma tecla apertada no gravador dos Ajustes.
    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let code = UInt32(event.keyCode)
        let flags = event.modifierFlags
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        let name = Self.specialKeys[Int(code)]
            ?? event.charactersIgnoringModifiers.map { $0.uppercased() }.flatMap { $0.isEmpty ? nil : $0 }
        guard let name else { return nil }
        self.init(keyCode: code, modifiers: modifiers, key: name)
    }

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    static let specialKeys: [Int: String] = [
        kVK_Space: "Espaço", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑",
        kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]

    // MARK: Atalhos do macOS

    /// Um atalho do macOS (Ajustes do Sistema › Teclado › Atalhos de Teclado).
    struct SystemHotKey: Equatable, Sendable {
        var keyCode: UInt32
        var modifiers: UInt32
        var isEnabled: Bool
    }

    /// O atalho já é um atalho ativo do macOS? O macOS fica com ele antes de qualquer app.
    func conflicts(with system: [SystemHotKey]) -> Bool {
        system.contains {
            $0.isEnabled && $0.keyCode == keyCode && $0.modifiers & Self.modifierMask == modifiers & Self.modifierMask
        }
    }

    /// Os atalhos do macOS, lidos sem pedir permissão nenhuma.
    static func systemHotKeys() -> [SystemHotKey] {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let list = array?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let code = item[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = item[kHISymbolicHotKeyModifiers as String] as? Int,
                  code >= 0, modifiers >= 0 else { return nil }
            return SystemHotKey(keyCode: UInt32(code), modifiers: UInt32(modifiers),
                                isEnabled: item[kHISymbolicHotKeyEnabled as String] as? Bool ?? false)
        }
    }

    // MARK: Ajustes

    static let defaultsKey = "capturaRapida.atalho"

    static func load(from defaults: SettingsStore) -> CaptureShortcut {
        guard let data = defaults.data(forKey: defaultsKey),
              let shortcut = try? JSONDecoder().decode(CaptureShortcut.self, from: data) else { return .standard }
        return shortcut
    }

    func save(to defaults: SettingsStore) {
        if self == .standard {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
