import AppKit
import Foundation
import Testing
@testable import CortexOS

/// Realce do editor. Textos sintéticos.
@Suite("Realce do editor")
struct HighlighterTests {
    static let sample = """
        # Título
        Texto com **negrito**, *itálico*, ==destaque== e `código`.
        Link [[Destino]] e [[Inexistente]] e #tag.

        > [!warning] Cuidado
        > dentro do callout

        - [ ] tarefa aberta
        - [x] tarefa feita
        ```swift
        let x = "[[não é link]]"
        ```
        Fim.
        """

    func makeHighlighter() -> MarkdownHighlighter {
        MarkdownHighlighter(path: "Nota.md", resolver: LinkResolver(paths: ["Nota.md", "Destino.md"]), isEditable: true)
    }

    func highlighted(_ text: String) -> NSTextStorage {
        let storage = NSTextStorage(string: text)
        makeHighlighter().highlightAll(storage)
        return storage
    }

    private func offset(of needle: String, in storage: NSTextStorage) -> Int {
        (storage.string as NSString).range(of: needle).location
    }

    @Test func stylesTheBasics() throws {
        let storage = highlighted(Self.sample)
        let titleFont = try #require(storage.attribute(.font, at: offset(of: "Título", in: storage), effectiveRange: nil) as? NSFont)
        #expect(titleFont.pointSize == EditorTheme.headingFonts[0].pointSize)
        let bold = try #require(storage.attribute(.font, at: offset(of: "negrito", in: storage), effectiveRange: nil) as? NSFont)
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
        let italic = try #require(storage.attribute(.font, at: offset(of: "itálico", in: storage), effectiveRange: nil) as? NSFont)
        #expect(italic.fontDescriptor.symbolicTraits.contains(.italic))
        let code = try #require(storage.attribute(.font, at: offset(of: "código", in: storage), effectiveRange: nil) as? NSFont)
        #expect(code.isFixedPitch)

        let resolved = storage.attribute(.cortexLink, at: offset(of: "Destino", in: storage), effectiveRange: nil) as? EditorLink
        #expect(resolved?.target == "Destino.md")
        let missing = storage.attribute(.cortexLink, at: offset(of: "Inexistente", in: storage), effectiveRange: nil) as? EditorLink
        #expect(missing != nil && missing?.target == nil)

        let fenced = offset(of: "não é link", in: storage)
        #expect(storage.attribute(.cortexLink, at: fenced, effectiveRange: nil) == nil)
        #expect((storage.attribute(.font, at: fenced, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)

        var box = NSRange()
        let open = storage.attribute(.cortexCheckbox, at: offset(of: "[ ]", in: storage), effectiveRange: &box) as? Bool
        #expect(open == false && box.length == 3)
        #expect(storage.attribute(.cortexCheckbox, at: offset(of: "[x]", in: storage), effectiveRange: nil) as? Bool == true)

        let calloutColor = storage.attribute(.foregroundColor, at: offset(of: "dentro do callout", in: storage) - 2,
                                             effectiveRange: nil) as? NSColor
        #expect(calloutColor == MarkdownHighlighter.calloutColor("warning"))
    }

    /// Cada edição refeita só no parágrafo deve dar o mesmo resultado que realçar tudo de novo.
    @Test("Realce incremental = realce completo", arguments: [
        ("# ", "Texto com"),                // vira título
        ("```\n", "Link [["),               // abre uma cerca: o resto vira código
        ("", "```swift"),                   // (sem edição: só confere a base)
        ("\n", "Fim."),                     // quebra de linha antes do fim
        ("[!tip] ", "dentro do callout"),   // muda o conteúdo de uma linha do callout
    ])
    func incrementalMatchesFull(insert: String, before anchor: String) throws {
        let highlighter = makeHighlighter()
        let storage = NSTextStorage(string: Self.sample)
        highlighter.highlightAll(storage)
        storage.delegate = highlighter
        let location = (storage.string as NSString).range(of: anchor).location
        try #require(location != NSNotFound)
        storage.replaceCharacters(in: NSRange(location: location, length: 0), with: insert)
        #expect(storage.isEqual(to: highlighted(storage.string)))
    }

