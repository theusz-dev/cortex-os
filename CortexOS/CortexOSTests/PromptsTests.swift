import AppKit
import Foundation
import Testing
@testable import CortexOS

// MARK: - Extração

@Suite("Prompts: extração do bloco e das variáveis")
struct PromptParserTests {
    private func block(_ body: String) throws -> PromptBlock {
        try PromptParser.extract(fromBody: body).get()
    }

    @Test("O primeiro bloco da seção 📋 Prompt, sem as cercas")
    func firstBlockOfTheSection() throws {
        let body = """
        # ⚡ Prompt - X

        ```text
        bloco antes da seção
        ```

        ## 📋 Prompt (Copiar e Colar)

        Texto solto antes.

        ```markdown
        linha 1

        linha 3
        ```

        ```text
        segundo bloco
        ```
        """
        #expect(try block(body).text == "linha 1\n\nlinha 3")
    }

    @Test("Blocos internos com cercas menores ficam dentro do prompt (regra do CommonMark)")
    func innerFences() throws {
        let body = """
        ## 📋 Prompt
        ````markdown
        Use assim:
        ```swift
        let x = 1
        ```
        ``` não fecha (tem texto depois)
        ````
        depois
        """
        #expect(try block(body).text == "Use assim:\n```swift\nlet x = 1\n```\n``` não fecha (tem texto depois)")
        // Cerca maior também fecha; til só fecha bloco de til.
        #expect(try block("## 📋 Prompt\n```\na\n~~~\n`````\nfora").text == "a\n~~~")
        #expect(try block("## 📋 Prompt\n~~~~\na\n```\n~~~~~  \nfora").text == "a\n```")
    }

    @Test("Títulos dentro do bloco não terminam a seção; o próximo título de mesmo nível termina")
    func sectionLimits() throws {
        let body = "## 📋 Prompt\n```markdown\n## Frontend guidance\n### Build\n```\n"
        #expect(try block(body).text == "## Frontend guidance\n### Build")
        #expect(PromptParser.extract(fromBody: "## 📋 Prompt\nsem bloco\n## Outra\n```\nx\n```") == .failure(.noCodeBlock))
        // Subtítulo não termina a seção.
        #expect(try block("## 📋 Prompt\n### Versão curta\n```\nx\n```").text == "x")
    }

    @Test("Cerca recuada tira o recuo das linhas; recuo de 4 espaços não é cerca")
    func indentation() throws {
        #expect(try block("## 📋 Prompt\n  ```\n  a\n    b\nc\n  ```").text == "a\n  b\nc")
        #expect(PromptParser.extract(fromBody: "## 📋 Prompt\n    ```\n    a\n    ```") == .failure(.noCodeBlock))
        // Crase na informação: não é cerca, é código na linha.
        #expect(PromptParser.extract(fromBody: "## 📋 Prompt\n```a`b\nx") == .failure(.noCodeBlock))
    }

