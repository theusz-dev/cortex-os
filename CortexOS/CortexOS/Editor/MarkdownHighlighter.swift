import AppKit

nonisolated extension NSAttributedString.Key {
    /// `EditorLink` de um `[[wikilink]]`, `![[embed]]`, `[texto](url)` ou URL solta.
    static let cortexLink = NSAttributedString.Key("cortexLink")
    /// `[ ]`/`[x]` de uma tarefa: `true` se marcada.
    static let cortexCheckbox = NSAttributedString.Key("cortexCheckbox")
    /// Estado de bloco (cerca de código, citação) no começo da linha: ver `BlockState.key`.
    static let cortexBlock = NSAttributedString.Key("cortexBlock")
    /// Sintaxe que a prévia ao vivo esconde ou troca por um desenho fora da linha do cursor:
    /// ver `SyntaxMark` e `LivePreviewLayoutManager`. Só visual: o texto não muda.
    static let cortexSyntax = NSAttributedString.Key("cortexSyntax")
    /// Linha de um bloco de código cercado (as cercas incluídas): a prévia desenha uma caixa atrás do bloco.
    static let cortexCodeBlock = NSAttributedString.Key("cortexCodeBlock")
    /// `código em linha` inteiro (com as crases): a prévia desenha uma pílula atrás dele.
    static let cortexInlineCode = NSAttributedString.Key("cortexInlineCode")
}

/// O que a prévia ao vivo faz com um trecho de sintaxe quando o cursor não está na linha.
nonisolated enum SyntaxMark: String, Sendable {
    /// Some (`#`, `**`, `[[`, `]]`…): o texto em volta se junta.
    case hide
    /// Continua ocupando o lugar, mas não é pintado (as crases do código em linha: viram a borda da pílula).
    case invisible
    /// O `-` de uma lista vira uma bolinha.
    case bullet
    /// Os `>` de uma citação viram uma barra vertical.
    case quote
    /// Os `>` de um callout viram uma barra na cor do tipo, com fundo tingido.
    case callout
    /// `---` vira uma linha horizontal.
    case rule
}

/// Destino de um link do editor.
nonisolated final class EditorLink: NSObject, @unchecked Sendable {
    let wikilink: Wikilink?
    /// Caminho no vault (`nil`: nota inexistente ou link externo).
    let target: String?
    /// Link externo (http, https, mailto).
    let url: URL?

    init(wikilink: Wikilink?, target: String?, url: URL?) {
        self.wikilink = wikilink
        self.target = target
        self.url = url
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? EditorLink else { return false }
        return other.target == target && other.url == url && other.wikilink?.linkpath == wikilink?.linkpath
            && other.wikilink?.subpath == wikilink?.subpath && other.wikilink?.isEmbed == wikilink?.isEmbed
    }

    override var hash: Int { (target ?? url?.absoluteString ?? "").hashValue }
}

