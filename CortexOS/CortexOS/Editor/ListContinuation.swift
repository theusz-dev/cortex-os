import Foundation

/// Enter numa lista ou checklist (seção Editor da especificação), como no Obsidian: o item seguinte ganha
/// o mesmo recuo e marcador, o número seguinte e a caixa desmarcada. Enter num item vazio encerra a lista;
/// num item vazio recuado, o item volta um nível (`parentPrefix`).
nonisolated struct ListContinuation: Equatable, Sendable {
    /// Onde o texto do item começa (recuo + marcador + caixa), em UTF-16.
    let prefixLength: Int
    /// O começo da linha nova.
    let nextPrefix: String
    /// O item não tem texto: Enter encerra a lista (ou volta um nível, se recuado).
    let isEmpty: Bool
    /// Espaços e tabs antes do marcador.
    let indent: String

    /// Recuo, marcador (`-`, `*`, `+`, `1.` ou `1)`), espaço e, se houver, a caixa `[ ]` de uma tarefa.
    private static let item = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:([-*+])|(\d{1,9})([.)]))([ \t]+)(?:\[[^\]\n]\]([ \t]+|$))?"#)
    /// `---`, `* * *` e afins são linha horizontal, não lista.
    private static let rule = try! NSRegularExpression(pattern: #"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)

    /// `line` sem a quebra de linha.
    init?(line: String) {
        let ns = line as NSString
        let all = NSRange(location: 0, length: ns.length)
        guard Self.rule.firstMatch(in: line, range: all) == nil,
              let match = Self.item.firstMatch(in: line, range: all) else { return nil }
        func group(_ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
        let marker: String
        if let bullet = group(2) {
            marker = bullet
        } else if let number = group(3).flatMap({ Int($0) }), let delimiter = group(4) {
            marker = "\(number + 1)\(delimiter)"
        } else {
            return nil
        }
        var next = (group(1) ?? "") + marker + (group(5) ?? " ")
        if let afterBox = group(6) {
            next += "[ ]" + (afterBox.isEmpty ? " " : afterBox)
        }
        prefixLength = NSMaxRange(match.range)
        nextPrefix = next
        indent = group(1) ?? ""
        isEmpty = ns.substring(from: prefixLength).allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// Enter num item vazio recuado: o item volta um nível e vira irmão do item de cima que tem menos recuo
    /// (o "pai"), com o marcador seguinte dele: `- a` / `  - ` vira `- `, `2. b` / `   - ` vira `3. `.
    /// É o que o Obsidian faz (o comando de listas do CodeMirror). `nil` se não há pai acima: o item já está
    /// no primeiro nível da lista, e Enter a encerra.
    static func parentPrefix(in text: NSString, before lineStart: Int, indent: String) -> String? {
        let current = width(indent)
        guard current > 0 else { return nil }
        var end = lineStart
        while end > 0 {
            let range = text.lineRange(for: NSRange(location: end - 1, length: 0))
            var contentEnd = NSMaxRange(range)
            while contentEnd > range.location, [10, 13].contains(text.character(at: contentEnd - 1)) { contentEnd -= 1 }
            let line = text.substring(with: NSRange(location: range.location, length: contentEnd - range.location))
            end = range.location
            if line.allSatisfy({ $0 == " " || $0 == "\t" }) { continue }
            if let item = ListContinuation(line: line) {
                if width(item.indent) < current { return item.nextPrefix }
                continue
            }
            // Texto sem recuo: a lista acabou antes deste item.
            if line.first != " " && line.first != "\t" { return nil }
        }
        return nil
    }

    /// Largura do recuo, com o tab indo até a próxima coluna múltipla de 4 (CommonMark).
    static func width(_ indent: String) -> Int {
        indent.reduce(0) { width, char in char == "\t" ? (width / 4 + 1) * 4 : width + 1 }
    }
}