    @Test("Problemas: sem seção e sem bloco não copiam; bloco sem fechamento vai até o fim")
    func problems() throws {
        #expect(PromptParser.extract(fromBody: "# Nota\n```\nx\n```") == .failure(.noSection))
        #expect(PromptParser.extract(fromBody: "```\n## 📋 Prompt\n```\n") == .failure(.noSection),
                "título dentro de bloco de código não é título")
        #expect(PromptParser.extract(fromBody: "## 📋 Prompt\ntexto") == .failure(.noCodeBlock))
        // Sem cerca de fechamento, o bloco vai até o fim da nota (como o Obsidian mostra), e o app avisa.
        let unclosed = try PromptParser.extract(fromBody: "## 📋 Prompt\n```\nnunca fecha {{X}}\n## Fim\n\n- `{{X}}` — x\n").get()
        #expect(unclosed.text == "nunca fecha {{X}}\n## Fim\n\n- `{{X}}` — x" && unclosed.isUnclosed)
        #expect(unclosed.variables == [PromptVariable(name: "X", description: nil)], "títulos dentro do bloco não contam")
        #expect(try PromptParser.extract(fromBody: "## 📋 Prompt\n```\na\n\n").get().text == "a\n",
                "só a quebra final do arquivo sai; a linha em branco é do bloco")
        #expect(try PromptParser.extract(fromBody: "## 📋 Prompt\n```\na\n```").get().isUnclosed == false)
    }

    @Test("Título com emoji em outra forma, #s no fim, CRLF e nível 1")
    func headingVariants() throws {
        #expect(try block("## 📋\u{FE0F} Prompt ##\n```\nx\n```").text == "x")
        #expect(try block("# Nota\r\n\r\n### 📋 Prompt\r\n```text\r\na\r\nb\r\n```\r\n").text == "a\nb")
        #expect(try block("#📋 Prompt\n```\nx\n```\n## 📋 Prompt\n```\ny\n```").text == "y",
                "`#📋` sem espaço não é título")
    }

    @Test("Variáveis: na ordem em que aparecem, sem repetir; espaços nas pontas não contam")
    func variables() throws {
        let prompt = try block("## 📋 Prompt\n```\n{{TEMA}} para {{ PUBLICO }}: {{TEMA}} {{}} {{a\nb}} {{{X}}}\n```")
        #expect(prompt.variables.map(\.name) == ["TEMA", "PUBLICO", "X"])
        #expect(prompt.filled(["TEMA": "Swift", "PUBLICO": "iniciantes", "X": "1"])
                == "Swift para iniciantes: Swift {{}} {{a\nb}} {1}")
        #expect(prompt.filled(["TEMA": "Swift"]) == "Swift para {{ PUBLICO }}: Swift {{}} {{a\nb}} {{{X}}}",
                "sem valor, a variável fica como está")
        #expect(try block("## 📋 Prompt\n```\nsem variáveis\n```").variables.isEmpty)
        #expect(prompt.filled(["TEMA": "{{PUBLICO}}", "PUBLICO": "x", "X": ""]) == "{{PUBLICO}} para x: {{PUBLICO}} {{}} {{a\nb}} {}",
                "o valor entra como está, sem ser lido de novo")
    }

    @Test("Descrições da seção 🔧 Variáveis / Substituições")
    func descriptions() throws {
        let body = """
        ## 📋 Prompt
        ```
        {{TEMA}} {{NIVEL}} {{FORMATO}} {{SEM}}
        ```

        ## 🔧 Variáveis / Substituições
        - `{{TEMA}}` — o assunto da conversa
        * `{{ NIVEL }}` – iniciante, médio ou avançado
        - `{{FORMATO}}`: *tabela* ou lista
        - `{{EXTRA}}` — não está no bloco
        ```
        - `{{SEM}}` — dentro de um bloco de código não conta
        ```

        ## Outra seção
        - `{{SEM}}` — fora da seção não conta
        """
        let prompt = try block(body)
        #expect(prompt.variables == [
            PromptVariable(name: "TEMA", description: "o assunto da conversa"),
            PromptVariable(name: "NIVEL", description: "iniciante, médio ou avançado"),
            PromptVariable(name: "FORMATO", description: "*tabela* ou lista"),
            PromptVariable(name: "SEM", description: nil),
        ])
        // Sem emoji e sem acento no título também vale.
        let plain = try block("## 📋 Prompt\n```\n{{A}}\n```\n## Variaveis\n- `{{A}}` - letra")
        #expect(plain.variables == [PromptVariable(name: "A", description: "letra")])
    }
}

// MARK: - Galeria e gravação

@Suite("Prompts: galeria, favorito e cópia")
struct PromptLibraryTests {
    private func note(_ yaml: String, prompt: String = "texto") -> String {
        "---\n\(yaml)\n---\n# T\n\n## 📋 Prompt\n```\n\(prompt)\n```\n"
    }

    private func item(_ path: String, _ yaml: String, prompt: String = "texto") throws -> PromptItem {
        try #require(PromptLibrary.item(path: PromptLibrary.folder + "/" + path, text: note("type: prompt\n" + yaml, prompt: prompt)))
    }