    @Test func editSequenceMatchesFull() {
        let highlighter = makeHighlighter()
        let storage = NSTextStorage(string: Self.sample)
        highlighter.highlightAll(storage)
        storage.delegate = highlighter
        let ns = { storage.string as NSString }
        let edits: [(String, Int, String)] = [
            ("> [!warning] Cuidado", 4, "danger"),      // troca o tipo do callout: a linha seguinte muda de cor
            ("```swift", 0, "~~~"),                     // cerca aberta com outro marcador: até o fim vira código
            ("Fim.", 0, "~~~\n"),                       // fecha a cerca
            ("Texto com", 0, ""),                       // apaga a linha 2 inteira
        ]
        for (anchor, extra, replacement) in edits {
            var range = ns().range(of: anchor)
            if replacement == "danger" { range = NSRange(location: range.location + extra, length: 7) }
            else if replacement == "~~~" { range = NSRange(location: range.location, length: 3) }
            else if replacement.isEmpty { range = ns().lineRange(for: range) }
            else { range = NSRange(location: range.location, length: 0) }
            storage.replaceCharacters(in: range, with: replacement)
            #expect(storage.isEqual(to: highlighted(storage.string)), "depois de editar \(anchor)")
        }
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: "")
        #expect(storage.length == 0)
    }

    @Test("Digitar num parágrafo refaz só ele (e a linha seguinte)")
    func typingRestylesOnlyTheParagraph() {
        let lines = (1...2000).map { "Linha \($0) com **negrito** e [[Destino]]." }
        let highlighter = makeHighlighter()
        let storage = NSTextStorage(string: lines.joined(separator: "\n"))
        highlighter.highlightAll(storage)
        #expect(highlighter.lastRestyledLines == 2000)
        storage.delegate = highlighter
        let location = (storage.string as NSString).range(of: "Linha 1000 ").location
        storage.replaceCharacters(in: NSRange(location: location, length: 0), with: "x")
        #expect(highlighter.lastRestyledLines <= 2)
        storage.replaceCharacters(in: NSRange(location: location, length: 0), with: "```\n")
        #expect(highlighter.lastRestyledLines > 1000)  // abriu uma cerca: o resto mudou
        storage.replaceCharacters(in: NSRange(location: location, length: 4), with: "")
        #expect(storage.isEqual(to: highlighted(storage.string)))
    }

    @Test func blockStateKeys() {
        for state in [BlockState.normal, .fence(marker: 96, count: 3), .fence(marker: 126, count: 5),
                      .quote(callout: nil), .quote(callout: "note")] {
            #expect(BlockState(key: state.key) == state)
        }
    }
}

/// O texto do editor é o corpo, sem o frontmatter, e o realce nunca muda um caractere.
@Suite("Editor com a vault-copia", .enabled(if: TestSupport.hasVaultCopia, "vault-copia ausente"))
struct EditorRoundTripTests {
    @Test func highlighterNeverChangesText() throws {
        let writer = try VaultWriter(vaultURL: TestSupport.vaultCopia)
        let notes = TestSupport.filesOnDisk().filter { VaultItemKind(path: $0) == .note }
        let resolver = LinkResolver(paths: TestSupport.filesOnDisk())
        var failures: [String] = []
        for path in notes {
            let loaded = try NoteDocument.read(path, writer: writer)
            let storage = NSTextStorage(string: loaded.source.body)
            let highlighter = MarkdownHighlighter(path: path, resolver: resolver, isEditable: true)
            highlighter.highlightAll(storage)
            storage.delegate = highlighter
            // Uma edição e o desfazer dela, como o usuário faria.
            storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
            storage.replaceCharacters(in: NSRange(location: 0, length: 1), with: "")
            var rebuilt = loaded.source
            rebuilt.body = storage.string
            if Data(rebuilt.joined().utf8) != loaded.data { failures.append(TestSupport.safe(path)) }
            if loaded.source.frontmatter != nil && storage.string.hasPrefix("---") { failures.append(TestSupport.safe(path) + " (frontmatter no editor)") }
        }
        #expect(failures.isEmpty, "\(failures.prefix(10))")
    }
}

/// Documento aberto: gravação automática, `updated`, conflitos. Tudo numa pasta temporária.
@Suite("Documento da nota (regras 1, 3 e 5)")
@MainActor
struct NoteDocumentTests {
    final class FakeEditor: NoteBodyEditor {
        var text: String
        init(_ text: String) { self.text = text }
        func currentBody() -> String { text }
    }

    let root = TestSupport.temporaryDirectory()
    let original = "---\ntype: study\nstatus: seed\nupdated: 2026-01-01\n---\n# Nota\ncorpo\n"

    private func open(_ text: String? = nil, path: String = "Nota.md") async throws -> (NoteDocument, FakeEditor, VaultWriter) {
        try FileManager.default.createDirectory(at: root.appending(path: ".obsidian"), withIntermediateDirectories: true)
        try TestSupport.write(text ?? original, to: root.appending(path: path))
        let writer = try VaultWriter(vaultURL: root)
        let document = try await NoteDocument.open(path, writer: writer)
        document.today = { "2026-12-18" }
        let editor = FakeEditor(document.bodyForEditor)
        document.editor = editor
        return (document, editor, writer)
    }

    private func disk(_ path: String = "Nota.md") -> String {
        String(decoding: FileManager.default.contents(atPath: root.appending(path: path).path) ?? Data(), as: UTF8.self)
    }

    @Test func openingNeverWrites() async throws {
        let (document, editor, _) = try await open()
        #expect(editor.text == "# Nota\ncorpo\n")
        document.saveNow()
        #expect(document.lastSaved == nil)
        #expect(disk() == original)
    }

    @Test("Regra 5: a mudança no corpo grava e atualiza `updated`")
    func savesBodyAndTouchesUpdated() async throws {
        let (document, editor, _) = try await open()
        editor.text = "# Nota\ncorpo editado\n"
        document.bodyDidChange()
        #expect(document.hasUnsavedEdits)
        document.saveNow()
        #expect(disk() == "---\ntype: study\nstatus: seed\nupdated: 2026-12-18\n---\n# Nota\ncorpo editado\n")
        #expect(!document.hasUnsavedEdits)
        #expect(document.frontmatter?.text("updated") == "2026-12-18")
    }

