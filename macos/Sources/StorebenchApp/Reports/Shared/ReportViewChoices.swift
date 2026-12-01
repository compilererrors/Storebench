import StorebenchCore
import SwiftUI

extension View {
    func reportChoices<Value: Codable & Equatable>(_ key: String, _ value: Binding<Value>) -> some View {
        modifier(RememberReportChoices(key: key, value: value))
    }
}

private struct RememberReportChoices<Value: Codable & Equatable>: ViewModifier {
    let key: String
    @Binding var value: Value
    @Environment(\.collectionPersistence) private var persistence
    @State private var ready = false
    @State private var loadedKey = ""
    @State private var last: Value?
    @State private var write: Task<Void, Never>?
    private var storageKey: String { CollectionViewPreferences.key([persistence.view, key]) }

    func body(content: Content) -> some View {
        content.task(id: persistence.taskIdentity + storageKey) {
            ready = false
            let key = storageKey, initial = value
            guard !persistence.view.isEmpty, let session = persistence.store as? WorkspaceSession else { return }
            await write?.value
            do {
                let data = try await session.reportViewChoices(key)
                guard !Task.isCancelled, key == storageKey else { return }
                let saved = try data.map { try JSONDecoder().decode(Value.self, from: $0) }
                let current = value
                if current == initial, let saved { value = saved }
                last = current == initial ? saved ?? initial : initial
                loadedKey = key
                ready = true
                save(value)
            } catch { ready = false }
        }
        .onChange(of: value) { _, next in save(next) }
        .onDisappear { save(value) }
    }

    private func save(_ next: Value) {
        guard ready, loadedKey == storageKey, let previous = last, previous != next,
              let session = persistence.store as? WorkspaceSession,
              let before = try? JSONEncoder().encode(previous), let after = try? JSONEncoder().encode(next) else { return }
        last = next
        let priorWrite = write, key = loadedKey
        write = Task {
            await priorWrite?.value
            try? await session.saveReportViewChoices(key, previous: before, value: after)
        }
    }
}
