import Foundation

/// Regra 13: a nota aberta como `NSFilePresenter`. O sistema (e o iCloud) avisa quando o arquivo muda,
/// muda de lugar ou ganha ou perde uma versão em conflito.
///
/// Só há avisos que não fazem quem grava esperar: nada de `savePresentedItemChanges` nem de
/// `relinquishPresentedItem…`. Esses pedem resposta, e a resposta precisaria da thread principal, que
/// pode estar ela mesma esperando a coordenação (o app grava na thread principal): o app travaria.
/// Edições pendentes já são protegidas pela conferência antes de salvar (regra 3).
nonisolated final class NotePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let onChange: @Sendable () -> Void

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "Cortex OS: nota aberta"
        presentedItemOperationQueue = queue
        self.onChange = onChange
    }

    func presentedItemDidChange() { onChange() }
    func presentedItemDidMove(to newURL: URL) { onChange() }
    func presentedItemDidGain(_ version: NSFileVersion) { onChange() }
    func presentedItemDidLose(_ version: NSFileVersion) { onChange() }
    func presentedItemDidResolveConflict(_ version: NSFileVersion) { onChange() }
}