    @Test func typingAndUndoingWritesNothing() async throws {
        let (document, editor, _) = try await open()
        editor.text = "# Nota\ncorpoX\n"
        document.bodyDidChange()
        editor.text = "# Nota\ncorpo\n"
        document.saveNow()
        #expect(disk() == original)
        #expect(document.lastSaved == nil)
    }

    @Test func noUpdatedKeyNoUpdatedKey() async throws {
        let (document, editor, _) = try await open("---\ntype: study\n---\ncorpo")
        editor.text = "novo"
        document.saveNow()
        #expect(disk() == "---\ntype: study\n---\nnovo")
    }

    @Test func propertyEditIsSurgical() async throws {
        let (document, _, _) = try await open()
        document.setProperty("status", to: .text("active"))
        document.saveNow()
        #expect(disk() == "---\ntype: study\nstatus: active\nupdated: 2026-12-18\n---\n# Nota\ncorpo\n")
        // Editar `updated` à mão: o app respeita.
        document.setProperty("updated", to: .text("2025-05-05"))
        document.saveNow()
        #expect(disk().contains("updated: 2025-05-05"))
    }

    @Test func autosavesAfterAPause() async throws {
        let (document, editor, _) = try await open()
        editor.text = "# Nota\nautomático\n"
        document.bodyDidChange()
        #expect(disk() == original)
        try await Task.sleep(for: NoteDocument.autosaveDelay + .milliseconds(400))
        #expect(disk().hasSuffix("automático\n"))
    }

    @Test("Regra 3: sem edição local, recarrega; a própria gravação é ignorada")
    func reloadsWhenClean() async throws {
        let (document, _, _) = try await open()
        let token = document.loadToken
        document.diskMayHaveChanged()
        #expect(document.loadToken == token)
        try TestSupport.write("---\ntype: idea\n---\nde fora\n", to: root.appending(path: "Nota.md"))
        document.diskMayHaveChanged()
        #expect(document.loadToken == token + 1)
        #expect(document.bodyForEditor == "de fora\n")
        #expect(document.frontmatter?.text("type") == "idea")
    }

    @Test("Regra 3: os dois lados mudaram → pergunta, e cada escolha faz o que diz")
    func conflictChoices() async throws {
        // Manter a minha.
        var (document, editor, _) = try await open()
        editor.text = "minha\n"
        document.bodyDidChange()
        try TestSupport.write("do disco\n", to: root.appending(path: "Nota.md"))
        document.diskMayHaveChanged()
        #expect(document.conflict == .changedOnDisk)
        document.saveNow()
        #expect(disk() == "do disco\n")  // nada é gravado enquanto o conflito está aberto
        document.resolveConflict(.keepMine)
        #expect(disk().hasSuffix("minha\n"))
        #expect(document.conflict == nil)

        // Manter a do disco.
        (document, editor, _) = try await open()
        editor.text = "minha\n"
        document.bodyDidChange()
        try TestSupport.write("do disco\n", to: root.appending(path: "Nota.md"))
        document.saveNow()  // a conferência na hora de gravar também pega
        #expect(document.conflict == .changedOnDisk)
        document.resolveConflict(.keepDisk)
        #expect(disk() == "do disco\n")
        #expect(document.bodyForEditor == "do disco\n")

        // Salvar como cópia.
        (document, editor, _) = try await open()
        editor.text = "minha\n"
        document.bodyDidChange()
        try TestSupport.write("do disco\n", to: root.appending(path: "Nota.md"))
        document.diskMayHaveChanged()
        document.resolveConflict(.saveCopy)
        #expect(disk() == "do disco\n")
        #expect(disk("Nota (conflito 2026-12-18).md").hasSuffix("minha\n"))
    }

    @Test func deletedOnDisk() async throws {
        let (document, editor, _) = try await open()
        try FileManager.default.removeItem(at: root.appending(path: "Nota.md"))
        document.diskMayHaveChanged()
        #expect(document.isDeletedOnDisk)
        #expect(!document.isEditable)

        let (second, secondEditor, _) = try await open()
        secondEditor.text = "minha\n"
        second.bodyDidChange()
        try FileManager.default.removeItem(at: root.appending(path: "Nota.md"))
        second.diskMayHaveChanged()
        #expect(second.conflict == .deletedOnDisk)
        second.resolveConflict(.keepMine)
        #expect(disk().hasSuffix("minha\n"))
        _ = editor
    }

    @Test("Regra 10: Templates e Arquivo abrem só para leitura")
    func protectedNotesAreReadOnly() async throws {
        let (document, editor, _) = try await open(path: "4. Arquivo/Velha.md")
        #expect(!document.isEditable)
        editor.text = "mudou"
        document.bodyDidChange()
        document.setProperty("status", to: .text("done"))
        document.saveNow()
        #expect(disk("4. Arquivo/Velha.md") == original)
    }

    @Test func editorClosingSavesItsText() async throws {
        let (document, _, _) = try await open()
        document.editor = nil
        document.editorWillClose(body: "# Nota\nfechando\n")
        #expect(disk().hasSuffix("fechando\n"))
    }

