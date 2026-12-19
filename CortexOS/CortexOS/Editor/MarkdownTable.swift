import AppKit

/// Uma tabela Markdown (GFM) no texto do editor: linhas seguidas que começam com `|`, sendo a segunda
/// a linha de separação (`|---|:-:|`). Só a prévia ao vivo usa isto, para desenhar a tabela formatada.
nonisolated struct MarkdownTable: Equatable, Sendable {
    /// Linhas inteiras da tabela, com a quebra da última.
    let range: NSRange
    /// A primeira linha (cabeçalho), com a quebra: é ela que ganha a altura da tabela desenhada.
    let firstLine: NSRange
    let source: String
    /// Células por linha, sem a linha de separação. A primeira é o cabeçalho.
    let rows: [[String]]
    let alignments: [NSTextAlignment]

    func alignment(_ column: Int) -> NSTextAlignment {
        alignments.indices.contains(column) ? alignments[column] : .natural
    }

    private static let delimiterRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*\|?[ \t]*:?-+:?[ \t]*(\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$"#)

    /// Todas as tabelas do texto. `isCode` diz se a linha que começa nesse deslocamento está num bloco de código.
    static func find(in ns: NSString, isCode: (Int) -> Bool) -> [MarkdownTable] {
        var tables: [MarkdownTable] = []
        var group: [NSRange] = []
        func flush() {
            defer { group = [] }
            guard group.count >= 2, isDelimiter(content(group[1], ns)) else { return }
            let range = NSRange(location: group[0].location, length: NSMaxRange(group.last!) - group[0].location)
            let lines = group.map { content($0, ns) }
            let header = cells(lines[0])
            let alignments = cells(lines[1]).map { cell -> NSTextAlignment in
                let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
                return left && right ? .center : right ? .right : .natural
            }
            let rows = [header] + lines.dropFirst(2).map(cells)
            tables.append(MarkdownTable(range: range, firstLine: group[0], source: ns.substring(with: range),
                                        rows: rows, alignments: alignments))
        }
        var position = 0
        while position < ns.length {
            let line = ns.lineRange(for: NSRange(location: position, length: 0))
            if startsWithPipe(content(line, ns)) && !isCode(line.location) {
                group.append(line)
            } else {
                flush()
            }
            position = NSMaxRange(line)
        }
        flush()
        return tables
    }

    static func isDelimiter(_ line: String) -> Bool {
        delimiterRegex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
            && line.contains("-")
    }

    /// Células de uma linha: separa nos `|` sem barra invertida antes; tira os `|` das pontas e os espaços.
    static func cells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") && !text.hasSuffix("\\|") { text.removeLast() }
        var cells: [String] = []
        var current = ""
        var previous: Character?
        for character in text {
            if character == "|" && previous != "\\" {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
            previous = character
        }
        cells.append(current)
        // `\|` dentro de uma célula (comum em `[[Nota\|apelido]]`) é um `|` de verdade.
        return cells.map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: "|") }
    }

    private static func startsWithPipe(_ line: String) -> Bool {
        var spaces = 0
        for character in line {
            if character == " " { spaces += 1; if spaces > 3 { return false }; continue }
            return character == "|"
        }
        return false
    }

    private static func content(_ line: NSRange, _ ns: NSString) -> String {
        var end = NSMaxRange(line)
        while end > line.location, [10, 13].contains(ns.character(at: end - 1)) { end -= 1 }
        return ns.substring(with: NSRange(location: line.location, length: end - line.location))
    }
}

/// A tabela formatada, montada com `NSTextTable` num texto à parte (só para desenhar).
nonisolated final class RenderedTable: @unchecked Sendable {
    private let storage: NSTextStorage
    private let manager = NSLayoutManager()
    private let container: NSTextContainer
    let height: CGFloat

    init(_ table: MarkdownTable, width: CGFloat, render: (String) -> NSAttributedString) {
        let columns = max(1, table.rows.map(\.count).max() ?? 1)
        let cells: [[NSAttributedString]] = table.rows.enumerated().map { rowIndex, row in
            (0..<columns).map { column in
                let cell = NSMutableAttributedString(attributedString: render(column < row.count ? row[column] : ""))
                if rowIndex == 0 { Self.makeBold(cell) }
                return cell
            }
        }
        let widths = Self.columnWidths(cells, columns: columns, available: max(width, 40))
        let text = NSMutableAttributedString()
        let textTable = NSTextTable()
        textTable.numberOfColumns = columns
        textTable.layoutAlgorithm = .fixedLayoutAlgorithm
        textTable.collapsesBorders = true
        textTable.setContentWidth(widths.reduce(0, +), type: .absoluteValueType)
        for (rowIndex, row) in cells.enumerated() {
            for (column, content) in row.enumerated() {
                let block = NSTextTableBlock(table: textTable, startingRow: rowIndex, rowSpan: 1,
                                             startingColumn: column, columnSpan: 1)
                block.setWidth(1, type: .absoluteValueType, for: .border)
                block.setBorderColor(.separatorColor)
                block.setWidth(Self.horizontalPadding, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(Self.horizontalPadding, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .maxY)
                block.setValue(max(10, widths[column] - 2 * Self.horizontalPadding - 1), type: .absoluteValueType, for: .width)
                if rowIndex == 0 { block.backgroundColor = EditorTheme.tableHeaderFill }
                block.verticalAlignment = .topAlignment
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.alignment = table.alignment(column)
                style.lineSpacing = 2
                let cell = NSMutableAttributedString(attributedString: content)
                cell.append(NSAttributedString(string: "\n", attributes: [.font: EditorTheme.tableFont]))
                cell.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cell.length))
                text.append(cell)
            }
        }
        storage = NSTextStorage(attributedString: text)
        container = NSTextContainer(size: NSSize(width: max(width, 40), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        // Sem a linha extra depois da última quebra (ela fica abaixo da última célula).
        let extra = manager.extraLineFragmentRect
        height = ceil(extra.isEmpty ? manager.usedRect(for: container).maxY : extra.minY)
    }

    static let horizontalPadding: CGFloat = 10

    private static func makeBold(_ cell: NSMutableAttributedString) {
        cell.enumerateAttribute(.font, in: NSRange(location: 0, length: cell.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            let bold = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.bold))
            cell.addAttribute(.font, value: NSFont(descriptor: bold, size: font.pointSize) ?? font, range: range)
        }
    }

    /// Largura natural de cada coluna (o texto numa linha só); se não couber, as colunas estreitas ficam
    /// com a largura natural e as largas dividem o resto, quebrando o texto dentro da célula.
    static func columnWidths(_ cells: [[NSAttributedString]], columns: Int, available: CGFloat) -> [CGFloat] {
        let natural = (0..<columns).map { column in
            cells.map { ceil($0[column].size().width) }.max().map { $0 + 2 * horizontalPadding + 1 } ?? 40
        }.map { max($0, 36) }
        guard natural.reduce(0, +) > available else { return natural }
        var widths = natural
        var remaining = available
        var open = Set(0..<columns)
        while !open.isEmpty {
            let share = remaining / CGFloat(open.count)
            let narrow = open.filter { natural[$0] <= share }
            if narrow.isEmpty {
                for column in open { widths[column] = share.rounded(.down) }
                break
            }
            for column in narrow {
                widths[column] = natural[column]
                remaining -= natural[column]
                open.remove(column)
            }
        }
        return widths
    }

    func draw(at point: NSPoint) {
        let glyphs = manager.glyphRange(for: container)
        manager.drawBackground(forGlyphRange: glyphs, at: point)
        manager.drawGlyphs(forGlyphRange: glyphs, at: point)
    }
}