    @Test("Só type: prompt, na pasta dos prompts (com subpastas), só .md")
    func source() {
        let folder = PromptLibrary.folder
        #expect(PromptLibrary.isCandidate(folder + "/a.md"))
        #expect(PromptLibrary.isCandidate(folder + "/sub/b.md"))
        #expect(!PromptLibrary.isCandidate(folder + "x/c.md"))
        #expect(!PromptLibrary.isCandidate(folder + "/d.base"))
        #expect(!PromptLibrary.isCandidate("3. Recursos/Templates/Prompt.md"))
        #expect(PromptLibrary.item(path: folder + "/e.md", text: note("type: tool")) == nil)
        #expect(PromptLibrary.item(path: folder + "/f.md", text: "sem frontmatter") == nil)
        #expect(PromptLibrary.item(path: folder + "/g.md", text: note("type: \"prompt\"")) != nil)
    }

    @Test("Card: título sem o “Prompt - ”, category, use_case, status e favorito só com true de verdade")
    func card() throws {
        let a = try item("Prompt - Revisar código.md", "category: coding\nuse_case: \"Revisar um PR\"\nstatus: active\nfavorito: true")
        #expect(a.title == "Revisar código")
        #expect(a.category == "coding" && a.useCase == "Revisar um PR" && a.status == "active" && a.isFavorite)
        #expect(try item("Prompt - .md", "").title == "Prompt - ")
        #expect(try item("Outro.md", "favorito: \"true\"").isFavorite == false)
        #expect(try item("Outro.md", "favorito: false\ncategory:").category == nil)
    }

    @Test("Favoritos primeiro, depois pelo título; filtro por categoria; busca sem acento em todos os campos")
    func arranged() throws {
        let items = [
            try item("Prompt - Zeta.md", "category: study\nfavorito: true"),
            try item("Prompt - alfa.md", "category: coding\nuse_case: Gerar testes"),
            try item("Prompt - Beta 10.md", "category: coding\nfavorito: true", prompt: "Explique a recursão"),
            try item("Prompt - Beta 9.md", "category: study"),
            try item("Prompt - Sem categoria.md", ""),
        ]
        #expect(PromptLibrary.arranged(items).map(\.title) == ["Beta 10", "Zeta", "alfa", "Beta 9", "Sem categoria"])
        #expect(PromptLibrary.arranged(items, category: "coding").map(\.title) == ["Beta 10", "alfa"])
        #expect(PromptLibrary.categories(items) == ["coding", "study"])
        #expect(PromptLibrary.arranged(items, search: "RECURSÃO").map(\.title) == ["Beta 10"], "busca no texto do prompt")
        #expect(PromptLibrary.arranged(items, search: "gerar  testes").map(\.title) == ["alfa"], "busca no use_case")
        #expect(PromptLibrary.arranged(items, search: "study beta").map(\.title) == ["Beta 9"], "todas as palavras")
        #expect(PromptLibrary.arranged(items, category: "study", search: "zeta").map(\.title) == ["Zeta"])
    }