    @Test("Regra 3: sair da nota com o conflito sem resposta guarda a versão local como cópia")
    func leavingWithAPendingConflictKeepsBothVersions() async throws {
        // Troca de nota, janela ou app fechando.
        var (document, editor, _) = try await open()
        var reported: [String] = []
        document.onConflictCopyWhenLeaving = { reported.append($0) }
        editor.text = "minha\n"
        document.bodyDidChange()
        try TestSupport.write("do disco\n", to: root.appending(path: "Nota.md"))
        document.diskMayHaveChanged()
        document.saveBeforeLeaving()
        #expect(disk() == "do disco\n")
        #expect(disk("Nota (conflito 2026-12-18).md").hasSuffix("minha\n"))
        #expect(document.conflict == nil)
        #expect(reported == ["Nota (conflito 2026-12-18).md"])  // vira o aviso da janela
        // Depois, o editor que se fecha ainda devolve o texto antigo: não pode ir por cima do disco.
        document.editorWillClose(body: editor.text)
        document.saveBeforeLeaving()
        #expect(disk() == "do disco\n")

        // O editor se fechando (o texto dele chega por `editorWillClose`).
        try FileManager.default.removeItem(at: root.appending(path: "Nota (conflito 2026-12-18).md"))
        (document, editor, _) = try await open()
        editor.text = "minha de novo\n"
        document.bodyDidChange()
        try TestSupport.write("do disco\n", to: root.appending(path: "Nota.md"))
        document.diskMayHaveChanged()
        document.editor = nil
        document.editorWillClose(body: "minha de novo\n")
        #expect(disk() == "do disco\n")
        #expect(disk("Nota (conflito 2026-12-18).md").hasSuffix("minha de novo\n"))

        // Sem mudança local que valha guardar, nenhuma cópia.
        try FileManager.default.removeItem(at: root.appending(path: "Nota (conflito 2026-12-18).md"))
        (document, editor, _) = try await open()
        editor.text = "minha\n"
        document.bodyDidChange()
        try TestSupport.write("do disco\n", to: root.appending(path: "Nota.md"))
        document.diskMayHaveChanged()
        editor.text = document.bodyForEditor  // o usuário desfez tudo
        document.saveBeforeLeaving()
        #expect(disk() == "do disco\n")
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Nota (conflito 2026-12-18).md").path))
    }
}

/// Nova nota e lixeira do lado do app (regras 6, 7, 8 e 10).
@Suite("Nova nota e lixeira")
@MainActor
struct NewNoteTests {
    let root = TestSupport.temporaryDirectory()

    @Test("Regra 3: o aviso da cópia de conflito sobrevive ao fechar o app e some ao abrir ou dispensar")
    func conflictCopyNotices() throws {
        let defaults = MemorySettings()
        try TestSupport.write("x", to: root.appending(path: "Nota (conflito 2026-12-18).md"))

        let vault = VaultModel(vaultURL: root, defaults: defaults)
        vault.conflictCopyCreated("Nota (conflito 2026-12-18).md")
        vault.conflictCopyCreated("Some (conflito 2026-12-18).md")  // arquivo que não existe mais
        #expect(vault.visibleConflictCopies == ["Nota (conflito 2026-12-18).md"])

        let relaunched = VaultModel(vaultURL: root, defaults: defaults)
        #expect(relaunched.visibleConflictCopies == ["Nota (conflito 2026-12-18).md"])
        relaunched.dismissConflictCopy("Nota (conflito 2026-12-18).md")
        #expect(VaultModel(vaultURL: root, defaults: defaults).visibleConflictCopies.isEmpty)
    }

    @Test func newNotePathRules() throws {
        try TestSupport.write("x", to: root.appending(path: "0. Inbox/Existe.md"))
        let vault = VaultModel(vaultURL: root)
        #expect((try? vault.newNotePath(title: "Nova ideia", folder: "0. Inbox").get()) == "0. Inbox/Nova ideia.md")
        #expect((try? vault.newNotePath(title: "Raiz", folder: "").get()) == "Raiz.md")
        #expect(throws: FileNameError.self) { try vault.newNotePath(title: "Ideia 💡", folder: "0. Inbox").get() }
        #expect(throws: FileNameError.self) { try vault.newNotePath(title: "a:b", folder: "0. Inbox").get() }
        #expect(throws: VaultWriteError.alreadyExists(path: "0. Inbox/existe.md")) {
            try vault.newNotePath(title: "existe", folder: "0. Inbox").get()
        }
        #expect(throws: VaultWriteError.self) { try vault.newNotePath(title: "X", folder: "3. Recursos/Templates").get() }
        #expect(throws: VaultWriteError.self) { try vault.newNotePath(title: "X", folder: "4. Arquivo/2025").get() }
    }

    @Test func forgetRemovesTheNoteFromHistory() {
        let nav = Navigator()
        nav.open("A.md")
        nav.open("B.md")
        nav.open("C.md")
        nav.goBack()  // em B, com C à frente
        nav.forget("C.md")
        #expect(!nav.canGoForward)
        nav.forget("B.md")
        #expect(nav.current == nil)
        #expect(nav.canGoBack)
        nav.goBack()
        #expect(nav.current?.path == "A.md")
    }
}

