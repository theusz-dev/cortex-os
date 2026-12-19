import Foundation

/// Chaves do `kanban_order`, iguais às do Base Board 2.5.1: o plugin usa a biblioteca `fractional-indexing`
/// com dígitos e parte inteira na base 62 (`generateKeyBetween(a, b, BASE_62_DIGITS)`). Com a mesma conta,
/// um card solto no app fica na mesma posição no Obsidian.
///
/// A conta é a do JavaScript, sobre as unidades UTF-16 do texto: um caractere fora dos 62 dígitos vale o
/// dígito 0 (a tabela do plugin tem 256 posições zeradas) e, acima do código 255, não vale dígito nenhum.
/// Por isso o app aceita as mesmas chaves que o plugin aceita (`isOrderKey`). Única diferença: quando o
/// plugin escreveria uma chave sem sentido (com o texto "undefined" no meio), o app recusa (`Nonsense`).
nonisolated enum OrderKey {
    /// O plugin também dá erro.
    struct Invalid: Error, Equatable, CustomStringConvertible {
        let description: String
    }

    /// O plugin não dá erro, mas a chave que ele escreveria não tem sentido: o app não a grava.
    struct Nonsense: Error, Equatable, CustomStringConvertible {
        let description: String
    }

    private static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf16)
    private static let zero = digits[0]
    private static let half = digits.count / 2
    private static let index: [UInt16: Int] = Dictionary(uniqueKeysWithValues: digits.enumerated().map { ($1, $0) })

    /// `isOrderKey` do plugin: o texto serve de chave (o plugin consegue gerar uma chave depois dele).
    static func isValid(_ key: String) -> Bool {
        do {
            _ = try between(key, nil)
            return true
        } catch is Nonsense {
            return true
        } catch {
            return false
        }
    }

    /// `generateKeyBetween(a, b)`: uma chave entre `a` e `b` (`nil` = sem limite).
    static func between(_ a: String?, _ b: String?) throws -> String {
        try text(between(a.map(units), b.map(units)))
    }

    /// `generateNKeysBetween(a, b, n)`: `n` chaves em ordem entre `a` e `b`.
    static func keys(between a: String?, _ b: String?, count: Int) throws -> [String] {
        try keys(a.map(units), b.map(units), count).map(text)
    }

    // MARK: A biblioteca, linha a linha

    private static func units(_ key: String) -> [UInt16] { Array(key.utf16) }

    /// Uma metade de emoji sozinha não vira texto em Swift (nem faz sentido como chave).
    private static func text(_ units: [UInt16]) throws -> String {
        let string = String(decoding: units, as: UTF16.self)
        guard Array(string.utf16) == units else { throw Nonsense(description: "metade de um caractere") }
        return string
    }

    /// `<` entre textos no JavaScript: unidade UTF-16 por unidade.
    private static func less(_ a: [UInt16], _ b: [UInt16]) -> Bool { a.lexicographicallyPrecedes(b) }

    /// `lookup[c]` do plugin: 0 para o que não é dígito; `nil` (NaN no JavaScript) acima de 255.
    private static func digit(_ unit: UInt16) -> Int? { unit <= 255 ? index[unit] ?? 0 : nil }

    /// `digits[i]` com `i` NaN dá `undefined`, que o JavaScript cola no texto da chave.
    private static func nonsense() -> Nonsense { Nonsense(description: "o plugin escreveria “undefined” na chave") }

    private static func midpoint(_ a: [UInt16], _ b: [UInt16]?) throws -> [UInt16] {
        if let b, !less(a, b) {
            throw Invalid(description: "\(String(decoding: a, as: UTF16.self)) >= \(String(decoding: b, as: UTF16.self))")
        }
        if a.last == zero || b?.last == zero { throw Invalid(description: "trailing zero") }
        if let b {
            var n = 0
            while n < b.count && (n < a.count ? a[n] : zero) == b[n] { n += 1 }
            if n > 0 {
                return Array(b.prefix(n)) + (try midpoint(Array(a.dropFirst(n)), Array(b.dropFirst(n))))
            }
        }
        // `b` vazio já parou no `a >= b` acima.
        let digitA = a.isEmpty ? 0 : digit(a[0])
        let digitB = b.map { digit($0[0]) } ?? digits.count
        if let digitA, let digitB, digitB - digitA > 1 {
            // `Math.round(0.5 * (digitA + digitB))`
            return [digits[Int((0.5 * Double(digitA + digitB) + 0.5).rounded(.down))]]
        }
        if let b, b.count > 1 { return [b[0]] }
        guard let digitA else { throw nonsense() }
        return [digits[digitA]] + (try midpoint(Array(a.dropFirst()), nil))
    }

    /// A cabeça da parte inteira precisa ser um dos dígitos (`intDigits[i] === head`).
    private static func headDigit(_ head: UInt16) throws -> Int {
        guard let i = index[head] else { throw Invalid(description: "invalid order key head") }
        return i
    }

    private static func integerLength(_ head: UInt16) throws -> Int {
        let i = try headDigit(head)
        return i < half ? half - i + 1 : i - half + 2
    }

    private static func integerPart(_ key: [UInt16]) throws -> [UInt16] {
        guard let head = key.first else { throw Invalid(description: "chave vazia") }
        let length = try integerLength(head)
        guard length <= key.count else { throw Invalid(description: "invalid order key") }
        return Array(key.prefix(length))
    }

    private static func isSmallestInteger(_ key: [UInt16]) -> Bool {
        key == [zero] + Array(repeating: zero, count: half)
    }

    private static func validate(_ key: [UInt16]) throws {
        if isSmallestInteger(key) { throw Invalid(description: "invalid order key") }
        let integer = try integerPart(key)
        if key.dropFirst(integer.count).last == zero { throw Invalid(description: "invalid order key") }
    }

    private static func validateInteger(_ integer: [UInt16]) throws {
        guard let head = integer.first, try integer.count == integerLength(head) else {
            throw Invalid(description: "invalid integer part of order key")
        }
    }

    private static func increment(_ x: [UInt16]) throws -> [UInt16]? {
        try validateInteger(x)
        let head = x[0]
        var trailing: [UInt16] = []
        for i in stride(from: x.count - 1, through: 1, by: -1) {
            guard let value = digit(x[i]) else { throw nonsense() }
            let d = value + 1
            if d == digits.count {
                trailing.insert(zero, at: 0)
            } else {
                return [head] + Array(x[1..<i]) + [digits[d]] + trailing
            }
        }
        let headIndex = try headDigit(head)
        if headIndex == digits.count - 1 { return nil }
        let h = digits[headIndex + 1]
        let delta = try integerLength(h) - integerLength(head)
        return [h] + (delta > 0 ? trailing + [zero] : delta < 0 ? Array(trailing.dropFirst()) : trailing)
    }

    private static func decrement(_ x: [UInt16]) throws -> [UInt16]? {
        try validateInteger(x)
        let head = x[0]
        let last = digits[digits.count - 1]
        var trailing: [UInt16] = []
        for i in stride(from: x.count - 1, through: 1, by: -1) {
            guard let value = digit(x[i]) else { throw nonsense() }
            let d = value - 1
            if d == -1 {
                trailing.insert(last, at: 0)
            } else {
                return [head] + Array(x[1..<i]) + [digits[d]] + trailing
            }
        }
        let headIndex = try headDigit(head)
        if headIndex == 0 { return nil }
        let h = digits[headIndex - 1]
        let delta = try integerLength(h) - integerLength(head)
        return [h] + (delta > 0 ? trailing + [last] : delta < 0 ? Array(trailing.dropFirst()) : trailing)
    }

    private static func between(_ a: [UInt16]?, _ b: [UInt16]?) throws -> [UInt16] {
        if let a { try validate(a) }
        if let b { try validate(b) }
        var a = a, b = b
        if let x = a, let y = b, less(y, x) { (a, b) = (y, x) }
        guard let a else {
            guard let b else { return [digits[half], zero] }
            let ib = try integerPart(b)
            let fb = Array(b.dropFirst(ib.count))
            if isSmallestInteger(ib) { return ib + (try midpoint([], fb)) }
            if less(ib, b) { return ib }
            guard let result = try decrement(ib) else { throw Invalid(description: "cannot decrement any more") }
            return result
        }
        let ia = try integerPart(a)
        let fa = Array(a.dropFirst(ia.count))
        guard let b else {
            if let next = try increment(ia) { return next }
            return ia + (try midpoint(fa, nil))
        }
        let ib = try integerPart(b)
        let fb = Array(b.dropFirst(ib.count))
        if ia == ib { return ia + (try midpoint(fa, fb)) }
        guard let next = try increment(ia) else { throw Invalid(description: "cannot increment any more") }
        if less(next, b) { return next }
        return ia + (try midpoint(fa, nil))
    }

    private static func keys(_ a: [UInt16]?, _ b: [UInt16]?, _ n: Int) throws -> [[UInt16]] {
        if n <= 0 { return [] }
        if n == 1 { return [try between(a, b)] }
        if b == nil {
            var c = try between(a, b)
            var result = [c]
            for _ in 0..<(n - 1) {
                c = try between(c, b)
                result.append(c)
            }
            return result
        }
        if a == nil {
            var c = try between(a, b)
            var result = [c]
            for _ in 0..<(n - 1) {
                c = try between(a, c)
                result.append(c)
            }
            return result.reversed()
        }
        let mid = n / 2
        let c = try between(a, b)
        return try keys(a, c, mid) + [c] + keys(c, b, n - mid - 1)
    }
}
