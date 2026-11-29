import Foundation

// (mu + lambda) evolution of whole genomes (body + controller).
//
// Each generation: lambda children are made by mutating parents picked by tournament from
// the mu survivors, every child is simulated (in parallel, one physics episode per core),
// and the best mu of parents + children survive. Everything is driven by one seeded
// generator and episodes are deterministic, so a run is reproducible from its seed
// whatever the number of cores.

struct Individual: Codable, Equatable {
    var genome: Genome
    var eval: Evaluation
    var id: Int
    var parent: Int?
    var born: Int                 // generation
}

struct GenerationStats: Codable, Equatable {
    var generation: Int
    var best: Double
    var mean: Double              // over the survivors
    var bestCells: Int
    var bestMuscles: Int
    var seconds: Double
}

struct EvolutionConfig: Codable, Equatable {
    var seed: UInt64 = 1
    var mu = 16
    var lambda = 32
    var tournament = 3
    var size = GridSize()
    var walkSteps = Episode.walkSteps
    /// At most this many survivors may share one body shape (occupancy, up to translation).
    /// Without it the whole population collapses onto one body within ~100 generations and
    /// only the controller keeps changing. 0 turns it off.
    var maxPerBody = 2
}

final class Evolution {
    /// episodes simulated at once; set to 1 for a strictly serial run
    nonisolated(unsafe) static var workers = max(1, ProcessInfo.processInfo.activeProcessorCount - 2)

    let config: EvolutionConfig
    private(set) var rng: SplitMix64
    private(set) var population: [Individual] = []     // survivors, best first
    private(set) var history: [GenerationStats] = []
    private(set) var generation = 0
    private(set) var evaluations = 0
    private var nextId = 0

    init(config: EvolutionConfig) {
        self.config = config
        rng = SplitMix64(seed: config.seed)
    }

    var best: Individual? { population.first }

    /// Evaluates genomes in parallel, keeping their order.
    func evaluateAll(_ genomes: [Genome]) -> [Evaluation] {
        var out = [Evaluation?](repeating: nil, count: genomes.count)
        let lock = NSLock()
        let walk = config.walkSteps
        var next = 0
        // a fixed number of workers pulling episodes off a shared counter, so a couple of
        // cores stay free for the window
        DispatchQueue.concurrentPerform(iterations: max(1, min(Evolution.workers, genomes.count))) { _ in
            while true {
                lock.lock()
                let i = next
                next += 1
                lock.unlock()
                if i >= genomes.count { return }
                let e = Episode.evaluate(genomes[i], walkSteps: walk)
                lock.lock(); out[i] = e; lock.unlock()
            }
        }
        evaluations += genomes.count
        return out.map { $0! }
    }

    private func makeIndividuals(_ genomes: [Genome], parents: [Int?]) -> [Individual] {
        let evals = evaluateAll(genomes)
        return genomes.indices.map { i in
            nextId += 1
            return Individual(genome: genomes[i], eval: evals[i], id: nextId, parent: parents[i], born: generation)
        }
    }

    /// Ties are broken by id so the order never depends on sorting stability.
    private func rank(_ a: Individual, _ b: Individual) -> Bool {
        a.eval.fitness != b.eval.fitness ? a.eval.fitness > b.eval.fitness : a.id < b.id
    }

    /// Generation 0: mu + lambda random bodies; the best mu survive.
    func start() {
        let t0 = Date()
        let genomes = (0..<(config.mu + config.lambda)).map { _ in Genome.random(&rng, size: config.size) }
        let all = makeIndividuals(genomes, parents: [Int?](repeating: nil, count: genomes.count))
        population = survivors(all)
        record(seconds: Date().timeIntervalSince(t0))
    }

    func step() {
        if population.isEmpty { start(); return }
        let t0 = Date()
        generation += 1
        var genomes: [Genome] = [], parents: [Int?] = []
        for _ in 0..<config.lambda {
            // tournament among the survivors (they are sorted, so the lowest index wins)
            var pick = rng.int(population.count)
            for _ in 1..<config.tournament { pick = min(pick, rng.int(population.count)) }
            genomes.append(population[pick].genome.mutated(&rng))
            parents.append(population[pick].id)
        }
        let children = makeIndividuals(genomes, parents: parents)
        population = survivors(population + children)
        record(seconds: Date().timeIntervalSince(t0))
    }

    /// The best mu, skipping bodies that already fill their quota.
    private func survivors(_ pool: [Individual]) -> [Individual] {
        let sorted = pool.sorted(by: rank)
        guard config.maxPerBody > 0 else { return Array(sorted.prefix(config.mu)) }
        var count: [String: Int] = [:]
        var out: [Individual] = [], spill: [Individual] = []
        for ind in sorted {
            let key = ind.genome.shapeKey
            if count[key, default: 0] < config.maxPerBody {
                count[key, default: 0] += 1
                out.append(ind)
                if out.count == config.mu { return out }
            } else {
                spill.append(ind)
            }
        }
        return out + spill.prefix(config.mu - out.count)
    }

    private func record(seconds: Double) {
        let fit = population.map(\.eval.fitness)
        let b = population[0]
        history.append(GenerationStats(generation: generation, best: fit[0], mean: fit.reduce(0, +) / Double(fit.count),
                                       bestCells: b.genome.cellCount, bestMuscles: b.genome.muscleCount, seconds: seconds))
    }

    // MARK: saving

    struct Snapshot: Codable {
        var config: EvolutionConfig
        var generation: Int
        var evaluations: Int
        var history: [GenerationStats]
        var population: [Individual]
        /// enough to continue the run exactly where it stopped
        var rngState: UInt64
        var nextId: Int
    }

    var snapshot: Snapshot {
        Snapshot(config: config, generation: generation, evaluations: evaluations, history: history,
                 population: population, rngState: rng.state, nextId: nextId)
    }

    /// Continues a saved run: stepping it gives the same generations the original run would have.
    init(snapshot s: Snapshot) {
        config = s.config
        rng = SplitMix64(seed: 0)
        rng.state = s.rngState
        population = s.population
        history = s.history
        generation = s.generation
        evaluations = s.evaluations
        nextId = s.nextId
    }

    func save(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(snapshot).write(to: url)
    }

    static func load(_ url: URL) throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
    }
}