/// Cliques no text view do editor, com eventos de mouse de verdade (sem precisar da tela).
@Suite("Cliques no editor")
@MainActor
struct EditorClickTests {
    @MainActor final class Harness: NSObject, NSTextViewDelegate {
        let window: NSWindow
        let textView: MarkdownTextView
        let highlighter: MarkdownHighlighter
        /// Como no app: o editor tem o próprio UndoManager. Aqui um grupo por clique faz o papel do laço de eventos.
        let undo = UndoManager()
        var opened: [EditorLink] = []

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        init(text: String, editable: Bool) {
            undo.groupsByEvent = false
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
            textView = MarkdownTextView(usingTextLayoutManager: false)
            textView.installLivePreview()  // como no app
            textView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            textView.isRichText = false
            textView.allowsUndo = true
            window.contentView?.addSubview(textView)
            highlighter = MarkdownHighlighter(path: "Nota.md", resolver: LinkResolver(paths: ["Nota.md", "Destino.md"]),
                                              isEditable: editable)
            textView.textStorage?.setAttributedString(NSAttributedString(string: text))
            highlighter.highlightAll(textView.textStorage!)
            textView.textStorage?.delegate = highlighter
            textView.isEditable = editable
            super.init()
            textView.delegate = self
            textView.onOpenLink = { [unowned self] link in opened.append(link) }
            textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        }

        /// Clique no meio do caractere `index`.
        func click(at index: Int, modifiers: NSEvent.ModifierFlags = []) {
            let layoutManager = textView.layoutManager!
            // Layout completo antes de medir: terminar o layout pode mudar a altura do text view (e a posição
            // dele na janela, que não é virada) entre a medida e o clique.
            layoutManager.ensureLayout(for: textView.textContainer!)
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            var rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textView.textContainer!)
            rect.origin.x += textView.textContainerOrigin.x
            rect.origin.y += textView.textContainerOrigin.y
            let point = textView.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: modifiers,
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!
            // Um mouseUp já na fila: se o clique cair no texto, o laço de arrastar do NSTextView termina
            // na hora em vez de esperar um mouseUp que nunca vem (o teste falha em vez de travar).
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: modifiers,
                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                        eventNumber: 0, clickCount: 1, pressure: 0)!
            NSApp.postEvent(up, atStart: false)
            undo.beginUndoGrouping()
            textView.mouseDown(with: event)
            undo.endUndoGrouping()
            // Tira da fila o mouseUp que sobrou (o clique foi tratado sem o laço de arrastar).
            _ = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true)
        }

        func index(of needle: String) -> Int { (textView.string as NSString).range(of: needle).location }

        /// Enter, num grupo de desfazer próprio (como um evento de teclado de verdade).
        func pressEnter() {
            undo.beginUndoGrouping()
            textView.insertNewline(nil)
            undo.endUndoGrouping()
        }
    }

    @Test func clickingTheCheckboxTogglesItWithUndo() {
        let harness = Harness(text: "- [ ] tarefa\n- [x] feita\n", editable: true)
        harness.click(at: harness.index(of: "[ ]") + 1)
        #expect(harness.textView.string == "- [x] tarefa\n- [x] feita\n")
        harness.click(at: harness.index(of: "[x] feita") + 1)
        #expect(harness.textView.string == "- [x] tarefa\n- [ ] feita\n")
        #expect(harness.undo.undoActionName == "Desmarcar tarefa")
        harness.undo.undo()
        #expect(harness.textView.string == "- [x] tarefa\n- [x] feita\n")
        harness.undo.undo()
        #expect(harness.textView.string == "- [ ] tarefa\n- [x] feita\n")
    }

    @Test func undoAfterTypingThenClickingUndoesOnlyTheClick() {
        let harness = Harness(text: "- [ ] tarefa\n", editable: true)
        harness.textView.setSelectedRange(NSRange(location: 12, length: 0))
        harness.undo.beginUndoGrouping()
        harness.textView.insertText(" nova", replacementRange: harness.textView.selectedRange())
        harness.undo.endUndoGrouping()
        harness.click(at: harness.index(of: "[ ]") + 1)
        #expect(harness.textView.string == "- [x] tarefa nova\n")
        harness.undo.undo()
        #expect(harness.textView.string == "- [ ] tarefa nova\n")
        harness.undo.undo()
        #expect(harness.textView.string == "- [ ] tarefa\n")
    }

    @Test func commandClickOpensLinks() {
        let harness = Harness(text: "Veja [[Destino#Parte]] e [[Nada]].", editable: true)
        harness.click(at: harness.index(of: "Destino"), modifiers: .command)
        #expect(harness.opened.first?.target == "Destino.md")
        #expect(harness.opened.first?.wikilink?.subpath == "Parte")
        #expect(harness.textView.string == "Veja [[Destino#Parte]] e [[Nada]].")
    }

    @Test func readOnlyNotesOpenLinksWithAPlainClickAndNeverToggle() {
        let harness = Harness(text: "- [ ] tarefa [[Destino]]", editable: false)
        harness.click(at: harness.index(of: "Destino"))
        #expect(harness.opened.first?.target == "Destino.md")
        #expect(harness.textView.string == "- [ ] tarefa [[Destino]]")
    }
}

