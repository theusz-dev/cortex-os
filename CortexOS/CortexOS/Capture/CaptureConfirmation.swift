import AppKit

/// O ✓ breve depois de gravar: uma etiqueta no lugar da janelinha, que não pega o teclado nem o mouse e
/// some sozinha. Como a janelinha já fechou, o foco volta na hora para o app em que o usuário estava.
@MainActor
final class CaptureConfirmation {
    static let message = "Gravado no Inbox"
    static let visibleSeconds = 0.9

    private var window: NSPanel?
    /// Cada aparição tem um número: a que some é sempre a última.
    private var generation = 0

    var isVisible: Bool { window?.isVisible == true }

    func show(centeredOn frame: NSRect) {
        let window = self.window ?? makeWindow()
        generation += 1
        let current = generation
        let size = window.frame.size
        window.setFrameOrigin(NSPoint(x: (frame.midX - size.width / 2).rounded(), y: (frame.midY - size.height / 2).rounded()))
        window.alphaValue = 1
        window.orderFrontRegardless()
        // O VoiceOver lê a confirmação, já que ela não ganha o foco.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: Self.message,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.visibleSeconds))
            self?.fadeOut(generation: current)
        }
    }

    func hide() {
        generation += 1
        window?.orderOut(nil)
    }

    private func fadeOut(generation current: Int) {
        guard generation == current, let window else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return hide() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if let self, self.generation == current { self.hide() }
            }
        })
    }

    private func makeWindow() -> NSPanel {
        let label = NSTextField(labelWithString: Self.message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)!)
        check.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        check.contentTintColor = .systemGreen
        let stack = NSStackView(views: [check, label])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.blendingMode = .behindWindow
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        let size = stack.fittingSize
        background.frame = NSRect(origin: .zero, size: size)
        background.maskImage = NSImage(size: size, flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: size.height / 2, yRadius: size.height / 2).fill()
            return true
        }

        let window = NSPanel(contentRect: background.frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.title = "Captura gravada"
        window.contentView = background
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        self.window = window
        return window
    }
}
