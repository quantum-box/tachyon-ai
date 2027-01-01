import Foundation

/// Unsent text and files stay in memory for this account only. A new chat
/// has no server ID, so keep it separately until the first send.
struct ChatDrafts {
    struct Draft {
        let id = UUID()
        var text = ""
        var files: [Attachment] = []
        var isEmpty: Bool {
            files.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        /// Opening a project and going straight back shouldn't make a new draft.
        var hasInput: Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || files.contains { $0.projectFileID == nil }
        }
    }

    struct Unsent: Identifiable {
        let draft: Draft
        let projectID: String?
        var id: UUID { draft.id }

        var title: String {
            let firstLine = draft.text.prefix(512).split(whereSeparator: \.isNewline).lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
            return firstLine.map { String($0.prefix(60)) } ?? draft.files.first?.filename ?? "新規チャット"
        }
    }

    var current = Draft()
    private var saved: [String: Draft] = [:]
    private(set) var unsent: [Unsent] = []

    func hasDraft(for id: String) -> Bool { saved[id] != nil }

    mutating func keepUnsent(_ message: ChatMessage, projectID: String?) {
        let request = Draft(text: message.text, files: message.files)
        if current.isEmpty {
            current = request
        } else {
            unsent.insert(Unsent(draft: request, projectID: projectID), at: 0)
        }
    }

    /// Returning from a Bot must not make a second copy of the active draft.
    func visibleUnsent(includeCurrent: Bool, projectID: String?) -> [Unsent] {
        guard includeCurrent, current.hasInput else { return unsent }
        return [Unsent(draft: current, projectID: projectID)] + unsent
    }

    /// Starting a fresh chat must never pick up an unrelated draft or
    /// attachment. Unsent chats are resumed explicitly from the sidebar.
    mutating func switchConversation(
        from old: String?, projectID: String? = nil, to next: String?, resuming draftID: UUID? = nil
    ) {
        if let old, old == next { return }
        if current.hasInput {
            if let old {
                saved[old] = current
            } else {
                unsent.insert(Unsent(draft: current, projectID: projectID), at: 0)
            }
        }

        if let next {
            current = saved.removeValue(forKey: next) ?? Draft()
        } else if let draftID, let index = unsent.firstIndex(where: { $0.id == draftID }) {
            current = unsent.remove(at: index).draft
        } else {
            current = Draft()
        }
    }

    mutating func discardUnsent(_ id: UUID) {
        if current.id == id {
            current = Draft()
        } else {
            unsent.removeAll { $0.id == id }
        }
    }

    mutating func remove(_ id: String) {
        saved.removeValue(forKey: id)
    }

    mutating func removeProjectFiles(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        func cleaned(_ draft: Draft) -> Draft {
            var copy = draft
            copy.files.removeAll { $0.projectFileID.map(ids.contains) == true }
            return copy
        }
        current = cleaned(current)
        saved = saved.mapValues(cleaned).filter { !$0.value.isEmpty }
        unsent = unsent.compactMap { item in
            let draft = cleaned(item.draft)
            return draft.isEmpty ? nil : Unsent(draft: draft, projectID: item.projectID)
        }
    }
}