/// Digitação de verdade no editor: o realce não pode mexer no cursor nem deixar o desenho para trás.
@Suite("Digitação no editor")
@MainActor
struct TypingTests {
    private func type(_ text: String, at location: Int, in harness: EditorClickTests.Harness) {
        harness.textView.setSelectedRange(NSRange(location: location, length: 0))
        for character in text {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: harness.window.windowNumber, context: nil,
                                         characters: String(character), charactersIgnoringModifiers: String(character),
                                         isARepeat: false, keyCode: 0)!
            harness.undo.beginUndoGrouping()
            harness.textView.interpretKeyEvents([event])
            harness.undo.endUndoGrouping()
        }
    }

    @Test("O cursor fica depois do que foi digitado, em qualquer linha", arguments: [0, 3, 7, 14, 21])
    func caretStaysAfterTypedText(at location: Int) {
        let harness = EditorClickTests.Harness(text: "linha1\nlinha2\nlinha3\nlinha4\n", editable: true)
        type("ab", at: location, in: harness)
        #expect(harness.textView.selectedRange() == NSRange(location: location + 2, length: 0))
        let expected = ("linha1\nlinha2\nlinha3\nlinha4\n" as NSString).replacingCharacters(in: NSRange(location: location, length: 0), with: "ab")
        #expect(harness.textView.string == expected)
    }

    @Test("O desenho acompanha o realce: título e bloco de código mudam a altura das linhas")
    func layoutFollowsRestyle() {
        let harness = EditorClickTests.Harness(text: "corpo\ntitulo\nfim\na\nb\n", editable: true)
        let textView = harness.textView
        func height(ofLine line: Int) -> CGFloat {
            let ns = textView.string as NSString
            var start = 0
            for _ in 0..<line { start = NSMaxRange(ns.lineRange(for: NSRange(location: start, length: 0))) }
            let layoutManager = textView.layoutManager!
            layoutManager.ensureLayout(for: textView.textContainer!)
            return layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: start),
                                                  effectiveRange: nil).height
        }
        let body = height(ofLine: 1)
        type("# ", at: 6, in: harness)
        #expect(height(ofLine: 1) > body)  // "# titulo" virou título
        type("```\n", at: (textView.string as NSString).range(of: "a\n").location, in: harness)
        #expect(height(ofLine: 4) < body)  // "a" e "b" agora em fonte de código
        #expect(height(ofLine: 5) < body)
    }
}

/// Enter em listas e checklists, como no Obsidian (seção Editor da especificação).
@Suite("Enter em listas")
@MainActor
struct ListContinuationTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let before: String  // `|` marca o cursor
        let after: String
        var testDescription: String { before.replacingOccurrences(of: "\n", with: "⏎") }
    }

    nonisolated static let cases: [Case] = [
        Case(before: "- item|", after: "- item\n- |"),
        Case(before: "* item|", after: "* item\n* |"),
        Case(before: "+ item|", after: "+ item\n+ |"),
        Case(before: "1. um|", after: "1. um\n2. |"),
        Case(before: "9) nove|", after: "9) nove\n10) |"),
        Case(before: "- [ ] tarefa|", after: "- [ ] tarefa\n- [ ] |"),
        Case(before: "- [x] feita|", after: "- [x] feita\n- [ ] |"),
        Case(before: "1. [x] feita|", after: "1. [x] feita\n2. [ ] |"),
        Case(before: "  - recuado|", after: "  - recuado\n  - |"),
        Case(before: "\t- [ ] tab|", after: "\t- [ ] tab\n\t- [ ] |"),
        Case(before: "- meio|fim", after: "- meio\n- |fim"),
        Case(before: "a\n- item|\nb", after: "a\n- item\n- |\nb"),
        // Enter num item vazio encerra a lista.
        Case(before: "- item\n- |", after: "- item\n|"),
        Case(before: "- [ ] |", after: "|"),
        Case(before: "3. |\nresto", after: "|\nresto"),
        // Num item vazio recuado, volta um nível: vira irmão do item pai, com o marcador seguinte dele.
        Case(before: "- item\n  - |", after: "- item\n- |"),
        Case(before: "- a\n  - b\n    - |", after: "- a\n  - b\n  - |"),
        Case(before: "- a\n  - b\n  - |", after: "- a\n  - b\n- |"),
        Case(before: "1. um\n2. dois\n   - |", after: "1. um\n2. dois\n3. |"),
        Case(before: "- [x] feita\n\t- [ ] |", after: "- [x] feita\n- [ ] |"),
        Case(before: "\t- a\n\t\t- |\nfim", after: "\t- a\n\t- |\nfim"),
        Case(before: "- a\n  continuação\n\n  - |", after: "- a\n  continuação\n\n- |"),
        // Recuado, mas sem item pai acima: já está no primeiro nível, então encerra.
        Case(before: "  - |", after: "|"),
        Case(before: "texto\n  - |", after: "texto\n|"),
        // Fora de lista, Enter normal.
        Case(before: "texto|", after: "texto\n|"),
        Case(before: "|- item", after: "\n|- item"),
        Case(before: "-|item", after: "-\n|item"),
        Case(before: "---|", after: "---\n|"),
        Case(before: "- - -|", after: "- - -\n|"),
        Case(before: "```\n- dentro do código|\n```", after: "```\n- dentro do código\n|\n```"),
    ]

    @Test(arguments: cases)
    func enter(_ item: Case) {
        let caret = (item.before as NSString).range(of: "|").location
        let harness = EditorClickTests.Harness(text: item.before.replacingOccurrences(of: "|", with: ""), editable: true)
        harness.textView.setSelectedRange(NSRange(location: caret, length: 0))
        harness.pressEnter()
        let text = harness.textView.string as NSString
        let result = text.replacingCharacters(in: NSRange(location: harness.textView.selectedRange().location, length: 0),
                                              with: "|")
        #expect(result == item.after)
    }

    @Test func enterContinuingAListIsOneUndoStep() {
        let harness = EditorClickTests.Harness(text: "- [x] feita", editable: true)
        harness.textView.setSelectedRange(NSRange(location: 11, length: 0))
        harness.pressEnter()
        #expect(harness.textView.string == "- [x] feita\n- [ ] ")
        harness.undo.undo()
        #expect(harness.textView.string == "- [x] feita")
    }

    /// A tecla Return de verdade (keyCode 36), pelo mesmo caminho do teclado: `keyDown` → atalhos de
    /// teclado do sistema → `insertNewline`. Prova que a continuação não depende de chamar o método à mão.
    @Test func realReturnKeyContinuesAndEndsTheList() {
        let harness = EditorClickTests.Harness(text: "1. [x] feita", editable: true)
        #expect(harness.window.makeFirstResponder(harness.textView))
        harness.textView.setSelectedRange(NSRange(location: 12, length: 0))
        func pressReturn() {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: harness.window.windowNumber, context: nil,
                                         characters: "\r", charactersIgnoringModifiers: "\r",
                                         isARepeat: false, keyCode: 36)!
            harness.undo.beginUndoGrouping()
            harness.textView.keyDown(with: event)
            harness.undo.endUndoGrouping()
        }
        pressReturn()
        #expect(harness.textView.string == "1. [x] feita\n2. [ ] ")
        pressReturn()
        #expect(harness.textView.string == "1. [x] feita\n")
        #expect(harness.textView.selectedRange() == NSRange(location: 13, length: 0))
    }
}

