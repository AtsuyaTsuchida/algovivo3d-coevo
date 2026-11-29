import Foundation

/// One evaluation of a genome: build the body, let it settle, run the controller, measure.
/// Also used by the window to play the current champion, step by step.
final class Episode {
    static let settleSteps = 30          // 1 s with h = 0.033, as in algovivo3d
    static let walkSteps = 200           // about 6.6 s

    let genome: Genome
    let built: Genome.Built
    let system = System<Float>()
    private(set) var stepIndex = 0
    private(set) var t = 0.0              // controller time, starts after settling
    private(set) var start: SIMD3<Double>?
    private(set) var diverged = false

    init(_ genome: Genome) {
        self.genome = genome
        built = genome.build()
        let c = built.creature
        system.set(pos: c.pos, tets: c.tets, muscles: c.muscles)
    }

    var creature: Creature { built.creature }

    /// The muscle command of every group at controller time t.
    func applyController() {
        let g = genome
        for (gi, group) in built.creature.groups.enumerated() {
            let s = 0.5 * (1 + sin(2 * Double.pi * (g.freq * t + built.groupPhase[gi])))
            let a = min(max(1 - g.amp * s, Genome.aMin), 1)
            for m in group.muscleIds { system.a[m] = Float(a) }
        }
    }

    func step() {
        if stepIndex < Episode.settleSteps {
            for i in 0..<system.numMuscles { system.a[i] = 1 }
        } else {
            t += system.h
            applyController()
        }
        system.step()
        stepIndex += 1
        if stepIndex == Episode.settleSteps { start = system.centroid() }
        if !diverged {
            let c = system.centroid()
            if !c.x.isFinite || !c.y.isFinite || !c.z.isFinite || abs(c.x) > 1e4 { diverged = true }
        }
    }

    /// Horizontal distance travelled since the controller took over (any direction).
    var distance: Double {
        guard let start, !diverged else { return 0 }
        let c = system.centroid()
        return ((c.x - start.x) * (c.x - start.x) + (c.z - start.z) * (c.z - start.z)).squareRoot()
    }

    var walkTime: Double { Double(max(0, stepIndex - Episode.settleSteps)) * system.h }

    /// Runs the whole episode and returns the fitness.
    static func evaluate(_ genome: Genome, walkSteps: Int = Episode.walkSteps) -> Evaluation {
        let e = Episode(genome)
        for _ in 0..<(settleSteps + walkSteps) {
            e.step()
            if e.diverged { break }
        }
        return Evaluation(fitness: e.diverged ? 0 : e.distance, diverged: e.diverged,
                          vertices: e.system.numVertices, steps: e.stepIndex)
    }
}

struct Evaluation: Codable, Equatable {
    var fitness: Double
    var diverged: Bool
    var vertices: Int
    var steps: Int
}
