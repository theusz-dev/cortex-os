import Foundation
import os

/// Captura rápida (seção 4 da especificação): o texto vira um item `- texto` na última linha do Inbox.
nonisolated enum QuickCapture {
    static let inboxPath = "0. Inbox/Inbox.md"
    /// Recuo das linhas extras: a coluna do texto depois de `- `, então elas continuam no mesmo item.
    static let continuationIndent = "  "

    /// O item como vai para o Inbox: `- ` na primeira linha e as outras recuadas (linhas em branco ficam
    /// vazias). Espaços e linhas em branco nas pontas saem, e um `- ` que o usuário já digitou não é
    /// repetido. `nil` se não sobra texto.
    static func item(from text: String) -> String? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var lines = trimmed.components(separatedBy: "\n").map { line in
            String(line.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
        }
        if lines[0].hasPrefix("- ") {
            lines[0] = String(lines[0].dropFirst(2).drop { $0 == " " || $0 == "\t" })
        }
        return (["- " + lines[0]] + lines.dropFirst().map { $0.isEmpty ? "" : continuationIndent + $0 })
            .joined(separator: "\n")
    }

    /// O texto do Inbox com o item logo depois da última linha com texto. As linhas em branco do fim
    /// continuam no fim, e nada do que já existe muda: só entra uma quebra de linha antes, se a última
    /// linha não tiver uma. Um Inbox com quebras `\r\n` continua com `\r\n`.
    static func appending(_ item: String, to text: String) -> String {
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let item = newline == "\n" ? item : item.replacingOccurrences(of: "\n", with: newline)
        // Pelos bytes: para o Swift, "\r\n" é um caractere só. Os cortes caem sempre em bytes ASCII.
        let bytes = Array(text.utf8)
        let blank: Set<UInt8> = [UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"), UInt8(ascii: "\n")]
        guard let last = bytes.lastIndex(where: { !blank.contains($0) }) else {
            // Só linhas em branco (ou nada): o item entra antes delas.
            return item + newline + text
        }
        guard let lineEnd = bytes[last...].firstIndex(of: UInt8(ascii: "\n")) else {
            // A última linha com texto é a última do arquivo e não tem quebra.
            return text + newline + item
        }
        let head = String(decoding: bytes[...lineEnd], as: UTF8.self)
        let tail = String(decoding: bytes[(lineEnd + 1)...], as: UTF8.self)
        return head + item + newline + tail
    }

    /// Lê o Inbox do disco agora, acrescenta o item e grava com a conferência da camada de escrita
    /// (gravação atômica; se o arquivo mudou entre a leitura e a gravação, lê de novo). O `updated` muda
    /// só se a nota já o tem (regra 5).
    static func append(_ text: String, writer: VaultWriter, today: String = VaultDate.string()) throws {
        guard let item = item(from: text) else { return }
        for attempt in 1...3 {
            let data: Data
            let snapshot: FileSnapshot
            do {
                (data, snapshot) = try writer.read(inboxPath)
            } catch VaultWriteError.missing {
                throw CaptureError.missingInbox
            }
            guard let current = String(data: data, encoding: .utf8) else { throw CaptureError.notUTF8 }
            var source = NoteSource(current)
            // Só a linha do `updated` muda no frontmatter (regra 4).
            source.frontmatter?.touchUpdated(today: today)
            let updated = appending(item, to: source.joined())
            do {
                try writer.save(inboxPath, data: Data(updated.utf8), expecting: snapshot, action: .capture)
                return
            } catch VaultWriteError.conflict(_, existsOnDisk: true) where attempt < 3 {
                continue
            } catch VaultWriteError.conflict(_, existsOnDisk: false) {
                throw CaptureError.missingInbox
            }
        }
    }
}

nonisolated enum CaptureError: Error, Equatable, LocalizedError {
    case missingInbox
    case notUTF8
    case vaultNotReady
    /// O Inbox está aberto no app com um conflito sem resposta, ou com edição que não deu para gravar.
    case openInEditor(String)

    var errorDescription: String? {
        switch self {
        case .missingInbox:
            "\(QuickCapture.inboxPath) não existe no vault. O texto continua aqui."
        case .notUTF8:
            "\(QuickCapture.inboxPath) não está em UTF-8: o app não grava nele."
        case .vaultNotReady:
            "O vault ainda está abrindo. Tente de novo em um instante."
        case .openInEditor(let reason):
            reason
        }
    }
}

extension QuickCapture {
    private static let log = Logger(subsystem: "local.cortexos.CortexOS", category: "captura")

    /// Grava no Inbox sem passar por cima de nada aberto no app: cada documento aberto no Inbox grava
    /// primeiro o que está pendente; com conflito (ou se a gravação falhar), a captura não grava e diz por quê.
    /// Depois os documentos recarregam o Inbox com o item novo.
    @MainActor
    static func capture(_ text: String, writer: VaultWriter, openDocuments: [NoteDocument],
                        today: String = VaultDate.string()) throws {
        guard item(from: text) != nil else { return }
        let open = openDocuments.filter { $0.path == inboxPath }
        for document in open where document.isEditable {
            if document.conflict == nil { document.saveNow() }
            if document.conflict != nil {
                throw CaptureError.openInEditor("O Inbox está aberto no app com um conflito sem resposta. "
                                                + "Resolva o conflito na janela e grave de novo; o texto continua aqui.")
            }
            if document.hasUnsavedEdits {
                let reason = document.saveError.map { " (\($0))" } ?? ""
                throw CaptureError.openInEditor("A edição aberta do Inbox não foi gravada\(reason). O texto continua aqui.")
            }
        }
        try append(text, writer: writer, today: today)
        for document in open { document.diskMayHaveChanged() }
        log.info("Captura gravada no Inbox")
    }
}
