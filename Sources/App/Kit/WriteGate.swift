/// Lets one writing command run at a time, in order. A command reads a file, works on it and replaces it,
/// so two of them at once could lose the first one's change.
@MainActor final class WriteGate {
    private(set) var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !isBusy { isBusy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func leave() {
        if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() }
    }
}
