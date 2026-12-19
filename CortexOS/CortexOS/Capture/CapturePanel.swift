import AppKit
import Carbon.HIToolbox
import os

/// A janelinha da captura: não ativa o app (o app que estava na frente continua na frente), fica acima
/// das outras janelas e aparece em qualquer Espaço, inclusive sobre apps em tela cheia.
final class CapturePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Campo da captura: Enter grava, ⇧Enter quebra a linha, Esc fecha. Enquanto um método de entrada
/// compõe um caractere (acentos, japonês…), as teclas são dele.
final class CaptureTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var placeholder = ""

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if flags.contains(.shift) {
                insertText("\n", replacementRange: selectedRange())
            } else if flags.isDisjoint(with: [.command, .control, .option]) {
                onSubmit?()
            } else {
                super.keyDown(with: event)
            }
        case kVK_Escape where flags.isDisjoint(with: [.command, .control, .option, .shift]):
            onCancel?()
        default:
            super.keyDown(with: event)
        }
    }

    /// ⌘. e o Esc que chegam por outro caminho.
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? .systemFont(ofSize: 15), .foregroundColor: NSColor.placeholderTextColor,
        ]
        let origin = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y)
        placeholder.draw(at: origin, withAttributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

/// Mostra, esconde e posiciona a janelinha. O rascunho fica guardado se ela fecha sem gravar.
@MainActor
final class CapturePanelController: NSObject, NSWindowDelegate, NSTextViewDelegate {
    private let onSubmit: (String) throws -> Void
    private var panel: CapturePanel?
    private var textView: CaptureTextView!
    private var scrollView: NSScrollView!
    private var errorLabel: NSTextField!
    private var hintLabel: NSTextField!
    private var textHeight: NSLayoutConstraint!
    /// Cliques fora da janelinha (em outro app ou em outra janela deste) a fecham.
    private var clickMonitors: [Any] = []
    /// O ✓ depois de gravar.
    let confirmation = CaptureConfirmation()

    static let width: CGFloat = 580
    private static let minTextHeight: CGFloat = 24
    private static let maxTextHeight: CGFloat = 220

    init(onSubmit: @escaping (String) throws -> Void) {
        self.onSubmit = onSubmit
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// O destino aparece na dica de baixo.
    var destination = QuickCapture.inboxPath

    func toggle() {
        if let panel, panel.isVisible, panel.isKeyWindow { close(.toggle) } else { show() }
    }

    func show() {
        let panel = self.panel ?? makePanel()
        confirmation.hide()
        hintLabel.stringValue = "↩ grava em \(destination)   ⇧↩ nova linha   esc fecha"
        if !panel.isVisible { position(panel) }
        resizeToFitText()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        watchClicksOutside()
        // Rascunho de antes: o cursor vai para o fim dele (uma tecla nunca apaga o rascunho).
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    enum CloseReason: String {
        case escape = "esc"
        case saved = "gravou"
        case clickInOtherApp = "clique em outro app"
        case clickInOtherWindow = "clique em outra janela do app"
        case toggle = "atalho de novo"
    }

    private static let log = Logger(subsystem: "local.cortexos.CortexOS", category: "captura")

    func close(_ reason: CloseReason) {
        guard panel?.isVisible == true else { return }
        Self.log.info("Janelinha da captura fechada: \(reason.rawValue, privacy: .public)")
        panel?.orderOut(nil)
        for monitor in clickMonitors { NSEvent.removeMonitor(monitor) }
        clickMonitors = []
    }

    /// Como o Spotlight: clicar fora fecha (o rascunho fica). O monitor de cliques de outros apps não pede
    /// permissão (só o de teclas pediria). A janelinha não ativa o app, então "deixar de ser a janela-chave"
    /// não serve para isso: o app nunca fica ativo para depois deixar de ser.
    private func watchClicksOutside() {
        guard clickMonitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close(.clickInOtherApp) }
        }) {
            clickMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.panel { self.close(.clickInOtherWindow) }
            }
            return event
        }) {
            clickMonitors.append(local)
        }
    }

    // MARK: Gravar

    private func submit() {
        let text = textView.string
        guard QuickCapture.item(from: text) != nil else {
            NSSound.beep()
            return
        }
        do {
            try onSubmit(text)
            textView.string = ""
            showError(nil)
            let frame = panel?.frame
            close(.saved)
            if let frame { confirmation.show(centeredOn: frame) }
        } catch {
            showError(error.localizedDescription)
        }
    }

    @objc private func saveClicked() { submit() }

    private func showError(_ message: String?) {
        errorLabel.stringValue = message ?? ""
        errorLabel.isHidden = message == nil
        resizeToFitText()
    }

    // MARK: Janela

    private func makePanel() -> CapturePanel {
        let panel = CapturePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
                                 styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                                 backing: .buffered, defer: true)
        panel.title = "Captura rápida"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.blendingMode = .behindWindow

        let title = NSTextField(labelWithString: "Captura rápida")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .secondaryLabelColor

        let textView = CaptureTextView()
        textView.font = .systemFont(ofSize: 16)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.placeholder = "Anote uma ideia, tarefa ou lembrete…"
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Texto da captura")
        textView.delegate = self
        textView.onSubmit = { [weak self] in self?.submit() }
        textView.onCancel = { [weak self] in self?.close(.escape) }
        self.textView = textView

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        self.scrollView = scrollView

        let errorLabel = NSTextField(wrappingLabelWithString: "")
        errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        errorLabel.preferredMaxLayoutWidth = Self.width - 36
        self.errorLabel = errorLabel

        let hint = NSTextField(labelWithString: "")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.lineBreakMode = .byTruncatingMiddle
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hintLabel = hint

        // O mesmo que o Enter, para quem usa o mouse ou o VoiceOver.
        let save = NSButton(title: "Gravar", target: self, action: #selector(saveClicked))
        save.controlSize = .small
        save.bezelStyle = .push
        save.setContentHuggingPriority(.required, for: .horizontal)
        let footer = NSStackView(views: [hint, save])
        footer.orientation = .horizontal
        footer.distribution = .fill
        footer.spacing = 8

        let stack = NSStackView(views: [title, scrollView, errorLabel, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 12, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        panel.contentView = background

        textHeight = scrollView.heightAnchor.constraint(equalToConstant: Self.minTextHeight)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36),
            errorLabel.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
            footer.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
            textHeight,
        ])
        self.panel = panel
        return panel
    }

    /// Na tela do ponteiro, centrada, no terço de cima (como o Spotlight).
    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { return panel.center() }
        let visible = screen.visibleFrame
        let top = visible.maxY - visible.height * 0.22
        panel.setFrameTopLeftPoint(NSPoint(x: visible.midX - Self.width / 2, y: top))
    }

    /// O campo cresce com o texto até um limite; depois rola. O topo da janela fica no lugar.
    private func resizeToFitText() {
        guard let panel, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).height
        let height = min(max(ceil(used), Self.minTextHeight), Self.maxTextHeight)
        if textHeight.constant != height { textHeight.constant = height }
        panel.contentView?.layoutSubtreeIfNeeded()
        let fitting = panel.contentView?.fittingSize.height ?? panel.frame.height
        var frame = panel.frame
        guard abs(frame.height - fitting) > 0.5 else { return }
        frame.origin.y += frame.height - fitting
        frame.size.height = fitting
        panel.setFrame(frame, display: true)
    }

    func textDidChange(_ notification: Notification) {
        resizeToFitText()
    }
}