/// Prévia ao vivo: fora da linha do cursor a sintaxe some (largura zero) ou vira desenho; o texto nunca muda.
@Suite("Prévia ao vivo", .serialized)
@MainActor
struct LivePreviewTests {
    static let sample = """
        # Título
        Texto **negrito** e [[Destino|apelido]] e `código`.
        - item
        - [ ] tarefa
        > citação
        ---
        Fim.
        """

    func make(_ text: String = Self.sample, editable: Bool = true) -> EditorClickTests.Harness {
        EditorClickTests.Harness(text: text, editable: editable)
    }

    func hidden(_ harness: EditorClickTests.Harness, _ index: Int) -> Bool {
        let manager = harness.textView.livePreview!
        manager.ensureLayout(for: harness.textView.textContainer!)
        return manager.hides(index)
            && manager.propertyForGlyph(at: manager.glyphIndexForCharacter(at: index)) == .controlCharacter
    }

    func offset(_ needle: String, _ harness: EditorClickTests.Harness) -> Int {
        (harness.textView.string as NSString).range(of: needle).location
    }

    func mark(_ harness: EditorClickTests.Harness, _ index: Int) -> SyntaxMark? {
        (harness.textView.textStorage!.attribute(.cortexSyntax, at: index, effectiveRange: nil) as? String)
            .flatMap(SyntaxMark.init(rawValue:))
    }

    @Test func hidesSyntaxOutsideTheCursorLine() {
        let harness = make()
        #expect(harness.textView.livePreview != nil)
        // Sem foco: tudo formatado.
        #expect(hidden(harness, 0))                                  // `#`
        #expect(hidden(harness, 1))                                  // o espaço depois do `#`
        #expect(!hidden(harness, offset("Título", harness)))
        #expect(hidden(harness, offset("**negrito", harness)))
        #expect(!hidden(harness, offset("negrito", harness)))
        #expect(hidden(harness, offset("[[Destino", harness)))
        #expect(hidden(harness, offset("Destino|", harness)))       // `[[Nome|apelido]]` mostra só o apelido
        #expect(!hidden(harness, offset("apelido", harness)))
        #expect(hidden(harness, offset("]] e", harness)))
        #expect(mark(harness, offset("`código", harness)) == .invisible)  // crases: viram a borda da pílula
        #expect(!hidden(harness, offset("Texto", harness)))
        // Desenhados no lugar (não somem: ocupam o espaço do desenho).
        #expect(mark(harness, offset("- item", harness)) == .bullet)
        #expect(!hidden(harness, offset("- item", harness)))
        #expect(mark(harness, offset("- [ ]", harness)) == .invisible)  // o `-` de uma tarefa não é pintado; fica o marcador
        #expect(mark(harness, offset("> citação", harness)) == .quote)
        #expect(mark(harness, offset("---", harness)) == .rule)
        // O texto continua o Markdown original.
        #expect(harness.textView.string == Self.sample)
    }

