import AppKit
import SwiftUI

/// Pedido de rolagem até uma linha do corpo. `token` muda a cada navegação.
struct ScrollRequest: Equatable {
    let line: Int
    let token: Int
}

/// Editor de Markdown estilizado sobre o text view nativo do AppKit (TextKit 1).
///
/// TextKit 1 e não 2: o `NSLayoutManager` dá a posição exata de uma linha fazendo layout só até ela
/// (as âncoras de títulos e backlinks caem no lugar certo), e o realce por parágrafo é simples de
/// fazer no `NSTextStorage`. O resto do app só fala com o editor pela `NoteBodyEditor`.
struct MarkdownEditorView: NSViewRepresentable {
    let document: NoteDocument
    let resolver: LinkResolver
    /// Muda quando arquivos entram ou saem do vault: a cor dos links é refeita.
    let fileSetRevision: Int
    let scrollRequest: ScrollRequest?
    let onOpenLink: (EditorLink) -> Void
    let onDisplayed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> EditorScrollView {
        let scrollView = EditorScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = EditorTheme.paper

        let textView = MarkdownTextView(usingTextLayoutManager: false)
        textView.installLivePreview()
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.layoutManager?.allowsNonContiguousLayout = true

        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        // Texto do vault: nada de aspas curvas, travessões, substituições ou correção automática.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.drawsBackground = true
        textView.backgroundColor = EditorTheme.paper
        textView.textContainerInset = NSSize(width: 36, height: EditorScrollView.verticalInset)
        textView.delegate = context.coordinator
        scrollView.documentView = textView

        let coordinator = context.coordinator
        coordinator.textView = textView
        textView.onOpenLink = { link in coordinator.onOpenLink(link) }
        scrollView.onTile = { [weak textView] in
            guard let textView else { return }
            DispatchQueue.main.async { coordinator.applyPendingScroll(textView) }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: EditorScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MarkdownTextView else { return }
        let coordinator = context.coordinator
        coordinator.onOpenLink = onOpenLink

        if coordinator.document !== document || coordinator.loadToken != document.loadToken {
            let samePath = coordinator.document?.path == document.path
            let savedOrigin = scrollView.contentView.bounds.origin
            coordinator.load(document, resolver: resolver, into: textView)
            coordinator.fileSetRevision = fileSetRevision
            if samePath {
                // Recarregou do disco: mantém a posição.
                textView.scroll(savedOrigin)
            } else {
                textView.scroll(.zero)
                coordinator.appliedToken = nil
            }
            onDisplayed()
        } else if coordinator.fileSetRevision != fileSetRevision {
            coordinator.fileSetRevision = fileSetRevision
            coordinator.refreshLinks(resolver: resolver)
        }

        if let request = scrollRequest, request.token != coordinator.appliedToken {
            coordinator.appliedToken = request.token
            coordinator.pendingLine = request.line
            DispatchQueue.main.async { coordinator.applyPendingScroll(textView) }
        }
    }

    static func dismantleNSView(_ scrollView: EditorScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NoteBodyEditor {
        weak var textView: MarkdownTextView?
        private(set) var document: NoteDocument?
        private(set) var loadToken = -1
        var fileSetRevision = 0
        var appliedToken: Int?
        /// Linha à espera de rolagem: o text view recém-criado ainda não tem tamanho, e medir
        /// a linha com largura zero deixa a rolagem no lugar errado depois que ele ganha largura.
        var pendingLine: Int?
        var onOpenLink: (EditorLink) -> Void = { _ in }
        private var highlighter: MarkdownHighlighter?
        /// Desfazer é por nota: o da janela misturaria as edições de notas diferentes.
        private var undo = UndoManager()

        func load(_ document: NoteDocument, resolver: LinkResolver, into textView: MarkdownTextView) {
            if let previous = self.document, previous !== document {
                previous.editorWillClose(body: textView.string)
            }
            self.document = document
            loadToken = document.loadToken
            undo = UndoManager()
            let highlighter = MarkdownHighlighter(path: document.path, resolver: resolver, isEditable: document.isEditable)
            self.highlighter = highlighter
            guard let storage = textView.textStorage else { return }
            textView.livePreview?.setRevealed(nil)
            textView.livePreview?.cellRenderer = { [weak highlighter] text in
                highlighter?.renderedInline(text, font: EditorTheme.tableFont) ?? NSAttributedString(string: text)
            }
            storage.delegate = nil
            storage.setAttributedString(NSAttributedString(string: document.bodyForEditor))
            highlighter.highlightAll(storage)
            storage.delegate = highlighter
            textView.isEditable = document.isEditable
            textView.isSelectable = true
            textView.typingAttributes = [.font: highlighter.bodyFont, .foregroundColor: NSColor.textColor]
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            // Nota recém-aberta: tudo formatado, até o usuário pôr o cursor numa linha.
            textView.livePreview?.setRevealed(nil)
            document.editor = self
        }

        func refreshLinks(resolver: LinkResolver) {
            guard let highlighter, let storage = textView?.textStorage else { return }
            highlighter.resolver = resolver
            highlighter.highlightAll(storage)
        }

        func detach() {
            if let document, let textView { document.editorWillClose(body: textView.string) }
            document = nil
        }

        // MARK: NoteBodyEditor

        func currentBody() -> String { textView?.string ?? document?.savedBody ?? "" }

        // MARK: NSTextViewDelegate

        func textDidChange(_ notification: Notification) {
            document?.bodyDidChange()
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        // MARK: Rolagem até a âncora

        func applyPendingScroll(_ textView: NSTextView) {
            guard let line = pendingLine, let scrollView = textView.enclosingScrollView,
                  textView.frame.width > 0, scrollView.contentView.bounds.height > 0
            else { return }
            pendingLine = nil
            scroll(textView, toLine: line)
        }

        /// Rola até a linha (perto do topo) e pisca o indicador de busca sobre ela.
        private func scroll(_ textView: NSTextView, toLine line: Int) {
            guard let document else { return }
            let starts = document.outline.lineStarts
            guard starts.indices.contains(line) else { return }
            let string = textView.string as NSString
            let length = string.length
            let start = min(starts[line], length)
            var end = line + 1 < starts.count ? min(starts[line + 1], length) : length
            if end > start, string.character(at: end - 1) == 10 { end -= 1 }
            let range = NSRange(location: start, length: max(0, end - start))

            // O cursor vai para a linha: a busca (⌘F) e a digitação começam dali.
            textView.setSelectedRange(NSRange(location: start, length: 0))
            scrollToTop(textView, offset: start)
            if range.length > 0 { textView.showFindIndicator(for: range) }
        }

        /// Põe o caractere `offset` logo abaixo do topo da área visível.
        private func scrollToTop(_ textView: NSTextView, offset: Int) {
            guard let scrollView = textView.enclosingScrollView,
                  let layoutManager = textView.layoutManager, let container = textView.textContainer
            else { return }
            let length = (textView.string as NSString).length
            // Layout exato até a linha pedida; o resto da nota continua preguiçoso.
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(offset + 1, length)))
            let lineRect: NSRect
            if offset < length {
                let glyph = layoutManager.glyphIndexForCharacter(at: offset)
                lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            } else if !layoutManager.extraLineFragmentRect.isEmpty {
                lineRect = layoutManager.extraLineFragmentRect
            } else {
                let used = layoutManager.usedRect(for: container)
                lineRect = NSRect(x: used.minX, y: used.maxY, width: used.width, height: 0)
            }
            // E uma tela abaixo dela: sem isso a altura do text view ainda é estimada (menor que a real)
            // e a rolagem para antes da linha.
            let clipHeight = scrollView.contentView.bounds.height
            layoutManager.ensureLayout(
                forBoundingRect: NSRect(x: 0, y: lineRect.minY, width: container.size.width, height: clipHeight * 1.5),
                in: container)
            let y = lineRect.minY + textView.textContainerOrigin.y
            let clip = scrollView.contentView
            let wanted = NSRect(origin: NSPoint(x: clip.bounds.origin.x, y: y - 12), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
            scrollView.reflectScrolledClipView(clip)
        }
    }
}

/// O text view do editor: ⌘-clique abre links (clique simples numa nota só leitura) e clicar no
/// quadradinho de uma tarefa alterna `[ ]`/`[x]`, com desfazer. Com a prévia ao vivo instalada, a sintaxe
/// só aparece nas linhas do cursor, e só enquanto o editor está em foco numa nota editável.
final class MarkdownTextView: NSTextView {
    var onOpenLink: ((EditorLink) -> Void)?

    var livePreview: LivePreviewLayoutManager? { layoutManager as? LivePreviewLayoutManager }

    /// Troca o layout manager padrão pelo da prévia ao vivo (`LivePreviewLayoutManager`).
    func installLivePreview() {
        guard let container = textContainer, livePreview == nil else { return }
        let manager = LivePreviewLayoutManager()
        manager.allowsNonContiguousLayout = true
        container.replaceLayoutManager(manager)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .cortexThemeChanged, object: nil)
    }

    /// Tema novo: as cores do editor são dinâmicas, basta redesenhar (o papel, o texto e os desenhos).
    @objc private func themeChanged() {
        needsDisplay = true
        enclosingScrollView?.needsDisplay = true
        enclosingScrollView?.contentView.needsDisplay = true
    }

    /// Revela as linhas da seleção atual (ou esconde tudo, sem foco ou numa nota só leitura).
    func updateRevealedLines() {
        guard let livePreview else { return }
        guard isEditable, window?.firstResponder === self else {
            livePreview.setRevealed(nil)
            return
        }
        let ns = string as NSString
        var lines: NSRange?
        for value in selectedRanges {
            let range = value.rangeValue
            let start = min(range.location, ns.length)
            let clamped = NSRange(location: start, length: min(NSMaxRange(range), ns.length) - start)
            let paragraph = ns.paragraphRange(for: clamped)
            lines = lines.map { NSUnionRange($0, paragraph) } ?? paragraph
        }
        livePreview.setRevealed(lines)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // Arrastando a seleção, o texto não pode pular debaixo do mouse: revela quando soltar.
        guard !stillSelecting else { return }
        if let storage = textStorage, storage.editedMask.isEmpty {
            updateRevealedLines()
        } else {
            DispatchQueue.main.async { [weak self] in self?.updateRevealedLines() }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        // Num clique, quem revela é a seleção nova: revelar a antiga agora mudaria o texto debaixo do mouse.
        if accepted, NSApp.currentEvent?.type != .leftMouseDown { updateRevealedLines() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { livePreview?.setRevealed(nil) }
        return accepted
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let index = characterIndex(at: event), let storage = textStorage {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var boxRange = NSRange()
            if isEditable, flags.isEmpty,
               let checked = storage.attribute(.cortexCheckbox, at: index, effectiveRange: &boxRange) as? Bool {
                toggleCheckbox(boxRange, checked: checked)
                return
            }
            if !isEditable || flags == .command,
               let link = storage.attribute(.cortexLink, at: index, effectiveRange: nil) as? EditorLink {
                onOpenLink?(link)
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        if continueList() { return }
        super.insertNewline(sender)
    }

    /// Enter numa lista ou checklist continua a lista; num item vazio, encerra (ver `ListContinuation`).
    private func continueList() -> Bool {
        guard isEditable, let storage = textStorage else { return false }
        let selection = selectedRange()
        guard selection.length == 0 else { return false }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: selection.location, length: 0))
        var end = NSMaxRange(line)
        while end > line.location, [10, 13].contains(ns.character(at: end - 1)) { end -= 1 }
        let content = NSRange(location: line.location, length: end - line.location)
        guard content.length > 0, selection.location <= end else { return false }
        // Dentro de um bloco de código, Enter é só Enter.
        if let key = storage.attribute(.cortexBlock, at: line.location, effectiveRange: nil) as? String,
           case .fence = BlockState(key: key) {
            return false
        }
        guard let item = ListContinuation(line: ns.substring(with: content)),
              selection.location >= line.location + item.prefixLength else { return false }
        if item.isEmpty {
            let parent = ListContinuation.parentPrefix(in: ns, before: line.location, indent: item.indent)
            insertText(parent ?? "", replacementRange: content)
        } else {
            insertText("\n" + item.nextPrefix, replacementRange: selection)
        }
        return true
    }

    /// Caractere exatamente sob o clique (`nil` no espaço vazio depois do fim da linha).
    private func characterIndex(at event: NSEvent) -> Int? {
        guard let layoutManager, let textContainer else { return nil }
        var point = convert(event.locationInWindow, from: nil)
        point.x -= textContainerOrigin.x
        point.y -= textContainerOrigin.y
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer, fractionOfDistanceThroughGlyph: nil)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard rect.contains(point) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }

    private func toggleCheckbox(_ box: NSRange, checked: Bool) {
        guard box.length == 3 else { return }
        let inner = NSRange(location: box.location + 1, length: 1)
        let replacement = checked ? " " : "x"
        guard shouldChangeText(in: inner, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: inner, with: replacement)
        didChangeText()
        undoManager?.setActionName(checked ? "Desmarcar tarefa" : "Marcar tarefa")
    }
}

/// Área de rolagem do editor: centraliza uma coluna de leitura e avisa quando muda de tamanho
/// (ver `Coordinator.pendingLine`).
final class EditorScrollView: NSScrollView {
    var onTile: (() -> Void)?
    static let maxColumnWidth: CGFloat = 720
    static let verticalInset: CGFloat = 44

    override func tile() {
        super.tile()
        if let textView = documentView as? NSTextView {
            let margin = max(36, (contentView.bounds.width - Self.maxColumnWidth) / 2).rounded()
            if textView.textContainerInset.width != margin {
                textView.textContainerInset = NSSize(width: margin, height: Self.verticalInset)
            }
        }
        onTile?()
    }
}
