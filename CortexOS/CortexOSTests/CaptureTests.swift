import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import CortexOS

/// O texto da janelinha virando item do Inbox (sem disco).
@Suite("Captura rápida: o item no Inbox")
struct QuickCaptureFormatTests {
    nonisolated static let items: [(String, String?)] = [
        ("ideia", "- ideia"),
        ("  ideia  \n\n", "- ideia"),
        ("linha 1\nlinha 2", "- linha 1\n  linha 2"),
        ("a\n\nb", "- a\n\n  b"),
        ("a  \nb\t", "- a\n  b"),
        ("a\r\nb\rc", "- a\n  b\n  c"),
        ("a\n  b", "- a\n    b"),
        ("[ ] tarefa", "- [ ] tarefa"),
        // Um `- ` que o usuário já digitou não se repete; só o da primeira linha, e só um.
        ("- ideia", "- ideia"),
        ("  -   ideia", "- ideia"),
        ("- [ ] tarefa", "- [ ] tarefa"),
        ("- - x", "- - x"),
        ("- a\n- b", "- a\n  - b"),
        ("-ideia", "- -ideia"),
        ("", nil),
        ("  \n\t\n ", nil),
    ]

    @Test("⇧Enter: as linhas extras entram recuadas no mesmo item", arguments: items)
    func item(_ text: String, _ expected: String?) {
        #expect(QuickCapture.item(from: text) == expected)
    }

    nonisolated static let appends: [(String, String, String)] = [
        ("# Inbox\n- x\n", "- a", "# Inbox\n- x\n- a\n"),
        ("# Inbox\n- x", "- a", "# Inbox\n- x\n- a"),
        ("", "- a", "- a\n"),
        ("- x\r\n", "- a\n  b", "- x\r\n- a\r\n  b\r\n"),
        ("- x\n", "- a\n  b", "- x\n- a\n  b\n"),
        // Linhas em branco do fim continuam no fim, inclusive as que só têm espaços.
        ("- x\n\n", "- a", "- x\n- a\n\n"),
        ("- x\n\n\n", "- a", "- x\n- a\n\n\n"),
        ("- x\n  \n\t", "- a", "- x\n- a\n  \n\t"),
        ("- x\r\n\r\n", "- a\n  b", "- x\r\n- a\r\n  b\r\n\r\n"),
        ("- x  \n\n", "- a", "- x  \n- a\n\n"),
        ("\n\n", "- a", "- a\n\n\n"),
        ("# Inbox\n\n- é\n\n", "- ç", "# Inbox\n\n- é\n- ç\n\n"),
    ]

    @Test("Enter: o item entra logo depois da última linha com texto, antes das linhas em branco do fim",
          arguments: appends)
    func appending(_ text: String, _ item: String, _ expected: String) {
        #expect(QuickCapture.appending(item, to: text) == expected)
    }
}

/// Gravação no Inbox pela camada de escrita, numa pasta temporária.
@Suite("Captura rápida: gravação no Inbox")
@MainActor
struct QuickCaptureWriteTests {
    final class FakeEditor: NoteBodyEditor {
        var text: String
        init(_ text: String) { self.text = text }
        func currentBody() -> String { text }
    }

    let root = TestSupport.temporaryDirectory()
    let inbox = "---\ntype: inbox\nstatus: active\n---\n# Inbox\n- primeiro\n"

    private func vault(_ text: String?) throws -> VaultWriter {
        try FileManager.default.createDirectory(at: root.appending(path: ".obsidian"), withIntermediateDirectories: true)
        if let text { try TestSupport.write(text, to: root.appending(path: QuickCapture.inboxPath)) }
        return try VaultWriter(vaultURL: root)
    }

    private func disk(_ path: String = QuickCapture.inboxPath) -> String? {
        FileManager.default.contents(atPath: root.appending(path: path).path).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test("Acrescenta o item no fim, sem mexer no resto")
    func appends() throws {
        let writer = try vault(inbox)
        try QuickCapture.capture("comprar café\nno sábado", writer: writer, openDocuments: [], today: "2026-12-18")
        #expect(disk() == inbox + "- comprar café\n  no sábado\n")
        try QuickCapture.capture("outra", writer: writer, openDocuments: [], today: "2026-12-18")
        #expect(disk() == inbox + "- comprar café\n  no sábado\n- outra\n")
    }

    @Test("Regra 5: `updated` muda só se a nota já o tem")
    func touchesUpdated() throws {
        let writer = try vault("---\ntype: inbox\nupdated: 2026-01-01 # data\n---\n- x")
        try QuickCapture.capture("y", writer: writer, openDocuments: [], today: "2026-12-18")
        #expect(disk() == "---\ntype: inbox\nupdated: 2026-12-18 # data\n---\n- x\n- y")
    }

    @Test("Sem Inbox.md, nada é criado e o erro diz por quê")
    func missingInbox() throws {
        let writer = try vault(nil)
        #expect(throws: CaptureError.missingInbox) {
            try QuickCapture.capture("x", writer: writer, openDocuments: [], today: "2026-12-18")
        }
        #expect(disk() == nil)
    }