    @Test func cursorLineShowsItsSyntax() {
        let harness = make()
        #expect(harness.window.makeFirstResponder(harness.textView))
        harness.textView.setSelectedRange(NSRange(location: offset("negrito", harness), length: 0))
        #expect(!hidden(harness, offset("**negrito", harness)))
        #expect(!hidden(harness, offset("[[Destino", harness)))
        #expect(hidden(harness, 0))                                  // outra linha: continua escondida
        // Mudar de linha esconde a anterior e mostra a nova.
        harness.textView.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(!hidden(harness, 0))
        #expect(hidden(harness, offset("**negrito", harness)))
        // Seleção de várias linhas: todas aparecem.
        let start = offset("Texto", harness)
        harness.textView.setSelectedRange(NSRange(location: start, length: offset("- item", harness) + 2 - start))
        #expect(!hidden(harness, offset("**negrito", harness)))
        #expect(hidden(harness, 0))
        // Sem foco, tudo volta a ficar formatado.
        #expect(harness.window.makeFirstResponder(nil))
        #expect(hidden(harness, offset("**negrito", harness)))
    }

    @Test func typingKeepsTheLineRevealed() {
        let harness = make()
        #expect(harness.window.makeFirstResponder(harness.textView))
        let location = offset(" e [[", harness)
        harness.textView.setSelectedRange(NSRange(location: location, length: 0))
        harness.undo.beginUndoGrouping()
        harness.textView.insertText("!", replacementRange: harness.textView.selectedRange())
        harness.undo.endUndoGrouping()
        #expect(!hidden(harness, offset("**negrito", harness)))
        #expect(!hidden(harness, offset("]] e", harness)))
        #expect(harness.textView.string.contains("**negrito**! e [[Destino|apelido]]"))
    }

    @Test func readOnlyNoteNeverShowsSyntax() {
        let harness = make(editable: false)
        #expect(harness.window.makeFirstResponder(harness.textView))
        harness.textView.setSelectedRange(NSRange(location: offset("negrito", harness), length: 0))
        #expect(hidden(harness, offset("**negrito", harness)))
    }

    @Test func checkboxStillTogglesWhenDrawn() {
        let harness = make("- [ ] tarefa")
        harness.click(at: offset("[ ]", harness) + 1)
        #expect(harness.textView.string == "- [x] tarefa")
    }
}

/// Imagens do editor com texto de exemplo, para conferir o visual sem abrir o app. Só roda com
/// `TEST_RUNNER_CORTEX_SNAPSHOT_DIR=<pasta>` no `xcodebuild test`.
@Suite("Imagens do editor", .serialized, .enabled(if: ProcessInfo.processInfo.environment["CORTEX_SNAPSHOT_DIR"] != nil))
@MainActor
struct EditorSnapshotTests {
    static let sample = """
        # Título da nota de exemplo
        Um parágrafo com **negrito**, *itálico*, ==destaque==, `código em linha` e um [[Destino|link]] e #tag. \
        Mais texto corrido para ver a quebra de linha e o espaçamento entre as linhas do parágrafo.

        ## Lista e tarefas
        - primeiro item
        - segundo item com `npm run build`
            - item recuado
        - [ ] tarefa aberta
        - [x] tarefa feita

        > Uma citação comum, com texto que quebra em mais de uma linha para conferir a barra lateral da citação.

        > [!warning] Cuidado
        > Conteúdo do callout.

        ```swift
        let nota = Nota(titulo: "Exemplo")
        print(nota.titulo)
        ```

        - **Item com bloco de código recuado:**
          ```yaml
          origem: proprio          # comentário
          dominio: em_estudo
          ```
          *(texto depois do bloco)*
        - Crases duplas: ``a `b` c`` e um comando `git -C vault-copia diff` no meio da frase.

        ```
        uma linha de código bem comprida para ver se ela quebra dentro da caixa sem sair dela nem cobrir o texto ao lado
        ```

        ## Decisões
        | # | Decisão | Motivo |
        |---|---|---|
        | 1 | **Só macOS**, SwiftUI com AppKit onde for preciso | Uso principal no MacBook; um texto mais comprido para quebrar a linha dentro da célula |
        | 2 | Sem `sandbox` | O app lê a pasta do vault direto |

        ---
        Fim.
        """

    @Test(arguments: ["light", "dark"])
    func render(_ mode: String) throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CORTEX_SNAPSHOT_DIR"]!)
        let harness = EditorClickTests.Harness(text: Self.sample, editable: true)
        let textView = harness.textView
        let appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)!
        harness.window.appearance = appearance
        textView.backgroundColor = EditorTheme.paper
        textView.drawsBackground = true
        textView.textContainerInset = NSSize(width: 40, height: 40)
        textView.livePreview?.cellRenderer = { [highlighter = harness.highlighter] text in
            highlighter.renderedInline(text, font: EditorTheme.tableFont)
        }
        harness.highlighter.highlightAll(textView.textStorage!)
        textView.frame = NSRect(x: 0, y: 0, width: 760, height: 1400)
        textView.layoutManager!.ensureLayout(for: textView.textContainer!)
        let used = textView.layoutManager!.usedRect(for: textView.textContainer!)
        textView.frame.size.height = used.height + 80
        var image: NSBitmapImageRep!
        appearance.performAsCurrentDrawingAppearance {
            image = textView.bitmapImageRepForCachingDisplay(in: textView.bounds)!
            textView.cacheDisplay(in: textView.bounds, to: image)
        }
        let data = try #require(image.representation(using: .png, properties: [:]))
        try data.write(to: directory.appendingPathComponent("editor-\(mode).png"))
        #expect(textView.string == Self.sample)
    }
}


