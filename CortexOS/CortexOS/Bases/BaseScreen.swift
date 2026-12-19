import os
import SwiftUI
import UniformTypeIdentifiers

/// Um `.base` aberto: as visões em abas, cada uma como tabela ou kanban (seção 2 da especificação).
/// O app só lê o `.base`; a única gravação é a do kanban, na nota do card.
struct BaseScreen: View {
    @Environment(VaultModel.self) private var vault
    let path: String
    let nav: Navigator

    @State private var loaded: Loaded?
    @State private var loadError: String?
    @State private var actionError: String?
    /// Ordem escolhida no cabeçalho da tabela: só na tela, nunca no `.base`.
    @State private var headerSort: [Int: BaseSort] = [:]

    private static let log = Logger(subsystem: "local.cortexos.CortexOS", category: "bases")

    struct Loaded: Equatable {
        let path: String
        let definition: BaseDefinition
        let results: [BaseViewResult]
    }

    private struct LoadKey: Equatable {
        let path: String
        let revision: Int
    }

    var body: some View {
        ZStack {
            if let loaded, loaded.path == path {
                content(loaded)
            } else if let loadError {
                ContentUnavailableView {
                    Label("Não foi possível abrir a Base", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: LoadKey(path: path, revision: vault.revision)) { await load() }
        .alert("Não foi possível mover o card", isPresented: Binding(get: { actionError != nil },
                                                                    set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: Carregar

    private func load() async {
        let url = vault.url(for: path)
        let vaultURL = vault.vaultURL
        let path = self.path
        let clock = ContinuousClock()
        let start = clock.now
        let outcome: Result<Loaded, Error> = await Task.detached(priority: .userInitiated) {
            do {
                guard let text = VaultFiles.text(url) else { throw CocoaError(.fileReadCorruptFile) }
                let definition = BaseDefinition(text: text)
                let records = BaseEngine.loadRecords(vaultURL: vaultURL)
                return .success(Loaded(path: path, definition: definition,
                                       results: BaseEngine.run(definition, records: records)))
            } catch {
                return .failure(error)
            }
        }.value
        guard !Task.isCancelled else { return }
        switch outcome {
        case .success(let result):
            if result != loaded { loaded = result }
            loadError = nil
            let elapsed = VaultModel.format(clock.now - start)
            Self.log.info("Base lida: \(result.results.count, privacy: .public) visões em \(elapsed, privacy: .public)")
        case .failure(let error):
            loaded = nil
            loadError = vault.file(at: path) == nil ? "Este arquivo não existe no vault." : error.localizedDescription
        }
    }

    // MARK: Abas

    @ViewBuilder
    private func content(_ loaded: Loaded) -> some View {
        if loaded.results.isEmpty {
            ContentUnavailableView {
                Label(VaultPath.baseName(path), systemImage: "tablecells")
            } description: {
                if loaded.definition.unsupported.isEmpty {
                    Text("Esta Base não tem visões.")
                } else {
                    Text(loaded.definition.unsupported.map(BaseDefinition.warning).joined(separator: "\n"))
                }
            }
        } else {
            let selected = min(nav.baseTab(for: path), loaded.results.count - 1)
            let result = loaded.results[selected]
            VStack(spacing: 0) {
                tabBar(loaded.results, selected: selected)
                Divider()
                viewContent(result)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func tabBar(_ results: [BaseViewResult], selected: Int) -> some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(results) { result in
                        Button { nav.setBaseTab(result.view.index, for: path) } label: {
                            Label(result.view.name, systemImage: result.view.kind == .kanban ? "rectangle.split.3x1" : "tablecells")
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(result.view.index == selected ? Color.accentColor.opacity(0.18) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(result.view.name)
                    }
                }
                .padding(.horizontal, 8)
            }
            let result = results[selected]
            if result.warnings.isEmpty {
                Text(result.rows.count == 1 ? "1 nota" : "\(result.rows.count) notas")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 12)
            }
        }
        .padding(.vertical, 6)
        .cortexStrip()
    }

    @ViewBuilder
    private func viewContent(_ result: BaseViewResult) -> some View {
        if !result.warnings.isEmpty {
            warnings(result.warnings)
        } else {
            switch result.view.kind {
            case .table:
                BaseTableView(view: result.view, rows: result.rows,
                              headerSort: Binding(get: { headerSort[result.view.index] },
                                                  set: { headerSort[result.view.index] = $0 }),
                              onOpen: { nav.open($0) })
            case .kanban:
                switch BaseEngine.columns(for: result.view, rows: result.rows) {
                case .success(let columns):
                    BaseKanbanView(view: result.view, columns: columns, onOpen: { nav.open($0) },
                                   onMove: { path, column, index in
                                       move(path, to: column, at: index, columns: columns, in: result.view)
                                   })
                case .failure(let warning):
                    warnings([warning.message])
                }
            }
        }
    }

    private func warnings(_ messages: [String]) -> some View {
        ContentUnavailableView {
            Label("Visão não mostrada", systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: 6) {
                ForEach(messages, id: \.self) { Text($0) }
                Text("Para não mostrar dados errados, o app não abre esta visão. Ela continua funcionando no Obsidian.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
        }
    }

    // MARK: Kanban

    private func move(_ cardPath: String, to column: BaseColumn, at index: Int, columns: [BaseColumn],
                      in view: BaseViewDefinition) {
        guard case .note(let property) = view.groupBy else { return }
        do {
            let writes = try BaseEngine.drop(cardPath, into: column, at: index, columns: columns)
            guard !writes.isEmpty else { return }
            try vault.moveCard(writes, property: property)
            Task { await load() }
        } catch {
            actionError = error.localizedDescription
        }
    }
}

// MARK: - Tabela

struct BaseTableView: View {
    let view: BaseViewDefinition
    let rows: [BaseRecord]
    @Binding var headerSort: BaseSort?
    let onOpen: (String) -> Void

    @State private var hovered: String?

    private var columns: [BaseProperty] { view.order.isEmpty ? [.fileName] : view.order }

    private func width(_ property: BaseProperty) -> CGFloat {
        property == .fileName ? 260 : 150
    }

    var body: some View {
        let shown = headerSort.map { BaseEngine.sorted(rows, by: [$0]) } ?? rows
        let total = columns.map(width).reduce(0, +)
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { offset, row in
                            rowView(row, striped: offset.isMultiple(of: 2))
                        }
                    }
                }
            }
            .frame(minWidth: total, alignment: .leading)
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView("Nenhuma nota nesta visão", systemImage: "tablecells")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            ForEach(columns, id: \.self) { column in
                Button { toggleSort(column) } label: {
                    HStack(spacing: 4) {
                        Text(view.title(for: column)).lineLimit(1)
                        if let sort = currentSort, sort.property == column {
                            Image(systemName: sort.ascending ? "chevron.up" : "chevron.down")
                                .font(.caption2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(width: width(column), height: 28, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .help(headerSort?.property == column
                      ? "Inverter a ordem (só na tela)" : "Ordenar por \(view.title(for: column)) (só na tela, o .base não muda)")
            }
            if headerSort != nil {
                Button("Ordem da Base") { headerSort = nil }
                    .buttonStyle(.link)
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .help("Volta à ordem definida no .base")
            }
        }
        .cortexStrip()
    }

    /// A ordem que está valendo: a do cabeçalho ou a primeira chave do `sort` do `.base`.
    private var currentSort: BaseSort? { headerSort ?? view.sort.first }

    private func toggleSort(_ column: BaseProperty) {
        if let sort = currentSort, sort.property == column {
            headerSort = BaseSort(property: column, ascending: !sort.ascending)
        } else {
            headerSort = BaseSort(property: column, ascending: true)
        }
    }

    private func rowView(_ row: BaseRecord, striped: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(columns, id: \.self) { column in
                cell(row, column)
                    .padding(.horizontal, 8)
                    .frame(width: width(column), height: 26, alignment: .leading)
            }
        }
        .background(hovered == row.path ? Color.accentColor.opacity(0.12)
                    : striped ? Color.primary.opacity(0.035) : .clear)
        .contentShape(Rectangle())
        .onHover { inside in hovered = inside ? row.path : (hovered == row.path ? nil : hovered) }
        .onTapGesture { onOpen(row.path) }
        .help(row.path)
    }

    @ViewBuilder
    private func cell(_ row: BaseRecord, _ column: BaseProperty) -> some View {
        switch column {
        case .fileName:
            Label(row.displayName, systemImage: VaultItemKind(path: row.path).systemImage)
                .lineLimit(1)
                .foregroundStyle(Color.accentColor)
        case .note:
            let value = row.value(column)
            if case .bool(let flag) = value {
                Image(systemName: flag ? "checkmark.square.fill" : "square")
                    .foregroundStyle(flag ? Color.accentColor : .secondary)
            } else {
                Text(value.display)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(value.display)
            }
        }
    }
}

// MARK: - Kanban

struct BaseKanbanView: View {
    let view: BaseViewDefinition
    let columns: [BaseColumn]
    let onOpen: (String) -> Void
    /// Card, coluna de destino e posição entre os outros cards dela.
    let onMove: (String, BaseColumn, Int) -> Void

    /// Recolher e abrir colunas muda só a tela (o `collapsedColumns` do `.base` é o ponto de partida).
    @State private var collapsed: [String: Bool] = [:]
    /// Onde o card vai cair enquanto ele é arrastado (para a linha de inserção).
    @State private var slot: KanbanDrop.Slot?
    /// Card sendo arrastado, só para a linha de inserção: o card que muda é sempre o do arrasto.
    @State private var dragging: String?
    @State private var frames: [String: CGRect] = [:]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(columns) { column in
                    columnView(column)
                }
            }
            .padding(12)
        }
        .onPreferenceChange(KanbanCardFrames.self) { frames = $0 }
    }

    private func isCollapsed(_ column: BaseColumn) -> Bool { collapsed[column.name] ?? column.collapsed }

    @ViewBuilder
    private func columnView(_ column: BaseColumn) -> some View {
        let isTarget = slot?.column == column.name
        let space = "kanban:" + column.name
        Group {
            if isCollapsed(column) {
                VStack(spacing: 8) {
                    collapseButton(column)
                    Text("\(column.cards.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Text(column.name)
                        .font(.callout.weight(.semibold))
                        .fixedSize()
                        .rotationEffect(.degrees(90))
                        .frame(width: 24, height: 160)
                    Spacer(minLength: 0)
                }
                .frame(width: 44)
                .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(column.name).font(.headline).lineLimit(1)
                        Text("\(column.cards.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        collapseButton(column)
                    }
                    .padding(.horizontal, 4)
                    ScrollView(.vertical) {
                        VStack(spacing: 8) {
                            ForEach(column.cards) { card in
                                BaseCardView(card: card, view: view)
                                    .opacity(dragging == card.path && slot != nil ? 0.45 : 1)
                                    .overlay(alignment: .top) { insertionLine(column, before: card) }
                                    .overlay(alignment: .bottom) { insertionLine(column, after: card) }
                                    .background {
                                        GeometryReader { geometry in
                                            Color.clear.preference(key: KanbanCardFrames.self,
                                                                   value: [card.path: geometry.frame(in: .named(space))])
                                        }
                                    }
                                    .onTapGesture { onOpen(card.path) }
                                    .onDrag {
                                        dragging = card.path
                                        return NSItemProvider(object: card.path as NSString)
                                    }
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.bottom, 8)
                    }
                    .overlay {
                        if column.cards.isEmpty {
                            Text("Solte um card aqui")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .frame(width: 270)
                .padding(8)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(isTarget ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            if isTarget {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
        }
        .coordinateSpace(name: space)
        .onDrop(of: [.plainText], delegate: KanbanDrop(
            column: column, board: Set(columns.flatMap { $0.cards.map(\.path) }), collapsed: isCollapsed(column),
            frames: frames, dragging: dragging, slot: $slot,
            onDrop: { path, index in
                dragging = nil
                onMove(path, column, index)
            }))
    }

    /// Linha de inserção: antes do card que vai ficar logo abaixo do card solto.
    @ViewBuilder
    private func insertionLine(_ column: BaseColumn, before card: BaseRecord) -> some View {
        let others = column.cards.filter { $0.path != dragging }
        if let slot, slot.column == column.name, slot.index < others.count, others[slot.index].path == card.path {
            Capsule().fill(Color.accentColor).frame(height: 3).offset(y: -6)
        }
    }

    /// Linha de inserção depois do último card (soltar no fim da coluna).
    @ViewBuilder
    private func insertionLine(_ column: BaseColumn, after card: BaseRecord) -> some View {
        let others = column.cards.filter { $0.path != dragging }
        if let slot, slot.column == column.name, !others.isEmpty, slot.index == others.count,
           others.last?.path == card.path {
            Capsule().fill(Color.accentColor).frame(height: 3).offset(y: 6)
        }
    }

    private func collapseButton(_ column: BaseColumn) -> some View {
        Button { collapsed[column.name] = !isCollapsed(column) } label: {
            Image(systemName: isCollapsed(column) ? "chevron.right" : "chevron.left")
        }
        .buttonStyle(.borderless)
        .help(isCollapsed(column) ? "Abrir a coluna (só na tela)" : "Recolher a coluna (só na tela)")
    }
}

/// Posição dos cards, no espaço de coordenadas da coluna de cada um.
private struct KanbanCardFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Soltar um card numa coluna. A posição segue o Base Board: o card entra antes do primeiro dos outros
/// cards cujo meio fica abaixo do ponteiro; numa coluna recolhida, no fim.
struct KanbanDrop: DropDelegate {
    struct Slot: Equatable {
        let column: String
        let index: Int
    }

    let column: BaseColumn
    /// Os cards do quadro: só eles podem ser soltos (um texto arrastado de outro lugar não grava nada).
    let board: Set<String>
    let collapsed: Bool
    let frames: [String: CGRect]
    let dragging: String?
    @Binding var slot: Slot?
    let onDrop: (String, Int) -> Void

    static func index(at y: CGFloat, cards: [BaseRecord], excluding path: String?, frames: [String: CGRect],
                      collapsed: Bool) -> Int {
        let others = cards.filter { $0.path != path }
        if collapsed { return others.count }
        return others.prefix { (frames[$0.path]?.midY ?? .infinity) <= y }.count
    }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.plainText]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let index = Self.index(at: info.location.y, cards: column.cards, excluding: dragging, frames: frames,
                               collapsed: collapsed)
        let next = Slot(column: column.name, index: index)
        if slot != next { slot = next }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if slot?.column == column.name { slot = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        slot = nil
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        let y = info.location.y
        let column = column, board = board, frames = frames, collapsed = collapsed, onDrop = onDrop
        Task { @MainActor in
            // O card que muda é o que veio no arrasto (o caminho da nota), nunca um que ficou na memória.
            guard let path = await Self.loadPath(provider), board.contains(path) else { return }
            onDrop(path, Self.index(at: y, cards: column.cards, excluding: path, frames: frames, collapsed: collapsed))
        }
        return true
    }

    private nonisolated static func loadPath(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                continuation.resume(returning: (object as? NSString).map(String.init))
            }
        }
    }
}

/// Card do Base Board: nome da nota, até 6 propriedades da visão (4 à vista) e as tags coloridas.
struct BaseCardView: View {
    let card: BaseRecord
    let view: BaseViewDefinition

    @State private var showAll = false

    private struct Chip: Hashable {
        let name: String
        let value: String
    }

    /// O texto que o Base Board mostra de um valor, ou `nil` se o valor é "falso" para ele
    /// (vazio, `false`, `0`, lista vazia).
    static func shown(_ value: BaseValue) -> String? {
        switch value {
        case .missing, .bool(false): nil
        case .text(let text) where text.isEmpty: nil
        case .number(let number, _) where number == 0: nil
        case .list(let items) where items.isEmpty: nil
        default: value.display.isEmpty ? nil : value.display
        }
    }

    private var chips: [Chip] {
        var result: [Chip] = []
        for property in view.order {
            guard result.count < 6, case .note(let name) = property, property != view.groupBy,
                  name != BaseEngine.orderProperty, let text = Self.shown(card.value(property)) else { continue }
            result.append(Chip(name: view.title(for: property), value: text))
        }
        return result
    }

    /// `cardTitleProperty`, quando a propriedade tem valor; senão, o nome da nota.
    private var title: String {
        view.cardTitle.flatMap { Self.shown(card.value($0)) } ?? card.displayName
    }

    var body: some View {
        let chips = self.chips
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.body.weight(.medium))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !chips.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(showAll ? chips : Array(chips.prefix(4)), id: \.self) { chip in
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(chip.name).foregroundStyle(.secondary)
                            Text(chip.value).lineLimit(1)
                        }
                        .font(.caption)
                    }
                    if chips.count > 4 {
                        Button(showAll ? "mostrar menos" : "+\(chips.count - 4) mais") { showAll.toggle() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
            let tags = card.tags
            if !tags.isEmpty {
                FlowTags(tags: tags, colors: view.tagColors)
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .help("\(card.path)\nClique para abrir; arraste para mudar \(view.groupBy?.id ?? "") ou a posição na coluna")
    }
}

/// Tags do card, quebrando a linha quando não cabem.
private struct FlowTags: View {
    let tags: [String]
    let colors: [String: String]

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(tags, id: \.self) { tag in
                let color = Color(hex: BaseEngine.tagColor(tag, custom: colors)) ?? .gray
                Text(tag)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.22), in: Capsule())
                    .overlay(Capsule().strokeBorder(color.opacity(0.6)))
            }
        }
    }
}

extension Color {
    /// `#rrggbb` (as cores do `tagColors` e do Base Board).
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(.sRGB,
                  red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}
