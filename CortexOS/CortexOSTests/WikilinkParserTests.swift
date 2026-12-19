import Foundation
import Testing
@testable import CortexOS

/// Parser de wikilinks, frontmatter, títulos e blocos, com textos sintéticos.
@Suite("Parser de wikilinks")
struct WikilinkParserTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let inner: String
        let linkpath: String
        let subpath: String?
        let alias: String?
        var testDescription: String { "[[\(inner)]]" }
    }

    static let cases: [Case] = [
        Case(inner: "Nome", linkpath: "Nome", subpath: nil, alias: nil),
        Case(inner: "Nome|apelido", linkpath: "Nome", subpath: nil, alias: "apelido"),
        Case(inner: "Nome#Título", linkpath: "Nome", subpath: "Título", alias: nil),
        Case(inner: "Nome#^bloco-1", linkpath: "Nome", subpath: "^bloco-1", alias: nil),
        Case(inner: "Nome#Título|apelido", linkpath: "Nome", subpath: "Título", alias: "apelido"),
        Case(inner: "Nome#H1#H2", linkpath: "Nome", subpath: "H1#H2", alias: nil),
        Case(inner: "Pasta/Sub/Nome", linkpath: "Pasta/Sub/Nome", subpath: nil, alias: nil),
        Case(inner: "#Título da própria nota", linkpath: "", subpath: "Título da própria nota", alias: nil),
        Case(inner: "Nome\\|apelido na tabela", linkpath: "Nome", subpath: nil, alias: "apelido na tabela"),
        Case(inner: "Nome.md", linkpath: "Nome.md", subpath: nil, alias: nil),
        Case(inner: "imagem 1.png", linkpath: "imagem 1.png", subpath: nil, alias: nil),
        Case(inner: "  Nome com espaços  ", linkpath: "Nome com espaços", subpath: nil, alias: nil),
        Case(inner: "Formação Backend & AI", linkpath: "Formação Backend & AI", subpath: nil, alias: nil),
    ]

    @Test("Formas de link", arguments: cases)
    func forms(_ item: Case) throws {
        let text = "antes [[\(item.inner)]] depois"
        let outline = MarkdownScanner.scan(text)
        let link = try #require(outline.links.first)
        #expect(outline.links.count == 1)
        #expect(link.linkpath == item.linkpath)
        #expect(link.subpath == item.subpath)
        #expect(link.alias == item.alias)
        #expect(!link.isEmbed)
        #expect((text as NSString).substring(with: link.range) == "[[\(item.inner)]]")
    }

    @Test func embedIncluiOPontoDeExclamacao() throws {
        let text = "Figura: ![[foto.png]] e ![[Outra nota#Resumo]]"
        let links = MarkdownScanner.scan(text).links
        #expect(links.count == 2)
        #expect(links.allSatisfy { $0.isEmbed })
        #expect((text as NSString).substring(with: links[0].range) == "![[foto.png]]")
        #expect(links[1].linkpath == "Outra nota")
        #expect(links[1].subpath == "Resumo")
    }

    @Test func variosLinksELinhas() {
        let text = "# Título\n\nprimeiro [[A]] e [[B|b]]\r\n- item [[C#x]]\n"
        let links = MarkdownScanner.scan(text).links
        #expect(links.map(\.linkpath) == ["A", "B", "C"])
        #expect(links.map(\.line) == [2, 2, 3])
    }

    @Test func intervaloEmUTF16ComEmojiEAcentos() throws {
        let text = "🎉 Ção ✅ — [[Nota é ótima]] 👍"
        let link = try #require(MarkdownScanner.scan(text).links.first)
        #expect((text as NSString).substring(with: link.range) == "[[Nota é ótima]]")
    }

    @Test func ignoraBlocosDeCodigo() {
        let text = """
            [[fora1]]
            ```swift
            let x = "[[dentro1]]"
            ```
            ~~~
            [[dentro2]]
            ~~~
            ````markdown
            ```
            [[dentro3]]
            ```
            ````
              ```
              [[dentro4]] (bloco recuado numa lista)
              ```
            [[fora2]]
            """
        let outline = MarkdownScanner.scan(text)
        #expect(outline.links.map(\.linkpath) == ["fora1", "fora2"])
        #expect(outline.fencedLines.contains(2))
        #expect(!outline.fencedLines.contains(0))
    }

    @Test func ignoraCodigoEmLinha() {
        let text = "use `[[nao1]]` ou ``[[nao2]] com ` dentro`` mas [[sim]] e `aberto [[sim2]]"
        // Uma crase sem par não abre código: o último link conta.
        #expect(MarkdownScanner.scan(text).links.map(\.linkpath) == ["sim", "sim2"])
    }

    @Test func colchetesIncompletosNaoViramLink() {
        let outline = MarkdownScanner.scan("[[aberto sem fim\n[[]] e [[ ]] e [simples] e [[a [[b]]")
        #expect(outline.links.map(\.linkpath) == ["b"])
    }

    @Test func titulos() {
        let text = """
            # Um
            ## Dois ##
            ####### sete não é título
            #tag não é título
                # recuado demais
            ### Três com `código` e [[link]]
            ```
            # dentro do código
            ```
            """
        let headings = MarkdownScanner.scan(text).headings
        #expect(headings.map(\.level) == [1, 2, 3])
        #expect(headings.map(\.text) == ["Um", "Dois", "Três com `código` e [[link]]"])
        #expect(headings.map(\.line) == [0, 1, 5])
        #expect(MarkdownScanner.scan(text).title == "Um")
    }

    @Test func idsDeBloco() {
        let text = "parágrafo ^abc-1\nsem espaço^nao\n^sozinho\n- item ^Item2  "
        let ids = MarkdownScanner.scan(text).blockIDs
        #expect(ids == ["abc-1": 0, "sozinho": 2, "item2": 3])
    }

    // MARK: - Frontmatter

    @Test func frontmatterFicaForaDoCorpo() {
        let raw = "---\ntype: project\nproject: \"[[Cortex OS]]\"\n---\n# Título\ntexto [[A]]"
        let parsed = NoteParser.parse(raw)
        #expect(parsed.text.frontmatter == "type: project\nproject: \"[[Cortex OS]]\"")
        #expect(parsed.text.body == "# Título\ntexto [[A]]")
        #expect(parsed.text.bodyStartLine == 4)
        #expect(parsed.outline.links.map(\.linkpath) == ["A"])
        #expect(parsed.outline.links[0].line == 1)
        #expect(parsed.frontmatterLinks.map(\.link.linkpath) == ["Cortex OS"])
        #expect(parsed.frontmatterLinks.first?.context == "project: \"[[Cortex OS]]\"")
    }

    @Test func semFrontmatter() {
        #expect(NoteText("texto\n---\nmais").frontmatter == nil)
        #expect(NoteText("---\nsem fechamento").frontmatter == nil)
        #expect(NoteText("---\nsem fechamento").body == "---\nsem fechamento")
        let empty = NoteText("---\n---\ncorpo")
        #expect(empty.frontmatter == "")
        #expect(empty.body == "corpo")
        #expect(NoteText("\u{FEFF}---\na: 1\n---\nx").body == "x")
    }

    @Test func contextoDeLinhaLonga() throws {
        let long = String(repeating: "palavra ", count: 80) + "[[Alvo]]" + String(repeating: " fim", count: 80)
        let parsed = NoteParser.parse("linha curta [[A]]\n" + long)
        #expect(parsed.context(for: parsed.outline.links[0]) == "linha curta [[A]]")
        let context = parsed.context(for: parsed.outline.links[1])
        #expect(context.contains("[[Alvo]]"))
        #expect(context.count <= 282)
        #expect(context.hasPrefix("…") && context.hasSuffix("…"))
    }

    // MARK: - Âncoras

    @Test func ancorasDeTituloEBloco() {
        let outline = MarkdownScanner.scan("""
            # Projeto
            ## Próximos passos!
            texto ^passo-1
            ## Notas
            ### Detalhe: `API`
            # Outro
            ### Detalhe: `API`
            """)
        #expect(SubpathResolver.line(for: "Próximos passos!", in: outline) == 1)
        #expect(SubpathResolver.line(for: "próximos   PASSOS", in: outline) == 1)
        #expect(SubpathResolver.line(for: "^passo-1", in: outline) == 2)
        #expect(SubpathResolver.line(for: "^PASSO-1", in: outline) == 2)
        #expect(SubpathResolver.line(for: "Detalhe API", in: outline) == 4)
        #expect(SubpathResolver.line(for: "Outro#Detalhe: `API`", in: outline) == 6)
        #expect(SubpathResolver.line(for: "Projeto#Notas#Detalhe API", in: outline) == 4)
        #expect(SubpathResolver.line(for: "Inexistente", in: outline) == nil)
        #expect(SubpathResolver.line(for: "^nada", in: outline) == nil)
    }
}