    @Test("Favorito: troca só a linha e o updated; sem a chave, ela entra no fim; sem updated, não ganha")
    func favoriteWrite() throws {
        let text = "---\r\ntype: prompt\r\nfavorito: false   # destaque\r\ntags: [prompt, x]\r\nupdated: 2026-01-01\r\n---\r\n# T\r\n"
        #expect(try PromptLibrary.settingFavorite(text, to: true, today: "2026-12-18")
                == "---\r\ntype: prompt\r\nfavorito: true   # destaque\r\ntags: [prompt, x]\r\nupdated: 2026-12-18\r\n---\r\n# T\r\n")
        #expect(try PromptLibrary.settingFavorite(text, to: false, today: "2026-12-18") == nil, "já está assim")
        #expect(try PromptLibrary.settingFavorite("---\ntype: prompt\n---\ncorpo", to: true, today: "2026-12-18")
                == "---\ntype: prompt\nfavorito: true\n---\ncorpo")
        #expect(try PromptLibrary.settingFavorite("---\nfavorito:\n---\n", to: true, today: "x") == "---\nfavorito: true\n---\n")
    }

    @Test("Favorito entre aspas ou complexo: aviso, nada gravado")
    func favoriteRefusals() {
        #expect(throws: PromptWarning.self) {
            try PromptLibrary.settingFavorite("---\nfavorito: \"true\"\n---\n", to: false, today: "x")
        }
        #expect(throws: PromptWarning.self) {
            try PromptLibrary.settingFavorite("---\nfavorito:\n  a: 1\n---\n", to: true, today: "x")
        }
    }

    @Test("Pelo VaultWriter: grava a nota e respeita as áreas protegidas")
    func throughWriter() throws {
        let root = TestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = PromptLibrary.folder + "/Prompt - A.md"
        try TestSupport.write("---\ntype: prompt\nfavorito: false\nupdated: 2026-01-01\n---\ncorpo\n", to: root.appending(path: path))
        try TestSupport.write("---\ntype: prompt\nfavorito: false\n---\n", to: root.appending(path: "3. Recursos/Templates/Prompt.md"))
        let writer = try VaultWriter(vaultURL: root)
        #expect(try VaultModel.setFavorite(path, to: true, writer: writer, today: "2026-12-18"))
        #expect(try !VaultModel.setFavorite(path, to: true, writer: writer, today: "2026-12-18"))
        #expect(try String(contentsOf: root.appending(path: path), encoding: .utf8)
                == "---\ntype: prompt\nfavorito: true\nupdated: 2026-12-18\n---\ncorpo\n")
        #expect(throws: VaultWriteError.self) {
            try VaultModel.setFavorite("3. Recursos/Templates/Prompt.md", to: true, writer: writer)
        }
        #expect(try String(contentsOf: root.appending(path: "3. Recursos/Templates/Prompt.md"), encoding: .utf8)
                == "---\ntype: prompt\nfavorito: false\n---\n")
    }

    @Test("Copiar põe só o texto na área de transferência (uma área própria do teste, nunca a do usuário)")
    func copy() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("local.cortexos.testes.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("antes", forType: .string)
        PromptLibrary.copy("linha 1\nlinha 2", to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "linha 1\nlinha 2")
        // Só texto (o macOS acrescenta sozinho o nome antigo do mesmo tipo).
        #expect(pasteboard.types?.allSatisfy { $0 == .string || $0.rawValue == "NSStringPboardType" } == true)
    }

    @Test("A galeria não é arquivo: sem Obsidian, lixeira nem backlinks; nova nota vai para a pasta dos prompts")
    @MainActor
    func navigation() {
        let nav = Navigator()
        nav.open("P/nota.md")
        nav.sidebarSelection = PromptLibrary.galleryPath
        nav.sidebarSelected(nav.sidebarSelection)
        #expect(nav.current?.path == PromptLibrary.galleryPath)
        #expect(nav.currentFile == nil)
        #expect(nav.selectedFolder == PromptLibrary.folder)
        nav.open(PromptLibrary.folder + "/Prompt - A.md")
        #expect(nav.currentFile == PromptLibrary.folder + "/Prompt - A.md")
        nav.goBack()
        #expect(PromptLibrary.isGallery(nav.current?.path))
        #expect(nav.sidebarSelection == PromptLibrary.galleryPath)
        // Favorito na seção Prompts: abre a nota e a seleção fica na linha da seção (não pula para a árvore).
        let favorite = PromptLibrary.folder + "/Prompt - B.md"
        #expect(SidebarNode.path(fromID: SidebarNode.promptID(favorite)) == favorite)
        nav.sidebarSelection = SidebarNode.promptID(favorite)
        nav.sidebarSelected(nav.sidebarSelection)
        #expect(nav.currentFile == favorite)
        #expect(nav.sidebarSelection == SidebarNode.promptID(favorite))
        #expect(SidebarNode.isSectionRow(nav.sidebarSelection, for: favorite))
        #expect(!SidebarNode.isSectionRow(favorite, for: favorite))
    }
}

// MARK: - Na vault-copia

