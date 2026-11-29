import Foundation

/// Runs an Evolution on a background queue, one generation at a time, and hands value
/// copies of its state to the main thread. The Evolution object itself is only ever
/// touched on `queue`.
final class Runner {
    struct State {
        var generation: Int
        var evaluations: Int
        var history: [GenerationStats]
        var population: [Individual]
        var config: EvolutionConfig
    }

    private let queue = DispatchQueue(label: "coevo.evolution", qos: .userInitiated)
    private var evolution: Evolution
    private let lock = NSLock()
    private var wantRunning = false
    private var loopActive = false
    private var runToken = 0
    /// called on the main thread after every generation
    var onUpdate: ((State) -> Void)?

    init(config: EvolutionConfig) {
        evolution = Evolution(config: config)
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return wantRunning }

    private func state(of e: Evolution) -> State {
        State(generation: e.generation, evaluations: e.evaluations, history: e.history,
              population: e.population, config: e.config)
    }

    func start() {
        lock.lock()
        wantRunning = true
        let needLoop = !loopActive
        if needLoop { loopActive = true }
        let token = runToken
        lock.unlock()
        if needLoop { loop(token) }
    }

    func pause() {
        lock.lock(); wantRunning = false; lock.unlock()
    }

    /// One generation per queue item, so save / stepSync / replace can run in between.
    private func loop(_ token: Int) {
        queue.async {
            self.lock.lock()
            let go = self.wantRunning && token == self.runToken
            if !go { self.loopActive = false }
            self.lock.unlock()
            if !go { return }
            self.evolution.step()
            self.publish(token)
            self.loop(token)
        }
    }

    private func publish(_ token: Int) {
        let s = state(of: evolution)
        DispatchQueue.main.async {
            self.lock.lock()
            let current = token == self.runToken
            self.lock.unlock()
            if current { self.onUpdate?(s) }
        }
    }

    /// Replaces the run (new seed, or a loaded one). Waits for the generation in flight.
    func replace(with make: @escaping () -> Evolution) {
        lock.lock()
        wantRunning = false
        runToken += 1
        let token = runToken
        lock.unlock()
        let s: State = queue.sync {
            self.evolution = make()
            return self.state(of: self.evolution)
        }
        _ = token
        onUpdate?(s)
    }

    /// Runs `n` generations on the calling thread's behalf and returns when done (headless checks).
    func stepSync(_ n: Int) -> State {
        let s: State = queue.sync {
            for _ in 0..<n { evolution.step() }
            return state(of: evolution)
        }
        onUpdate?(s)
        return s
    }

    func save(to url: URL) throws {
        try queue.sync { try evolution.save(to: url) }
    }
}