    @Test("Texto vazio não grava nada")
    func emptyWritesNothing() throws {
        let writer = try vault(inbox)
        let before = writer.snapshot(QuickCapture.inboxPath)
        try QuickCapture.capture(" \n ", writer: writer, openDocuments: [], today: "2026-12-18")
        #expect(writer.snapshot(QuickCapture.inboxPath) == before)
    }

    @Test("Inbox aberto sem edição: grava e o editor recarrega com o item novo")
    func openWithoutEdits() async throws {
        let writer = try vault(inbox)
        let document = try await NoteDocument.open(QuickCapture.inboxPath, writer: writer)
        try QuickCapture.capture("novo", writer: writer, openDocuments: [document], today: "2026-12-18")
        #expect(disk() == inbox + "- novo\n")
        #expect(document.bodyForEditor == "# Inbox\n- primeiro\n- novo\n")
        #expect(document.conflict == nil && !document.hasUnsavedEdits)
    }

    @Test("Inbox aberto com edição pendente: a edição é gravada antes, e as duas ficam")
    func openWithPendingEdit() async throws {
        let writer = try vault(inbox)
        let document = try await NoteDocument.open(QuickCapture.inboxPath, writer: writer)
        let editor = FakeEditor(document.bodyForEditor)
        document.editor = editor
        editor.text = "# Inbox\n- primeiro editado\n"
        document.bodyDidChange()
        try QuickCapture.capture("novo", writer: writer, openDocuments: [document], today: "2026-12-18")
        #expect(disk() == "---\ntype: inbox\nstatus: active\n---\n# Inbox\n- primeiro editado\n- novo\n")
        #expect(document.conflict == nil)
        #expect(document.savedBody == "# Inbox\n- primeiro editado\n- novo\n")
    }

    @Test("Inbox aberto com edição e mudado por fora: conflito, a captura não grava")
    func openWithConflict() async throws {
        let writer = try vault(inbox)
        let document = try await NoteDocument.open(QuickCapture.inboxPath, writer: writer)
        let editor = FakeEditor(document.bodyForEditor)
        document.editor = editor
        editor.text = "# Inbox\n- editado no app\n"
        document.bodyDidChange()
        let outside = inbox + "- de fora\n"
        try TestSupport.write(outside, to: root.appending(path: QuickCapture.inboxPath))
        #expect(throws: CaptureError.self) {
            try QuickCapture.capture("novo", writer: writer, openDocuments: [document], today: "2026-12-18")
        }
        #expect(disk() == outside)
        #expect(document.conflict == .changedOnDisk)
        // Com o conflito ainda sem resposta, a próxima tentativa também não grava.
        #expect(throws: CaptureError.self) {
            try QuickCapture.capture("novo", writer: writer, openDocuments: [document], today: "2026-12-18")
        }
        #expect(disk() == outside)
    }

    @Test("Outra nota aberta não atrapalha")
    func otherDocument() async throws {
        let writer = try vault(inbox)
        try TestSupport.write("# Outra\n", to: root.appending(path: "Outra.md"))
        let other = try await NoteDocument.open("Outra.md", writer: writer)
        other.conflict = .changedOnDisk
        try QuickCapture.capture("novo", writer: writer, openDocuments: [other], today: "2026-12-18")
        #expect(disk() == inbox + "- novo\n")
    }
}