@Suite("Prompts na vault-copia", .enabled(if: TestSupport.hasVaultCopia, "vault-copia/ não existe"))
struct PromptsVaultCopiaTests {
    /// Leitura à mão, simples e independente do parser: o título com 📋 Prompt, a primeira linha que começa
    /// com crases e a próxima linha só com pelo menos tantas crases. Vale para as notas do vault, que não
    /// recuam as cercas nem usam til.
    static func handExtract(_ text: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard let heading = lines.firstIndex(where: { $0.hasPrefix("#") && $0.contains("📋 Prompt") }),
              let open = lines[(heading + 1)...].firstIndex(where: { $0.hasPrefix("```") }) else { return nil }
        let ticks = lines[open].prefix { $0 == "`" }.count
        guard let close = lines[(open + 1)...].firstIndex(where: {
            let trimmed = $0.trimmingCharacters(in: .whitespaces)
            return trimmed.count >= ticks && trimmed.allSatisfy { $0 == "`" }
        }) else { return nil }
        return lines[(open + 1)..<close].joined(separator: "\n")
    }

    @Test("Todos os prompts existentes: extração igual à leitura à mão; copiar com as variáveis preenchidas")
    func everyPrompt() throws {
        let files = TestSupport.filesOnDisk()
        let items = PromptLibrary.load(vaultURL: TestSupport.vaultCopia, paths: files)
        // Contagem à mão: arquivos .md da pasta com a linha `type: prompt` no frontmatter.
        let expected = try files.filter { $0.hasPrefix(PromptLibrary.folder + "/") && $0.hasSuffix(".md") }.filter { path in
            let text = try String(contentsOf: TestSupport.vaultCopia.appending(path: path), encoding: .utf8)
            let lines = text.components(separatedBy: "\n")
            guard lines.first == "---" else { return false }
            return lines.dropFirst().prefix { $0 != "---" }.contains { $0.trimmingCharacters(in: .whitespaces) == "type: prompt" }
        }
        #expect(Set(items.map(\.path)) == Set(expected))
        #expect(!items.isEmpty)
        var variables = 0
        for item in items {
            let text = try String(contentsOf: TestSupport.vaultCopia.appending(path: item.path), encoding: .utf8)
            let block = try #require(item.block, "\(VaultPath.displayName(item.path)): \(item.prompt)")
            #expect(block.text == Self.handExtract(text), "\(VaultPath.displayName(item.path))")
            #expect(!block.text.hasPrefix("```") && !block.text.hasSuffix("```"))
            // Preencher cada variável e copiar: o que chega na área de transferência é o texto com os valores.
            var values: [String: String] = [:]
            for (index, variable) in block.variables.enumerated() { values[variable.name] = "VALOR \(index)" }
            var expectedCopy = block.text
            for (name, value) in values { expectedCopy = expectedCopy.replacingOccurrences(of: "{{\(name)}}", with: value) }
            let filled = block.filled(values)
            #expect(filled == expectedCopy)
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("local.cortexos.testes.\(UUID().uuidString)"))
            PromptLibrary.copy(block.variables.isEmpty ? block.text : filled, to: pasteboard)
            #expect(pasteboard.string(forType: .string) == filled)
            pasteboard.releaseGlobally()
            variables += block.variables.count
        }
        print("Prompts na cópia: \(items.count) notas, \(variables) variáveis, \(items.filter(\.isFavorite).count) favoritos")
    }

    /// O template de prompt do vault (fora da galeria) é o exemplo real de variável com descrição.
    @Test("Template de prompt: {{VARIAVEL}} com a descrição; {{title}} e {{date}} fora do bloco não contam")
    func template() throws {
        let path = "3. Recursos/Templates/Prompt.md"
        let text = try String(contentsOf: TestSupport.vaultCopia.appending(path: path), encoding: .utf8)
        #expect(!PromptLibrary.isCandidate(path), "o template não aparece na galeria")
        let item = try #require(PromptLibrary.item(path: path, text: text))
        let block = try #require(item.block)
        #expect(block.text == Self.handExtract(text))
        #expect(block.variables.map(\.name) == ["VARIAVEL"])
        let description = try #require(block.variables.first?.description)
        #expect(description.hasPrefix("o que preencher antes de enviar"))
        #expect(!block.filled(["VARIAVEL": "x"]).contains("{{"))
    }
}
