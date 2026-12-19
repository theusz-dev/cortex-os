import Foundation
import Testing
@testable import CortexOS

/// Resolução de links com uma lista sintética de arquivos (regras do Obsidian 1.15.1).
@Suite("Resolução de links")
struct LinkResolverTests {
    static let paths = [
        "A.md",
        "AGENTS.md",
        "P/AGENTS.md",
        "Pasta/B.md",
        "Pasta/Sub/C.md",
        "Outra/C.md",
        "X/Longo/Nome.md",
        "Y/Nome.md",
        "Images/foto.png",
        "Pasta/Desenho.excalidraw.md",
        "Pasta/fluxo.canvas",
        "Pasta/Tabela.base",
        "Formac\u{0327}a\u{0303}o/Ac\u{0327}a\u{0303}o.md", // nome em NFD no disco
    ]
    let resolver = LinkResolver(paths: Self.paths)

    @Test func nomeUnico() {
        #expect(resolver.resolve("A", from: "Pasta/B.md") == "A.md")
        #expect(resolver.resolve("a", from: "Pasta/B.md") == "A.md")
        #expect(resolver.resolve("A.md", from: "Pasta/B.md") == "A.md")
        #expect(resolver.resolve("B", from: "Outra/C.md") == "Pasta/B.md")
    }

    @Test func notaInexistente() {
        #expect(resolver.resolve("Inexistente", from: "A.md") == nil)
        #expect(resolver.resolve("fluxo", from: "A.md") == nil) // só existe fluxo.canvas
        #expect(resolver.resolve("Outra/B", from: "A.md") == nil)
    }

    @Test func propriaNota() {
        #expect(resolver.resolve("", from: "Pasta/B.md") == "Pasta/B.md")
        #expect(resolver.resolve("", from: "Nao/Existe.md") == nil)
    }

    @Test func nomeRepetidoPrefereAPastaDaOrigem() {
        #expect(resolver.resolve("C", from: "Outra/x.md") == "Outra/C.md")
        #expect(resolver.resolve("C", from: "Pasta/Sub/x.md") == "Pasta/Sub/C.md")
        // Subpastas da pasta de origem também contam como "dentro".
        #expect(resolver.resolve("C", from: "Pasta/x.md") == "Pasta/Sub/C.md")
        // Fora de todas: o caminho mais curto.
        #expect(resolver.resolve("C", from: "Z/x.md") == "Outra/C.md")
        #expect(resolver.resolve("Nome", from: "Z/x.md") == "Y/Nome.md")
        #expect(resolver.candidates("Nome", from: "X/Longo/y.md") == ["X/Longo/Nome.md", "Y/Nome.md"])
    }

    @Test func caminhoExatoDaRaizGanhaDaPasta() {
        // Como no Obsidian: [[AGENTS]] é o AGENTS.md da raiz, mesmo a partir de P/.
        #expect(resolver.resolve("AGENTS", from: "P/x.md") == "AGENTS.md")
        #expect(resolver.resolve("P/AGENTS", from: "A.md") == "P/AGENTS.md")
    }

    @Test func caminhoParcial() {
        #expect(resolver.resolve("Sub/C", from: "A.md") == "Pasta/Sub/C.md")
        #expect(resolver.resolve("Longo/Nome", from: "A.md") == "X/Longo/Nome.md")
        #expect(resolver.resolve("Pasta/Sub/C.md", from: "A.md") == "Pasta/Sub/C.md")
    }

    @Test func caminhoRelativo() {
        #expect(resolver.resolve("./B", from: "Pasta/x.md") == "Pasta/B.md")
        #expect(resolver.resolve("../A", from: "Pasta/x.md") == "A.md")
        #expect(resolver.resolve("../Outra/C", from: "Pasta/x.md") == "Outra/C.md")
        #expect(resolver.resolve("./../A", from: "Pasta/x.md") == "A.md")
    }

    @Test func barraInicialSoAceitaCaminhoExato() {
        #expect(resolver.resolve("/Pasta/B", from: "A.md") == "Pasta/B.md")
        #expect(resolver.resolve("/B", from: "A.md") == nil)
    }

    @Test func anexosDesenhosCanvasEBases() {
        #expect(resolver.resolve("foto.png", from: "Pasta/B.md") == "Images/foto.png")
        #expect(resolver.resolve("Desenho.excalidraw", from: "A.md") == "Pasta/Desenho.excalidraw.md")
        #expect(resolver.resolve("Desenho.excalidraw.md", from: "A.md") == "Pasta/Desenho.excalidraw.md")
        #expect(resolver.resolve("fluxo.canvas", from: "A.md") == "Pasta/fluxo.canvas")
        #expect(resolver.resolve("Tabela.base", from: "A.md") == "Pasta/Tabela.base")
    }

    @Test func acentosEmNFCeNFD() {
        let expected = Self.paths.last!
        #expect(resolver.resolve("Ação", from: "A.md") == expected)
        #expect(resolver.resolve("Formação/Ação", from: "A.md") == expected)
        #expect(resolver.resolve("ação", from: "A.md") == expected)
    }

    @Test func linkDoObsidian() {
        let url = ObsidianLink.url(vaultName: "vault-copia", filePath: "1. Projetos/Formação Backend & AI/AGENTS.md")
        #expect(url?.absoluteString ==
            "obsidian://open?vault=vault-copia&file=1.%20Projetos%2FForma%C3%A7%C3%A3o%20Backend%20%26%20AI%2FAGENTS.md")
    }

    @Test func barraLateralSintetica() {
        func file(_ path: String) -> IndexedFile {
            IndexedFile(path: path, kind: VaultItemKind(path: path), title: nil,
                        isArchived: VaultPath.isArchived(path), isHidden: VaultPath.isAlwaysHidden(path))
        }
        let files = ["10. Z/a.md", "2. B/b.md", "0. A/c.md", "nota.md", "Images/x.png", "4. Arquivo/v.md",
                     "3. Recursos/Templates/T.md", "3. Recursos/r.md", "scripts/s.py", "d.excalidraw.md"].map(file)
        let tree = SidebarTree.build(files: files, showArchive: false)
        #expect(tree.map(\.name) == ["0. A", "2. B", "3. Recursos", "10. Z", "d.excalidraw", "nota"])
        #expect(tree[2].children?.map(\.name) == ["r"])
        #expect(tree.first { $0.kind == .excalidraw } != nil)
        let all = SidebarTree.build(files: files, showArchive: true)
        #expect(all.map(\.name).contains("4. Arquivo"))
        #expect(all.first { $0.name == "3. Recursos" }?.children?.map(\.name) == ["Templates", "r"])
    }
}