/// O atalho global: nome, conflitos com os atalhos do macOS e o que fica salvo.
@Suite("Captura rápida: atalho global")
@MainActor
struct CaptureShortcutTests {
    @Test func display() {
        #expect(CaptureShortcut.standard.display == "⌃⌥⌘Espaço")
        let all = CaptureShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | shiftKey | optionKey | controlKey),
                                  key: "K")
        #expect(all.display == "⌃⌥⇧⌘K")
        #expect(!CaptureShortcut(keyCode: 40, modifiers: UInt32(shiftKey), key: "K").hasRequiredModifier)
        #expect(all.hasRequiredModifier)
    }

    @Test("Conflito só com atalho do macOS ligado, com os mesmos modificadores (o fn não conta)")
    func conflicts() {
        let space = UInt32(kVK_Space)
        let controlOption = CaptureShortcut(keyCode: space, modifiers: UInt32(controlKey | optionKey), key: "Espaço")
        #expect(controlOption.conflicts(with: [.init(keyCode: space, modifiers: 6144, isEnabled: true)]))
        #expect(!controlOption.conflicts(with: [.init(keyCode: space, modifiers: 6144, isEnabled: false)]))
        #expect(!controlOption.conflicts(with: [.init(keyCode: space, modifiers: 4096, isEnabled: true)]))
        // O padrão (⌃⌥⌘Espaço) não é o atalho do macOS ⌃⌥Espaço.
        #expect(!CaptureShortcut.standard.conflicts(with: [.init(keyCode: space, modifiers: 6144, isEnabled: true)]))
        let left = CaptureShortcut(keyCode: UInt32(kVK_LeftArrow), modifiers: UInt32(controlKey), key: "←")
        #expect(left.conflicts(with: [.init(keyCode: UInt32(kVK_LeftArrow), modifiers: 0x21000, isEnabled: true)]))
        // Os atalhos deste Mac são lidos sem permissão nenhuma.
        #expect(!CaptureShortcut.systemHotKeys().isEmpty)
    }

    @Test("A tecla apertada no gravador vira o atalho")
    func fromEvent() throws {
        func event(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                          windowNumber: 0, context: nil, characters: characters,
                                          charactersIgnoringModifiers: characters, isARepeat: false,
                                          keyCode: UInt16(code)))
        }
        #expect(CaptureShortcut(event: try event(kVK_Space, " ", [.control, .option, .command])) == .standard)
        let k = try #require(CaptureShortcut(event: try event(kVK_ANSI_K, "k", [.command, .shift])))
        #expect(k.display == "⇧⌘K")
    }

    @Test("Fica salvo nos ajustes; o padrão não ocupa espaço")
    func storage() throws {
        let defaults = MemorySettings()
        #expect(CaptureShortcut.load(from: defaults) == .standard)
        let custom = CaptureShortcut(keyCode: UInt32(kVK_ANSI_I), modifiers: UInt32(controlKey | cmdKey), key: "I")
        custom.save(to: defaults)
        #expect(CaptureShortcut.load(from: defaults) == custom)
        CaptureShortcut.standard.save(to: defaults)
        #expect(defaults.object(forKey: CaptureShortcut.defaultsKey) == nil)
    }

    @Test("Atalho que o macOS já usa: o app avisa e não o registra")
    func controllerConflict() throws {
        let defaults = MemorySettings()
        CaptureShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), key: "Espaço")
            .save(to: defaults)
        let capture = QuickCaptureController(vault: VaultModel(vaultURL: TestSupport.temporaryDirectory()), defaults: defaults)
        capture.systemHotKeys = { [.init(keyCode: UInt32(kVK_Space), modifiers: 6144, isEnabled: true)] }
        capture.start()
        #expect(capture.status == .systemConflict)
        #expect(capture.hasProblem)
        #expect(capture.shortProblem == "⌃⌥Espaço já é um atalho do macOS")
    }

    @Test("Atalho livre: registrado pelo Carbon, sem permissão")
    func controllerRegisters() throws {
        let defaults = MemorySettings()
        // Uma combinação que ninguém usa, para o teste não tirar o atalho de ninguém.
        CaptureShortcut(keyCode: UInt32(kVK_F19), modifiers: UInt32(cmdKey | shiftKey | optionKey | controlKey), key: "F19")
            .save(to: defaults)
        let capture = QuickCaptureController(vault: VaultModel(vaultURL: TestSupport.temporaryDirectory()), defaults: defaults)
        capture.systemHotKeys = { [] }
        capture.start()
        #expect(capture.status == .active)
        #expect(!capture.hasProblem)
        capture.restoreDefault()
        #expect(defaults.object(forKey: CaptureShortcut.defaultsKey) == nil)
    }
}

/// O campo da janelinha com teclas de verdade (sem precisar da tela).
@Suite("Captura rápida: teclas do campo")
@MainActor
struct CaptureTextViewTests {
    private func key(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: 0, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)))
    }

    @Test("Enter grava, ⇧Enter quebra a linha, Esc fecha")
    func keys() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let textView = CaptureTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        window.contentView?.addSubview(textView)
        window.makeFirstResponder(textView)
        var submitted = 0
        var cancelled = 0
        textView.onSubmit = { submitted += 1 }
        textView.onCancel = { cancelled += 1 }
        textView.insertText("a", replacementRange: textView.selectedRange())
        textView.keyDown(with: try key(kVK_Return, "\r", .shift))
        textView.insertText("b", replacementRange: textView.selectedRange())
        #expect(textView.string == "a\nb")
        #expect(submitted == 0)
        textView.keyDown(with: try key(kVK_Return, "\r"))
        #expect(submitted == 1)
        #expect(textView.string == "a\nb")
        textView.keyDown(with: try key(kVK_ANSI_KeypadEnter, "\u{3}"))
        #expect(submitted == 2)
        textView.keyDown(with: try key(kVK_Escape, "\u{1b}"))
        #expect(cancelled == 1)
    }
}