/// Em que bloco uma linha começa: dentro de uma cerca de código ou de uma citação (com o tipo do callout).
nonisolated enum BlockState: Equatable, Sendable {
    case normal
    /// `indent`: espaços antes da cerca de abertura (cerca dentro de lista); as linhas de código os perdem na tela.
    case fence(marker: UInt16, count: Int, indent: Int = 0)
    case quote(callout: String?)

    /// Guardado como atributo da linha; comparar chaves diz se as linhas seguintes precisam de novo realce.
    var key: String {
        switch self {
        case .normal: "n"
        case .fence(let marker, let count, let indent):
            "f\(marker == 96 ? "`" : "~")\(count)" + (indent > 0 ? ":\(indent)" : "")
        case .quote(let callout): "q:" + (callout ?? "")
        }
    }

    init?(key: String) {
        if key == "n" { self = .normal; return }
        if key.hasPrefix("q:") {
            let callout = String(key.dropFirst(2))
            self = .quote(callout: callout.isEmpty ? nil : callout)
            return
        }
        let parts = key.dropFirst(2).split(separator: ":", omittingEmptySubsequences: false)
        guard key.hasPrefix("f"), key.count >= 3, let count = Int(parts[0]) else { return nil }
        let indent = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        self = .fence(marker: key.dropFirst().first == "`" ? 96 : 126, count: count, indent: indent)
    }
}

/// Realce do Markdown no editor: títulos maiores, negrito, código… Os símbolos ficam esmaecidos e marcados
/// com `.cortexSyntax`, para a prévia ao vivo escondê-los fora da linha do cursor.
///
/// A cada edição só o parágrafo editado é refeito (mais a linha seguinte). As linhas depois dele só
/// são refeitas se o estado de bloco mudou (abriu ou fechou uma cerca ```, mudou o tipo de um callout),
/// e param assim que o estado volta a coincidir com o que já estava gravado nelas.
nonisolated final class MarkdownHighlighter: NSObject, NSTextStorageDelegate, @unchecked Sendable {
    var path: String
    var resolver: LinkResolver
    var isEditable: Bool
    /// Linhas refeitas na última edição (para os testes).
    private(set) var lastRestyledLines = 0

    let bodyFont = EditorTheme.bodyFont
    let monoFont = EditorTheme.monoFont
    private let headingFonts = EditorTheme.headingFonts
    private let bodyParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.paragraphSpacing = 3
        return style
    }()
    /// Recuo do texto dentro da caixa do bloco de código.
    static let codeInset: CGFloat = 16
    private let codeParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.firstLineHeadIndent = MarkdownHighlighter.codeInset
        style.headIndent = MarkdownHighlighter.codeInset
        style.tailIndent = -MarkdownHighlighter.codeInset
        return style
    }()
    /// A cerca de abertura e a de fechamento afastam a caixa do texto em volta.
    private let codeOpenParagraph = MarkdownHighlighter.codeStyle(before: 8, after: 0)
    private let codeCloseParagraph = MarkdownHighlighter.codeStyle(before: 0, after: 8)
    private let checkboxFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)

    /// Bloco de código dentro de uma lista: a caixa começa alinhada ao texto do item, não na margem.
    private func listIndented(_ style: NSParagraphStyle, _ indent: Int) -> NSParagraphStyle {
        guard indent > 0, let copy = style.mutableCopy() as? NSMutableParagraphStyle else { return style }
        let unit = ("- " as NSString).size(withAttributes: [.font: bodyFont]).width / 2
        copy.headIndent += CGFloat(indent) * unit
        copy.firstLineHeadIndent += CGFloat(indent) * unit
        return copy
    }

    private static func codeStyle(before: CGFloat, after: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.firstLineHeadIndent = codeInset
        style.headIndent = codeInset
        style.tailIndent = -codeInset
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        return style
    }
    private let codeMarkerFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
    private let backtickFont = NSFont.monospacedSystemFont(ofSize: 8, weight: .regular)
    private let headingParagraphs: [NSParagraphStyle] = (1...6).map { level in
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        style.paragraphSpacingBefore = level <= 2 ? 14 : 8
        style.paragraphSpacing = 6
        return style
    }
    private var traitCache: [String: NSFont] = [:]

    private let markerColor = NSColor.tertiaryLabelColor
    private let highlightBackground = NSColor.systemYellow.withAlphaComponent(0.3)
    private let unresolvedColor = NSColor.systemRed.withAlphaComponent(0.75)

    init(path: String, resolver: LinkResolver, isEditable: Bool) {
        self.path = path
        self.resolver = resolver
        self.isEditable = isEditable
    }

    // MARK: Entrada

    /// Realce completo (ao abrir a nota ou quando o conjunto de arquivos muda).
    func highlightAll(_ storage: NSTextStorage) {
        let ns = storage.string as NSString
        storage.beginEditing()
        var position = 0
        var state = BlockState.normal
        var lines = 0
        while position < ns.length {
            let line = ns.lineRange(for: NSRange(location: position, length: 0))
            state = styleLine(storage, ns, line, state)
            position = NSMaxRange(line)
            lines += 1
        }
        storage.endEditing()
        lastRestyledLines = lines
    }

    /// Chamado pelo `NSTextStorage` antes de avisar o layout: aqui o atributo pode mudar.
    /// Tem que ser o `didProcessEditing`: no `willProcessEditing`, mudar atributos fora do trecho digitado
    /// faz o NSTextView levar o cursor para o fim desse trecho a cada tecla.
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        restyle(textStorage, editedRange: editedRange)
    }

    func restyle(_ storage: NSTextStorage, editedRange: NSRange) {
        let ns = storage.string as NSString
        let length = ns.length
        guard length > 0 else { return }
        let safe = NSRange(location: min(editedRange.location, length),
                           length: max(0, min(NSMaxRange(editedRange), length) - min(editedRange.location, length)))
        var range = ns.paragraphRange(for: safe)
        // A linha seguinte também: a quebra de linha original pode ter passado para ela.
        if NSMaxRange(range) < length {
            range = NSUnionRange(range, ns.lineRange(for: NSRange(location: NSMaxRange(range), length: 0)))
        }
        var position = range.location
        var state = state(before: position, storage, ns)
        var lines = 0
        while position < length {
            let line = ns.lineRange(for: NSRange(location: position, length: 0))
            if position >= NSMaxRange(range),
               storage.attribute(.cortexBlock, at: position, effectiveRange: nil) as? String == state.key {
                break
            }
            state = styleLine(storage, ns, line, state)
            position = NSMaxRange(line)
            lines += 1
        }
        lastRestyledLines = lines
    }

    // MARK: Estado de bloco

    private func state(before lineStart: Int, _ storage: NSTextStorage, _ ns: NSString) -> BlockState {
        guard lineStart > 0 else { return .normal }
        let previous = ns.lineRange(for: NSRange(location: lineStart - 1, length: 0))
        if let key = storage.attribute(.cortexBlock, at: previous.location, effectiveRange: nil) as? String,
           let stored = BlockState(key: key) {
            return analyze(content(of: previous, ns), stored).next
        }
        // Texto ainda sem realce: refaz o estado desde o começo (só acontece em testes).
        var state = BlockState.normal
        var position = 0
        while position < lineStart {
            let line = ns.lineRange(for: NSRange(location: position, length: 0))
            state = analyze(content(of: line, ns), state).next
            position = NSMaxRange(line)
        }
        return state
    }

    private func content(of line: NSRange, _ ns: NSString) -> NSString {
        ns.substring(with: contentRange(of: line, ns)) as NSString
    }

    private func contentRange(of line: NSRange, _ ns: NSString) -> NSRange {
        var end = NSMaxRange(line)
        while end > line.location, ns.character(at: end - 1) == 10 || ns.character(at: end - 1) == 13 { end -= 1 }
        return NSRange(location: line.location, length: end - line.location)
    }

    // MARK: Análise de uma linha

    struct LineAnalysis {
        enum Kind { case fenceMarker, code, rule, text }
        var kind: Kind = .text
        var next: BlockState = .normal
        var quotePrefix = 0
        var callout: String?
        var isCalloutHeader = false
        var calloutTitle = NSRange(location: NSNotFound, length: 0)
        var headingLevel = 0
        var headingMarker = NSRange(location: NSNotFound, length: 0)
        /// `## ` inteiro (os `#` e os espaços depois deles), que a prévia esconde.
        var headingSyntax = NSRange(location: NSNotFound, length: 0)
        /// `[!tipo]` do cabeçalho do callout e o espaço depois (só quando há título depois dele).
        var calloutMarker = NSRange(location: NSNotFound, length: 0)
        var listMarker = NSRange(location: NSNotFound, length: 0)
        var checkbox = NSRange(location: NSNotFound, length: 0)
        var checked = false
    }

    private static let quoteRegex = try! NSRegularExpression(pattern: #"^(?:[ \t]{0,3}>[ \t]?)+"#)
    private static let calloutRegex = try! NSRegularExpression(pattern: #"^\[!([A-Za-z0-9_-]+)\][+-]?"#)
    private static let headingRegex = try! NSRegularExpression(pattern: #"^[ \t]{0,3}(#{1,6})(?:[ \t]+|$)"#)
    private static let listRegex = try! NSRegularExpression(pattern: #"^[ \t]*(?:[-*+]|\d{1,9}[.)])(?:[ \t]+|$)"#)
    private static let checkboxRegex = try! NSRegularExpression(pattern: #"^\[([^\]\n])\](?=[ \t]|$)"#)
    private static let ruleRegex = try! NSRegularExpression(pattern: #"^[ \t]{0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)

    func analyze(_ line: NSString, _ state: BlockState) -> LineAnalysis {
        var result = LineAnalysis()
        let length = line.length
        if case .fence(let marker, let count, _) = state {
            if let run = Self.fenceRun(line), run.marker == marker, run.count >= count, run.restIsBlank {
                result.kind = .fenceMarker
                result.next = .normal
            } else {
                result.kind = .code
                result.next = state
            }
            return result
        }
        if let run = Self.fenceRun(line), run.count >= 3, !(run.marker == 96 && run.restHasBacktick) {
            result.kind = .fenceMarker
            result.next = .fence(marker: run.marker, count: run.count, indent: run.indent)
            return result
        }
        let whole = NSRange(location: 0, length: length)
        if Self.ruleRegex.firstMatch(in: line as String, range: whole) != nil {
            result.kind = .rule
            return result
        }
        var offset = 0
        if let quote = Self.quoteRegex.firstMatch(in: line as String, range: whole) {
            offset = quote.range.length
            result.quotePrefix = offset
            if case .quote(let callout) = state {
                result.callout = callout
            } else if let header = Self.calloutRegex.firstMatch(
                in: line as String, range: NSRange(location: offset, length: length - offset)) {
                result.callout = line.substring(with: header.range(at: 1)).lowercased()
                result.isCalloutHeader = true
                result.calloutTitle = NSRange(location: offset, length: length - offset)
                var end = NSMaxRange(header.range)
                while end < length, line.character(at: end) == 32 || line.character(at: end) == 9 { end += 1 }
                if end < length { result.calloutMarker = NSRange(location: offset, length: end - offset) }
            }
            result.next = .quote(callout: result.callout)
        }
        let rest = NSRange(location: offset, length: length - offset)
        if let heading = Self.headingRegex.firstMatch(in: line as String, range: rest) {
            result.headingLevel = heading.range(at: 1).length
            result.headingMarker = heading.range(at: 1)
            result.headingSyntax = NSRange(location: heading.range(at: 1).location,
                                           length: NSMaxRange(heading.range) - heading.range(at: 1).location)
        } else if let list = Self.listRegex.firstMatch(in: line as String, range: rest) {
            result.listMarker = list.range
            let afterList = NSRange(location: NSMaxRange(list.range), length: length - NSMaxRange(list.range))
            if let box = Self.checkboxRegex.firstMatch(in: line as String, range: afterList) {
                result.checkbox = box.range
                result.checked = line.substring(with: box.range(at: 1)) != " "
            }
        }
        return result
    }

    /// Sequência de ``` ou ~~~ no começo da linha (depois do recuo), como no índice.
    private static func fenceRun(_ line: NSString) -> (marker: UInt16, count: Int, indent: Int, restIsBlank: Bool, restHasBacktick: Bool)? {
        let length = line.length
        var index = 0
        while index < length, line.character(at: index) == 32 || line.character(at: index) == 9 { index += 1 }
        guard index < length else { return nil }
        let marker = line.character(at: index)
        guard marker == 96 || marker == 126 else { return nil }
        var end = index
        while end < length, line.character(at: end) == marker { end += 1 }
        var blank = true
        var backtick = false
        var position = end
        while position < length {
            let char = line.character(at: position)
            if char != 32 && char != 9 { blank = false }
            if char == 96 { backtick = true }
            position += 1
        }
        return (marker, end - index, index, blank, backtick)
    }

    // MARK: Estilo de uma linha

    @discardableResult
    private func styleLine(_ storage: NSTextStorage, _ ns: NSString, _ line: NSRange, _ state: BlockState) -> BlockState {
        let contentRange = contentRange(of: line, ns)
        let text = ns.substring(with: contentRange) as NSString
        let analysis = analyze(text, state)
        let base = contentRange.location

        var attributes: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: bodyParagraph,
            .cortexBlock: state.key,
        ]
        switch analysis.kind {
        case .fenceMarker:
            // A cerca vira a borda da caixa: as crases somem e fica só o nome da linguagem, pequeno.
            attributes[.font] = codeMarkerFont
            attributes[.foregroundColor] = NSColor.secondaryLabelColor
            if case .fence(_, _, let indent) = state {
                attributes[.paragraphStyle] = listIndented(codeCloseParagraph, indent)
            } else {
                attributes[.paragraphStyle] = listIndented(codeOpenParagraph, Self.fenceRun(text)?.indent ?? 0)
            }
            attributes[.cortexCodeBlock] = true
            storage.setAttributes(attributes, range: line)
            if let run = Self.fenceRun(text) {
                var end = 0
                while end < text.length, [32, 9].contains(text.character(at: end)) { end += 1 }
                end += run.count
                while end < text.length, [32, 9].contains(text.character(at: end)) { end += 1 }
                storage.addAttributes([.cortexSyntax: SyntaxMark.hide.rawValue, .foregroundColor: markerColor],
                                      range: NSRange(location: base, length: end))
            }
            return analysis.next
        case .code:
            attributes[.font] = monoFont
            if case .fence(_, _, let indent) = state {
                attributes[.paragraphStyle] = listIndented(codeParagraph, indent)
            } else {
                attributes[.paragraphStyle] = codeParagraph
            }
            attributes[.cortexCodeBlock] = true
            storage.setAttributes(attributes, range: line)
            // Cerca dentro de uma lista: o recuo da lista não faz parte do código.
            if case .fence(_, _, let indent) = state, indent > 0 {
                var end = 0
                while end < min(indent, text.length), [32, 9].contains(text.character(at: end)) { end += 1 }
                if end > 0 {
                    storage.addAttribute(.cortexSyntax, value: SyntaxMark.hide.rawValue, range: NSRange(location: base, length: end))
                }
            }
            return analysis.next
        case .rule:
            attributes[.foregroundColor] = markerColor
            storage.setAttributes(attributes, range: line)
            if contentRange.length > 0 { storage.addAttribute(.cortexSyntax, value: SyntaxMark.rule.rawValue, range: contentRange) }
            return analysis.next
        case .text:
            break
        }
        if analysis.headingLevel > 0 {
            attributes[.font] = headingFonts[analysis.headingLevel - 1]
            attributes[.paragraphStyle] = headingParagraphs[analysis.headingLevel - 1]
        }
        // Listas e citações: as linhas quebradas começam alinhadas ao texto, não ao marcador.
        if let indent = hangingIndent(text, analysis), let base = attributes[.paragraphStyle] as? NSParagraphStyle,
           let style = base.mutableCopy() as? NSMutableParagraphStyle {
            style.headIndent = indent
            attributes[.paragraphStyle] = style
        }
        storage.setAttributes(attributes, range: line)
        func shifted(_ range: NSRange) -> NSRange { NSRange(location: base + range.location, length: range.length) }

        // Citação e callout: os `>` (e o cabeçalho do callout) na cor do tipo.
        if analysis.quotePrefix > 0 {
            let color = analysis.callout.map(Self.calloutColor) ?? markerColor
            let mark: SyntaxMark = analysis.callout == nil ? .quote : .callout
            storage.addAttributes([.foregroundColor: color, .cortexSyntax: mark.rawValue],
                                  range: NSRange(location: base, length: analysis.quotePrefix))
            if analysis.isCalloutHeader {
                let title = shifted(analysis.calloutTitle)
                storage.addAttribute(.foregroundColor, value: color, range: title)
                applyTrait(.bold, storage, title)
                if analysis.calloutMarker.location != NSNotFound {
                    let marker = shifted(analysis.calloutMarker)
                    storage.addAttributes([.foregroundColor: markerColor, .cortexSyntax: SyntaxMark.hide.rawValue], range: marker)
                }
            } else if analysis.callout == nil {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                                     range: NSRange(location: base + analysis.quotePrefix,
                                                    length: contentRange.length - analysis.quotePrefix))
            }
        }
        if analysis.headingLevel > 0 {
            storage.addAttribute(.foregroundColor, value: markerColor, range: shifted(analysis.headingMarker))
            storage.addAttribute(.cortexSyntax, value: SyntaxMark.hide.rawValue, range: shifted(analysis.headingSyntax))
        }
        if analysis.listMarker.location != NSNotFound {
            let marker = shifted(analysis.listMarker)
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: marker)
            // O recuo fica (ele dá o nível da lista); só o `-` (e os espaços depois dele, numa tarefa) muda.
            var bullet = marker.location
            while bullet < NSMaxRange(marker), [32, 9].contains(ns.character(at: bullet)) { bullet += 1 }
            if bullet < NSMaxRange(marker), [45, 42, 43].contains(ns.character(at: bullet)) {
                if analysis.checkbox.location != NSNotFound {
                    // Invisível e não escondido: um glifo nulo no começo da linha faria o TextKit tratar a
                    // linha como continuação (com o recuo das linhas quebradas).
                    storage.addAttribute(.cortexSyntax, value: SyntaxMark.invisible.rawValue,
                                         range: NSRange(location: bullet, length: 1))
                } else {
                    // O ponto desenhado ganha um respiro antes do texto (o espaço da serifada é estreito).
                    storage.addAttributes([.cortexSyntax: SyntaxMark.bullet.rawValue, .kern: Self.bulletKern],
                                          range: NSRange(location: bullet, length: 1))
                }
            }
        }
        if analysis.checkbox.location != NSNotFound {
            let box = shifted(analysis.checkbox)
            var boxAttributes: [NSAttributedString.Key: Any] = [
                .foregroundColor: EditorTheme.accent,
                .cortexCheckbox: analysis.checked,
                .font: checkboxFont,
            ]
            if isEditable {
                boxAttributes[.cursor] = NSCursor.pointingHand
                boxAttributes[.toolTip] = analysis.checked ? "Desmarcar" : "Marcar como feita"
            }
            storage.addAttributes(boxAttributes, range: box)
            if analysis.checked {
                let rest = NSRange(location: NSMaxRange(box), length: NSMaxRange(contentRange) - NSMaxRange(box))
                storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor,
                                       .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: rest)
            }
        }
        styleInline(storage, text, base: base)
        return analysis.next
    }

    /// Largura do prefixo (`> `, recuo e marcador da lista) como aparece fora da linha do cursor.
    private static let bulletKern: CGFloat = 4

    private func hangingIndent(_ text: NSString, _ analysis: LineAnalysis) -> CGFloat? {
        func measure(_ string: String, _ font: NSFont) -> CGFloat {
            (string as NSString).size(withAttributes: [.font: font]).width
        }
        var width: CGFloat = 0
        if analysis.quotePrefix > 0 { width += measure(text.substring(to: analysis.quotePrefix), bodyFont) }
        if analysis.listMarker.location != NSNotFound {
            let marker = text.substring(with: analysis.listMarker)
            if analysis.checkbox.location != NSNotFound {
                width += measure(marker, bodyFont) + measure("[ ]", checkboxFont) + measure(" ", bodyFont)
            } else {
                width += measure(marker, bodyFont)
                if marker.contains(where: { "-*+".contains($0) }) { width += Self.bulletKern }
            }
        }
        return width > 0 ? width.rounded() : nil
    }

    // MARK: Dentro da linha

    private static let boldStars = try! NSRegularExpression(pattern: #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#)
    private static let boldUnderscores = try! NSRegularExpression(pattern: #"(?<![\w_])__(?=\S)(.+?)(?<=\S)__(?![\w_])"#)
    private static let italicStar = try! NSRegularExpression(pattern: #"(?<![\*\w\\])\*(?![\s\*])(.+?)(?<![\s\*\\])\*(?!\*)"#)
    private static let italicUnderscore = try! NSRegularExpression(pattern: #"(?<![\w_\\])_(?![\s_])(.+?)(?<![\s_\\])_(?![\w_])"#)
    private static let highlight = try! NSRegularExpression(pattern: #"==(?=\S)(.+?)(?<=\S)=="#)
    private static let strike = try! NSRegularExpression(pattern: #"~~(?=\S)(.+?)(?<=\S)~~"#)
    private static let tag = try! NSRegularExpression(pattern: #"(?<![\w#&/\\])#[\p{L}\p{N}_/-]*[\p{L}_/-][\p{L}\p{N}_/-]*"#)
    private static let markdownLink = try! NSRegularExpression(pattern: #"(?<!!)\[([^\[\]]+)\]\(([^()\s]+)\)"#)
    private static let bareURL = try! NSRegularExpression(pattern: #"(?<![\w(<])https?://[^\s<>()\[\]]+[^\s<>()\[\].,;:!?'"]"#)
    private static let blockID = try! NSRegularExpression(pattern: #"(?<=\s)\^[A-Za-z0-9-]+\s*$"#)
    private static let comment = try! NSRegularExpression(pattern: #"%%.*?%%"#)

    private func styleInline(_ storage: NSTextStorage, _ line: NSString, base: Int) {
        let string = line as String
        let whole = NSRange(location: 0, length: line.length)
        guard whole.length > 0 else { return }
        func shifted(_ range: NSRange) -> NSRange { NSRange(location: base + range.location, length: range.length) }
        func dim(_ range: NSRange) { storage.addAttribute(.foregroundColor, value: markerColor, range: shifted(range)) }
        /// Símbolo que a prévia ao vivo esconde fora da linha do cursor.
        func syntax(_ range: NSRange) {
            guard range.length > 0 else { return }
            storage.addAttributes([.foregroundColor: markerColor, .cortexSyntax: SyntaxMark.hide.rawValue], range: shifted(range))
        }

        // Trechos que a ênfase não atravessa: código em linha e links.
        let codeSpans = Self.codeSpans(line)
        let wikilinks = MarkdownScanner.scan(string).links
        let mdLinks = Self.markdownLink.matches(in: string, range: whole).filter { match in
            !codeSpans.contains { NSIntersectionRange($0.whole, match.range).length > 0 }
        }
        var protected = codeSpans.map(\.whole) + wikilinks.map(\.range) + mdLinks.map(\.range)
        let urls = Self.bareURL.matches(in: string, range: whole).map(\.range).filter { url in
            !protected.contains { NSIntersectionRange($0, url).length > 0 }
        }
        protected += urls
        func free(_ range: NSRange) -> Bool { !protected.contains { NSIntersectionRange($0, range).length > 0 } }
        /// Ênfase em volta de código ou link (`**`código`**`): basta os símbolos estarem fora deles.
        func freeMarkers(_ match: NSTextCheckingResult, _ width: Int) -> Bool {
            free(NSRange(location: match.range.location, length: width))
                && free(NSRange(location: NSMaxRange(match.range) - width, length: width))
        }

        for match in Self.boldStars.matches(in: string, range: whole) + Self.boldUnderscores.matches(in: string, range: whole)
        where freeMarkers(match, 2) {
            applyTrait(.bold, storage, shifted(match.range))
            syntax(NSRange(location: match.range.location, length: 2))
            syntax(NSRange(location: NSMaxRange(match.range) - 2, length: 2))
        }
        for match in Self.italicStar.matches(in: string, range: whole) + Self.italicUnderscore.matches(in: string, range: whole)
        where freeMarkers(match, 1) {
            applyTrait(.italic, storage, shifted(match.range))
            syntax(NSRange(location: match.range.location, length: 1))
            syntax(NSRange(location: NSMaxRange(match.range) - 1, length: 1))
        }
        for match in Self.highlight.matches(in: string, range: whole) where freeMarkers(match, 2) {
            storage.addAttribute(.backgroundColor, value: highlightBackground, range: shifted(match.range(at: 1)))
            syntax(NSRange(location: match.range.location, length: 2))
            syntax(NSRange(location: NSMaxRange(match.range) - 2, length: 2))
        }
        for match in Self.strike.matches(in: string, range: whole) where freeMarkers(match, 2) {
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: shifted(match.range(at: 1)))
            syntax(NSRange(location: match.range.location, length: 2))
            syntax(NSRange(location: NSMaxRange(match.range) - 2, length: 2))
        }
        for match in Self.tag.matches(in: string, range: whole) where free(match.range) {
            storage.addAttribute(.foregroundColor, value: EditorTheme.accent, range: shifted(match.range))
        }
        for match in Self.comment.matches(in: string, range: whole) where free(match.range) {
            dim(match.range)
        }
        for match in Self.blockID.matches(in: string, range: whole) where free(match.range) {
            syntax(match.range)
        }
        if line.hasPrefix("|") {
            var index = 0
            while index < line.length {
                if line.character(at: index) == 124 { dim(NSRange(location: index, length: 1)) }
                index += 1
            }
        }

        // Links por cima da ênfase.
        for link in wikilinks {
            let target = resolver.resolve(link.linkpath, from: path)
            let editorLink = EditorLink(wikilink: link, target: target, url: nil)
            var attributes: [NSAttributedString.Key: Any] = [.cortexLink: editorLink]
            if let target {
                attributes[.foregroundColor] = EditorTheme.accent
                attributes[.toolTip] = isEditable ? "\(target)\n⌘-clique para abrir" : target
                if !isEditable { attributes[.cursor] = NSCursor.pointingHand }
            } else {
                attributes[.foregroundColor] = unresolvedColor
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
                attributes[.underlineColor] = NSColor.systemRed.withAlphaComponent(0.5)
                attributes[.toolTip] = "Nota inexistente: \(link.linkpath). Nada é criado."
            }
            storage.addAttributes(attributes, range: shifted(link.range))
            // `[[Nome|apelido]]` mostra só o apelido, como no Obsidian.
            var open = link.isEmbed ? 3 : 2
            if link.alias != nil {
                let inner = NSRange(location: link.range.location + open, length: max(0, link.range.length - open - 2))
                let bar = line.range(of: "|", range: inner)
                if bar.location != NSNotFound { open = NSMaxRange(bar) - link.range.location }
            }
            syntax(NSRange(location: link.range.location, length: open))
            syntax(NSRange(location: NSMaxRange(link.range) - 2, length: 2))
        }
        for match in mdLinks {
            let address = line.substring(with: match.range(at: 2))
            let url = URL(string: address).flatMap { ["http", "https", "mailto"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: EditorTheme.accent]
            if let url {
                attributes[.cortexLink] = EditorLink(wikilink: nil, target: nil, url: url)
                attributes[.toolTip] = isEditable ? "\(address)\n⌘-clique para abrir" : address
                if !isEditable { attributes[.cursor] = NSCursor.pointingHand }
            }
            storage.addAttributes(attributes, range: shifted(match.range(at: 1)))
            syntax(NSRange(location: match.range.location, length: 1))
            syntax(NSRange(location: NSMaxRange(match.range(at: 1)), length: NSMaxRange(match.range) - NSMaxRange(match.range(at: 1))))
        }
        for range in urls {
            let address = line.substring(with: range)
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: EditorTheme.accent]
            if let url = URL(string: address) {
                attributes[.cortexLink] = EditorLink(wikilink: nil, target: nil, url: url)
                attributes[.toolTip] = isEditable ? "⌘-clique para abrir" : address
                if !isEditable { attributes[.cursor] = NSCursor.pointingHand }
            }
            storage.addAttributes(attributes, range: shifted(range))
        }

        // Código por último: fonte monoespaçada por cima de tudo.
        // As crases ficam pequenas e invisíveis fora da linha do cursor: viram a margem da pílula.
        for span in codeSpans {
            storage.addAttributes([.font: monoFont, .foregroundColor: NSColor.textColor, .cortexInlineCode: true],
                                  range: shifted(span.whole))
            storage.removeAttribute(.strikethroughStyle, range: shifted(span.whole))
            for ticks in [NSRange(location: span.whole.location, length: span.inner.location - span.whole.location),
                          NSRange(location: NSMaxRange(span.inner), length: NSMaxRange(span.whole) - NSMaxRange(span.inner))]
            where ticks.length > 0 {
                storage.addAttributes([.font: backtickFont, .foregroundColor: markerColor,
                                       .cortexSyntax: SyntaxMark.invisible.rawValue], range: shifted(ticks))
            }
            // ``a `b` c``: o espaço logo depois e logo antes das crases não faz parte do código.
            if span.inner.length >= 3, line.character(at: span.inner.location) == 32,
               line.character(at: NSMaxRange(span.inner) - 1) == 32,
               line.substring(with: span.inner).contains(where: { $0 != " " }) {
                for space in [span.inner.location, NSMaxRange(span.inner) - 1] {
                    storage.addAttribute(.cortexSyntax, value: SyntaxMark.hide.rawValue, range: shifted(NSRange(location: space, length: 1)))
                }
            }
        }
    }

    /// Texto de uma célula de tabela formatado como na prévia: estilos de linha aplicados e a sintaxe
    /// escondida removida (é só para desenhar; nunca volta para o texto da nota).
    func renderedInline(_ text: String, font baseFont: NSFont) -> NSAttributedString {
        let storage = NSTextStorage(string: text, attributes: [.font: baseFont, .foregroundColor: NSColor.textColor])
        styleInline(storage, text as NSString, base: 0)
        let result = NSMutableAttributedString()
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
            let mark = (attributes[.cortexSyntax] as? String).flatMap(SyntaxMark.init(rawValue:))
            guard mark != .hide && mark != .invisible else { return }
            var kept = attributes
            for key in [NSAttributedString.Key.cortexSyntax, .cortexLink, .cortexInlineCode, .toolTip, .cursor] { kept[key] = nil }
            if let font = kept[.font] as? NSFont, font.pointSize > 0, !font.isFixedPitch {
                // Mantém negrito e itálico, no tamanho pedido.
                kept[.font] = NSFont(descriptor: font.fontDescriptor, size: baseFont.pointSize) ?? font
            } else if kept[.font] is NSFont {
                kept[.font] = NSFont.monospacedSystemFont(ofSize: baseFont.pointSize - 1.5, weight: .regular)
                if attributes[.cortexInlineCode] != nil { kept[.backgroundColor] = EditorTheme.codeFill }
            }
            result.append(NSAttributedString(string: storage.attributedSubstring(from: range).string, attributes: kept))
        }
        return result
    }

    /// `código em linha`: sequência de crases fechada por outra com o mesmo tamanho.
    static func codeSpans(_ line: NSString) -> [(whole: NSRange, inner: NSRange)] {
        var spans: [(NSRange, NSRange)] = []
        let length = line.length
        var index = 0
        while index < length {
            guard line.character(at: index) == 96 else { index += 1; continue }
            var runEnd = index
            while runEnd < length, line.character(at: runEnd) == 96 { runEnd += 1 }
            let run = runEnd - index
            var search = runEnd
            var closed = false
            while search < length {
                if line.character(at: search) == 96 {
                    var end = search
                    while end < length, line.character(at: end) == 96 { end += 1 }
                    if end - search == run {
                        spans.append((NSRange(location: index, length: end - index),
                                       NSRange(location: runEnd, length: search - runEnd)))
                        index = end
                        closed = true
                        break
                    }
                    search = end
                } else {
                    search += 1
                }
            }
            if !closed { index = runEnd }
        }
        return spans
    }

    // MARK: Fontes e cores

    private enum Trait { case bold, italic }

    private func applyTrait(_ trait: Trait, _ storage: NSTextStorage, _ range: NSRange) {
        storage.enumerateAttribute(.font, in: range) { value, run, _ in
            guard let font = value as? NSFont else { return }
            storage.addAttribute(.font, value: converted(font, trait), range: run)
        }
    }

    private func converted(_ font: NSFont, _ trait: Trait) -> NSFont {
        let key = "\(font.fontName)|\(font.pointSize)|\(trait)"
        if let cached = traitCache[key] { return cached }
        let symbolic: NSFontDescriptor.SymbolicTraits = trait == .bold ? .bold : .italic
        let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(symbolic))
        let result = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
        traitCache[key] = result
        return result
    }

    /// Cores dos callouts por tipo, como no Obsidian.
    static func calloutColor(_ type: String) -> NSColor {
        switch type {
        case "abstract", "summary", "tldr", "tip", "hint", "important": .systemTeal
        case "success", "check", "done": .systemGreen
        case "question", "help", "faq", "warning", "caution", "attention": .systemOrange
        case "failure", "fail", "missing", "danger", "error", "bug": .systemRed
        case "example": .systemPurple
        case "quote", "cite": .systemGray
        default: .systemBlue
        }
    }
}
