import Foundation

/// Regra 13: toda leitura e gravação do vault passa por um `NSFileCoordinator`. Assim o iCloud não troca o
/// arquivo no meio de uma leitura ou gravação do app, e os `NSFilePresenter` (as notas abertas, aqui e em
/// outros apps que os usam) ficam sabendo das mudanças.
///
/// `presenter`: o presenter de quem grava, que assim não é avisado da própria gravação.
nonisolated enum FileCoordination {
    static func read<T>(_ url: URL, presenter: NSFilePresenter? = nil, _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator(filePresenter: presenter)
            .coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
                result = Result { try body(url) }
            }
        return try finish(result, coordinationError)
    }

    static func write<T>(_ url: URL, presenter: NSFilePresenter? = nil,
                         options: NSFileCoordinator.WritingOptions = .forReplacing,
                         _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator(filePresenter: presenter)
            .coordinate(writingItemAt: url, options: options, error: &coordinationError) { url in
                result = Result { try body(url) }
            }
        return try finish(result, coordinationError)
    }

    /// Mover `source` para dentro de `folder` (o nome final só se sabe lá dentro). `body` devolve o destino.
    static func move(_ source: URL, into folder: URL, presenter: NSFilePresenter? = nil,
                     _ body: (URL, URL) throws -> URL) throws -> URL {
        var coordinationError: NSError?
        var result: Result<URL, Error>?
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        coordinator.coordinate(writingItemAt: source, options: .forMoving,
                               writingItemAt: folder, options: [], error: &coordinationError) { source, folder in
            result = Result {
                let destination = try body(source, folder)
                coordinator.item(at: source, didMoveTo: destination)
                return destination
            }
        }
        return try finish(result, coordinationError)
    }

    /// Conteúdo e data do arquivo, numa leitura coordenada; `nil` se o arquivo não existe.
    static func contents(of url: URL, presenter: NSFilePresenter? = nil) throws -> (data: Data, modified: Date?)? {
        try read(url, presenter: presenter) { url in
            guard let data = FileManager.default.contents(atPath: url.path) else { return nil }
            let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            return (data, modified)
        }
    }

    private static func finish<T>(_ result: Result<T, Error>?, _ error: NSError?) throws -> T {
        if let result { return try result.get() }
        throw error ?? CocoaError(.fileReadUnknown)
    }
}

/// Leitura coordenada para quem só lê (índice, Bases, prompts, templates).
nonisolated enum VaultFiles {
    static func data(_ url: URL) -> Data? {
        (try? FileCoordination.contents(of: url))??.data
    }

    /// UTF-8 estrito: `nil` se o arquivo não existe ou não é UTF-8.
    static func text(_ url: URL) -> String? {
        data(url).flatMap { String(data: $0, encoding: .utf8) }
    }
}
