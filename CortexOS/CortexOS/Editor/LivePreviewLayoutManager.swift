import AppKit

/// Prévia ao vivo, como no Obsidian: fora da linha do cursor, a sintaxe Markdown some (`#`, `**`, `[[`…)
/// ou vira um desenho (bolinha de lista, barra de citação, linha horizontal, marcador de tarefa,
/// caixa do bloco de código, pílula do código em linha, tabela formatada). Na linha do cursor tudo
/// aparece, para editar; numa tabela, a tabela inteira.
///
/// **Só visual.** O texto do editor (e portanto o que é gravado) continua o Markdown original, caractere
/// por caractere: os símbolos escondidos ficam com largura zero e sem desenho, e os desenhados deixam de ser
/// pintados, mas continuam no texto. O realce (`MarkdownHighlighter`) marca os trechos com `.cortexSyntax`.
nonisolated final class LivePreviewLayoutManager: NSLayoutManager, NSLayoutManagerDelegate, @unchecked Sendable {
    /// Linhas (parágrafos inteiros) onde a sintaxe aparece: as do cursor ou da seleção. `nil`: esconde tudo.
    private(set) var revealed: NSRange?
    /// Formata o texto de uma célula de tabela (o realce da nota). Sem ele, texto simples.
    var cellRenderer: ((String) -> NSAttributedString)? {
        didSet { renderedTables = [:] }
    }
    private var symbolCache: [String: NSImage] = [:]
    private var tableCache: [MarkdownTable]?
    private var renderedTables: [String: RenderedTable] = [:]
    static let tableMargin: CGFloat = 10

    override init() {
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        delegate = self
    }

    func isRevealed(_ index: Int) -> Bool {
        guard let revealed else { return false }
        return NSLocationInRange(index, revealed)
    }

    /// Mostra a sintaxe nessas linhas (e volta a esconder nas que deixaram de estar). Uma tabela tocada
    /// aparece inteira.
    func setRevealed(_ range: NSRange?) {
        var range = range
        if var expanded = range {
            for table in tables() where NSIntersectionRange(table.range, expanded).length > 0
                || NSLocationInRange(expanded.location, table.range) {
                expanded = NSUnionRange(expanded, table.range)
            }
            range = expanded
        }
        guard range != revealed else { return }
        let old = revealed
        revealed = range
        for changed in [old, range].compactMap({ $0 }) { refresh(changed) }
    }

    private func refresh(_ range: NSRange) {
        guard let storage = textStorage else { return }
        let length = storage.length
        let start = min(range.location, length)
        let clamped = NSRange(location: start, length: min(NSMaxRange(range), length) - start)
        guard clamped.length > 0 else { return }
        invalidateGlyphs(forCharacterRange: clamped, changeInLength: 0, actualCharacterRange: nil)
        invalidateLayout(forCharacterRange: clamped, actualCharacterRange: nil)
        // A linha pode mudar de altura e empurrar as de baixo: redesenha a parte visível.
        invalidateDisplay(forCharacterRange: NSRange(location: start, length: length - start))
    }

    /// Digitar na linha revelada a mantém revelada até a seleção ser atualizada.
    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions,
                                 range newCharRange: NSRange, changeInLength delta: Int,
                                 invalidatedRange invalidatedCharRange: NSRange) {
        tableCache = nil
        if editMask.contains(.editedCharacters), delta != 0, var range = revealed {
            if newCharRange.location < range.location {
                range.location = max(0, range.location + delta)
            } else if newCharRange.location <= NSMaxRange(range) {
                range.length = max(0, range.length + delta)
            }
            revealed = range
        }
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta,
                             invalidatedRange: invalidatedCharRange)
    }

    // MARK: Tabelas

    func tables() -> [MarkdownTable] {
        if let tableCache { return tableCache }
        guard let storage = textStorage else { return [] }
        let found = MarkdownTable.find(in: storage.string as NSString) { index in
            storage.attribute(.cortexCodeBlock, at: index, effectiveRange: nil) as? Bool == true
        }
        tableCache = found
        return found
    }

    /// A tabela formatada (não revelada) que contém o caractere.
    private func hiddenTable(at index: Int) -> MarkdownTable? {
        guard !isRevealed(index) else { return nil }
        return tables().first { NSLocationInRange(index, $0.range) }
    }

    private func rendered(_ table: MarkdownTable, in container: NSTextContainer) -> RenderedTable {
        let width = (container.size.width - 2 * container.lineFragmentPadding).rounded(.down)
        let key = "\(width)|\(table.source)"
        if let cached = renderedTables[key] { return cached }
        let render = cellRenderer ?? { NSAttributedString(string: $0, attributes: [.font: EditorTheme.tableFont,
                                                                                   .foregroundColor: NSColor.textColor]) }
        let result = RenderedTable(table, width: width, render: render)
        if renderedTables.count > 64 { renderedTables = [:] }
        renderedTables[key] = result
        return result
    }

    /// A primeira linha da tabela ganha a altura da tabela desenhada; as outras ficam com altura zero.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard glyphRange.length > 0 else { return false }
        let character = characterIndexForGlyph(at: glyphRange.location)
        if let thin = fenceEdgeHeight(character, glyphRange) {
            // Cerca sem nome de linguagem: vira só a borda de cima ou de baixo da caixa de código.
            baselineOffset.pointee = min(baselineOffset.pointee, thin)
            lineFragmentRect.pointee.size.height = thin
            lineFragmentUsedRect.pointee.size.height = thin
            return true
        }
        guard let table = hiddenTable(at: character) else { return false }
        // A altura da tabela desenhada, dividida igualmente entre as linhas do texto (que não aparecem).
        let lines = max(1, table.rows.count + 1)
        let height = (rendered(table, in: textContainer).height + 2 * Self.tableMargin) / CGFloat(lines)
        lineFragmentRect.pointee.size.height = height
        lineFragmentUsedRect.pointee.size.height = height
        return true
    }

    /// Altura de uma linha de cerca (``` ou ~~~) que não mostra nada fora do cursor; nil nas outras linhas.
    private func fenceEdgeHeight(_ character: Int, _ glyphRange: NSRange) -> CGFloat? {
        guard let storage = textStorage, character < storage.length,
              storage.attribute(.cortexCodeBlock, at: character, effectiveRange: nil) != nil else { return nil }
        let ns = storage.string as NSString
        let line = ns.lineRange(for: NSRange(location: character, length: 0))
        let first = ns.character(at: character)
        guard first == 96 || first == 126 || first == 32 || first == 9 else { return nil }
        let text = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```") || text.hasPrefix("~~~") else { return nil }
        for index in line.location..<NSMaxRange(line) {
            let code = ns.character(at: index)
            if code != 10, code != 13, !hides(index) { return nil }
        }
        let style = storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle
        return (style?.paragraphSpacingBefore ?? 0) + (style?.paragraphSpacing ?? 0) + 6
    }

    // MARK: Esconder (largura zero)

    /// O caractere some na prévia: sintaxe marcada como `.hide` ou texto de uma tabela formatada.
    /// Quebras de linha e tabulações nunca: elas são do layout.
    func hides(_ character: Int) -> Bool {
        guard let storage = textStorage, character < storage.length, !isRevealed(character) else { return false }
        let code = (storage.string as NSString).character(at: character)
        guard code != 10, code != 13 else { return false }
        if tables().contains(where: { NSLocationInRange(character, $0.range) }) { return true }
        guard code != 9 else { return false }
        return storage.attribute(.cortexSyntax, at: character, effectiveRange: nil) as? String == SyntaxMark.hide.rawValue
    }

    /// Os escondidos viram caracteres de controle com largura zero (e não glifos nulos: um glifo nulo no
    /// começo de uma linha iria parar no fim da linha anterior, e a linha ganharia o recuo das quebradas).
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes charIndexes: UnsafePointer<Int>, font aFont: NSFont,
                       forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = textStorage, glyphRange.length > 0 else { return 0 }
        let ns = storage.string as NSString
        let count = glyphRange.length
        let span = NSRange(location: charIndexes[0], length: charIndexes[count - 1] - charIndexes[0] + 1)
        let tables = tables().filter { NSIntersectionRange($0.range, span).length > 0 }
        var changed: [NSLayoutManager.GlyphProperty]?
        var runRange = NSRange(location: NSNotFound, length: 0)
        var runHides = false
        for index in 0..<count {
            let character = charIndexes[index]
            guard character < storage.length, !isRevealed(character) else { continue }
            let code = ns.character(at: character)
            guard code != 10, code != 13 else { continue }
            var hide = false
            if !tables.isEmpty, tables.contains(where: { NSLocationInRange(character, $0.range) }) {
                hide = true  // tabela formatada: o texto todo some
            } else if code != 9 {
                if !NSLocationInRange(character, runRange) {
                    let value = storage.attribute(.cortexSyntax, at: character, effectiveRange: &runRange) as? String
                    runHides = value == SyntaxMark.hide.rawValue
                }
                hide = runHides
            }
            guard hide else { continue }
            if changed == nil { changed = Array(UnsafeBufferPointer(start: props, count: count)) }
            changed?[index] = .controlCharacter
        }
        guard let changed else { return 0 }
        changed.withUnsafeBufferPointer { buffer in
            setGlyphs(glyphs, properties: buffer.baseAddress!, characterIndexes: charIndexes, font: aFont,
                      forGlyphRange: glyphRange)
        }
        return count
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        hides(charIndex) ? .zeroAdvancement : action
    }

    // MARK: Desenhar no lugar da sintaxe

    /// Fundos: caixa dos blocos de código, pílula do código em linha e fundo tingido dos callouts.
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, let container = textContainers.first, glyphsToShow.length > 0 else {
            super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let ns = storage.string as NSString
        let chars = ns.paragraphRange(for: characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil))
        let whole = NSRange(location: 0, length: storage.length)
        let left = container.lineFragmentPadding
        let width = container.size.width - 2 * container.lineFragmentPadding

        var blocks = Set<Int>()
        storage.enumerateAttribute(.cortexCodeBlock, in: chars) { value, range, _ in
            guard value as? Bool == true else { return }
            var full = NSRange()
            _ = storage.attribute(.cortexCodeBlock, at: range.location, longestEffectiveRange: &full, in: whole)
            guard blocks.insert(full.location).inserted else { return }
            var rect = fragmentsRect(full)
            guard !rect.isNull else { return }
            // Sem o espaço antes da cerca de abertura e depois da de fechamento.
            let first = storage.attribute(.paragraphStyle, at: full.location, effectiveRange: nil) as? NSParagraphStyle
            let last = storage.attribute(.paragraphStyle, at: NSMaxRange(full) - 1, effectiveRange: nil) as? NSParagraphStyle
            let top = max(0, (first?.paragraphSpacingBefore ?? 0) - 7)  // 7 pt de respiro acima do nome da linguagem
            rect.origin.y += top
            rect.size.height -= top + (last?.paragraphSpacing ?? 0)
            // Dentro de uma lista a caixa começa recuada, junto com o texto do item.
            let shift = max(0, (first?.headIndent ?? MarkdownHighlighter.codeInset) - MarkdownHighlighter.codeInset)
            rect.origin.x = left + shift
            rect.size.width = width - shift
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 1).offsetBy(dx: origin.x, dy: origin.y),
                                    xRadius: 9, yRadius: 9)
            EditorTheme.codeFill.setFill()
            path.fill()
            EditorTheme.codeStroke.setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        storage.enumerateAttribute(.cortexSyntax, in: chars) { value, range, _ in
            guard value as? String == SyntaxMark.callout.rawValue else { return }
            let color = storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor ?? .systemBlue
            var rect = fragmentsRect(ns.paragraphRange(for: range))
            guard !rect.isNull else { return }
            let first = boundingRect(forGlyphRange: glyphRange(forCharacterRange: NSRange(location: range.location, length: 1),
                                                               actualCharacterRange: nil), in: container)
            rect.origin.x = first.minX
            rect.size.width = left + width - first.minX
            color.withAlphaComponent(0.09).setFill()
            rect.offsetBy(dx: origin.x, dy: origin.y).fill()
        }

        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)

        storage.enumerateAttribute(.cortexInlineCode, in: chars) { value, range, _ in
            guard value as? Bool == true else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let font = EditorTheme.monoFont
            let ns = storage.string as NSString
            // Uma pílula por linha, só do tamanho do código naquela linha (o código pode quebrar de linha).
            var glyph = glyphs.location
            while glyph < NSMaxRange(glyphs) {
                var line = NSRange(location: 0, length: 0)
                let fragment = self.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
                guard line.length > 0 else { break }
                var part = NSIntersectionRange(line, glyphs)
                glyph = NSMaxRange(line)
                // O espaço onde a linha quebrou não entra na pílula.
                while part.length > 1, NSMaxRange(part) == NSMaxRange(line), NSMaxRange(part) < NSMaxRange(glyphs),
                      ns.character(at: self.characterIndexForGlyph(at: NSMaxRange(part) - 1)) == 32 {
                    part.length -= 1
                }
                guard part.length > 0 else { continue }
                let rect = self.boundingRect(forGlyphRange: part, in: container)
                let baseline = fragment.minY + self.location(forGlyphAt: part.location).y
                let pill = NSRect(x: rect.minX + origin.x, y: baseline - font.ascender - 1.5 + origin.y,
                                  width: rect.width, height: font.ascender - font.descender + 3)
                EditorTheme.codeFill.setFill()
                NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
            }
        }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, let container = textContainers.first, glyphsToShow.length > 0 else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let ns = storage.string as NSString
        // Parágrafos inteiros: uma linha quebrada redesenhada sozinha também ganha a barra da citação.
        let chars = ns.paragraphRange(for: characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil))
        var skipped: [NSRange] = []
        storage.enumerateAttribute(.cortexSyntax, in: chars) { value, range, _ in
            guard let raw = value as? String, let mark = SyntaxMark(rawValue: raw), mark != .hide,
                  !isRevealed(range.location) else { return }
            draw(mark, characters: range, storage: storage, container: container, origin: origin)
            skipped.append(glyphRange(forCharacterRange: range, actualCharacterRange: nil))
        }
        storage.enumerateAttribute(.cortexCheckbox, in: chars) { value, range, _ in
            guard let checked = value as? Bool, !isRevealed(range.location) else { return }
            drawCheckbox(checked, characters: range, storage: storage, container: container, origin: origin)
            skipped.append(glyphRange(forCharacterRange: range, actualCharacterRange: nil))
        }
        // O resto dos glifos, pulando os que foram trocados por desenho.
        var cursor = glyphsToShow.location
        let end = NSMaxRange(glyphsToShow)
        for skip in skipped.sorted(by: { $0.location < $1.location }) {
            let start = min(max(skip.location, glyphsToShow.location), end)
            if start > cursor { super.drawGlyphs(forGlyphRange: NSRange(location: cursor, length: start - cursor), at: origin) }
            cursor = max(cursor, min(NSMaxRange(skip), end))
        }
        if cursor < end { super.drawGlyphs(forGlyphRange: NSRange(location: cursor, length: end - cursor), at: origin) }

        // Tabelas formatadas, no espaço reservado na primeira linha de cada uma.
        for table in tables() where NSIntersectionRange(table.range, chars).length > 0 && !isRevealed(table.range.location) {
            let glyph = glyphIndexForCharacter(at: table.firstLine.location)
            guard glyph < numberOfGlyphs else { continue }
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            rendered(table, in: container).draw(at: NSPoint(x: container.lineFragmentPadding + origin.x,
                                                            y: fragment.minY + Self.tableMargin + origin.y))
        }
    }

    private func draw(_ mark: SyntaxMark, characters range: NSRange, storage: NSTextStorage,
                      container: NSTextContainer, origin: NSPoint) {
        let ns = storage.string as NSString
        switch mark {
        case .hide, .invisible:
            return
        case .bullet:
            guard let (rect, baseline, font) = metrics(at: range.location, storage: storage, container: container) else { return }
            let diameter = max(5, (font.pointSize * 0.38).rounded())
            let center = NSPoint(x: rect.midX + origin.x, y: baseline - font.xHeight / 2 + origin.y)
            EditorTheme.accent.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                                        width: diameter, height: diameter)).fill()
        case .quote, .callout:
            let color = storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
                ?? .tertiaryLabelColor
            let paragraph = fragmentsRect(ns.paragraphRange(for: range))
            guard !paragraph.isNull else { return }
            (mark == .callout ? color : EditorTheme.accent.withAlphaComponent(0.6)).setFill()
            for index in range.location..<NSMaxRange(range) where ns.character(at: index) == 62 {  // `>`
                let glyph = glyphIndexForCharacter(at: index)
                let rect = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                NSRect(x: rect.minX + 1 + origin.x, y: paragraph.minY + origin.y, width: 3, height: paragraph.height).fill()
            }
        case .rule:
            let rect = fragmentsRect(range)
            guard !rect.isNull else { return }
            NSColor.separatorColor.setFill()
            NSRect(x: rect.minX + container.lineFragmentPadding + origin.x, y: (rect.midY + origin.y).rounded(),
                   width: rect.width - 2 * container.lineFragmentPadding, height: 1).fill()
        }
    }

    private func drawCheckbox(_ checked: Bool, characters range: NSRange, storage: NSTextStorage,
                              container: NSTextContainer, origin: NSPoint) {
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0, let (_, baseline, _) = metrics(at: range.location, storage: storage, container: container)
        else { return }
        let font = EditorTheme.bodyFont
        let rect = boundingRect(forGlyphRange: glyphs, in: container)
        guard let image = symbol(checked ? "checkmark.circle.fill" : "circle", size: font.pointSize * 1.1,
                                 colors: checked ? [.white, EditorTheme.accent] : [.secondaryLabelColor]) else { return }
        let size = image.size
        let frame = NSRect(x: rect.midX - size.width / 2 + origin.x, y: baseline - font.capHeight / 2 - size.height / 2 + origin.y,
                           width: size.width, height: size.height)
        image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// Retângulo do glifo do caractere, linha de base (no sistema do contêiner) e fonte.
    private func metrics(at index: Int, storage: NSTextStorage, container: NSTextContainer) -> (NSRect, CGFloat, NSFont)? {
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph < numberOfGlyphs else { return nil }
        let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let rect = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont ?? EditorTheme.bodyFont
        return (rect, fragment.minY + location(forGlyphAt: glyph).y, font)
    }

    /// União das linhas (fragmentos) onde esses caracteres estão.
    private func fragmentsRect(_ range: NSRange) -> NSRect {
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = NSRect.null
        guard glyphs.length > 0 else { return rect }
        enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in rect = rect.union(fragment) }
        return rect
    }

    private func symbol(_ name: String, size: CGFloat, colors: [NSColor]) -> NSImage? {
        let key = "\(name)|\(size)|\(colors.map(\.hash))"
        if let cached = symbolCache[key] { return cached }
        let configuration = NSImage.SymbolConfiguration(pointSize: size * 0.95, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: colors))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        symbolCache[key] = image
        return image
    }
}
