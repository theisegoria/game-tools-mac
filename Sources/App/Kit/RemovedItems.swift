import Foundation
import GTCore

/// Earlier versions and removed assets stay in .gametools/removed, so that undo can bring them back. Only a person can delete them,
/// and only here: this is no command, so the command line and agents don't have it.
extension ProjectSession {
    /// File > Empty Removed Items…
    public func askToEmptyRemoved() async { await askToEmpty(again: false) }

    private func askToEmpty(again: Bool) async {
        guard !questions.contains(where: { $0.choices.contains { $0.id == "empty" } }) else { return }   // asked twice
        do {
            let items = try await store.removedItems()
            for notice in await store.takeNotices() { tellNotice(notice) }   // before it is deleted
            guard items.count > 0 else { return needsRefresh(.assets) }
            ask(Question(title: String(localized: "Empty the removed items?"), message: Self.message(items, again: again), choices: [
                .init("empty", String(localized: "Delete"), .destructive) { [weak self] in Task { await self?.empty(items) } },
                Question.cancel(isDefault: true),
            ]))
        } catch { tell(error) }
    }

    /// How many, how large, and what can't be undone or redone afterwards.
    static func message(_ items: RemovedItems, again: Bool = false) -> String {
        var parts = [String(localized: "\(items.count) removed items, \(items.bytes.formatted(.byteCount(style: .file)))."),
                     String(localized: "These are earlier versions and removed assets. They are deleted at once and can't be brought back.")]
        if again { parts.insert(String(localized: "This changed after you were asked, so please look again."), at: 0) }
        func list(_ steps: [ProjectStep]) -> String {
            // The newest say most, and an alert has no room for hundreds.
            let shown = steps.suffix(6).reversed().map(StepText.menu), rest = steps.count - shown.count
            return (shown + (rest > 0 ? [String(localized: "and \(rest) more steps")] : [])).joined(separator: "\n")
        }
        let done = items.steps.filter { !$0.isUndone }, undone = items.steps.filter(\.isUndone)
        if !done.isEmpty { parts.append(String(localized: "You can no longer undo:") + "\n" + list(done)) }
        if !undone.isEmpty { parts.append(String(localized: "You can no longer redo:") + "\n" + list(undone.reversed())) }
        if items.steps.isEmpty { parts.append(String(localized: "Undo and redo stay as they are.")) }
        return parts.joined(separator: "\n\n")
    }

    /// Exactly what the question named. When that changed meanwhile, the person is asked again.
    private func empty(_ items: RemovedItems) async {
        do {
            try await store.emptyRemoved(items)
            addEvent(String(localized: "Emptied the removed items: \(items.bytes.formatted(.byteCount(style: .file)))"), command: "", caller: .hand)
        } catch let error as CommandError where error.code == "approval.changed" { return await askToEmpty(again: true) } catch { tell(error) }
        needsRefresh(.assets)
    }

    /// Nothing failed, but the person should know, for example that another program wrote into a version that was put away.
    func tellNotice(_ notice: String) {
        tell(String(localized: "Something was saved into an older version"), tr(notice))
        addEvent(tr(notice), command: "", caller: .hand, failed: true)
    }
}
