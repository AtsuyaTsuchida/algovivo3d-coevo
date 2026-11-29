import Foundation

// --self-test: the physics against the JavaScript original (Tests/reference.json, written by
// tools/make-reference.sh), the original's own checks, then the genome and the evolution.

private struct Checker {
    var failures = 0
    mutating func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  " + detail)")
        if !ok { failures += 1 }
    }
}

func referenceURL() -> URL? {
    let candidates = [
        Bundle.main.resourceURL?.appendingPathComponent("reference.json"),
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Tests/reference.json"),
    ]
    return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
}

private func floats(_ any: Any?) -> [Float] { (any as? [NSNumber] ?? []).map { $0.floatValue } }
private func ints(_ any: Any?) -> [Int] { (any as? [NSNumber] ?? []).map { $0.intValue } }

func runSelfTest() -> Bool {
    var c = Checker()

    // ------------------------------------------------------------ mesh vs JS
    guard let url = referenceURL(), let data = try? Data(contentsOf: url),
          let ref = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        print("FAIL  could not read Tests/reference.json (run tools/make-reference.sh)")
        return false
    }
    print("reference: \(url.path)")

    var creature = quadruped()
    creature.placeOnGround()
    let mesh = ref["mesh"] as! [String: Any]
    c.check("vertex positions match JS bit for bit", creature.pos == floats(mesh["pos"]),
            "\(creature.numVertices) vertices")
    let refTets = (mesh["tets"] as! [[NSNumber]]).map { $0.map(\.int32Value) }
    c.check("tetrahedra match JS", refTets == creature.tets.map { [$0.0, $0.1, $0.2, $0.3] },
            "\(creature.tets.count) tetrahedra")
    let refMuscles = (mesh["muscles"] as! [[NSNumber]]).map { $0.map(\.int32Value) }
    c.check("muscles match JS", refMuscles == creature.muscles.map { [$0.0, $0.1] },
            "\(creature.muscles.count) muscles")
    let refGroups = (mesh["groups"] as! [[String: Any]]).map { ($0["name"] as! String, ints($0["muscleIds"])) }
    c.check("muscle groups match JS",
            refGroups.map(\.0) == creature.groups.map(\.name) && refGroups.map(\.1) == creature.groups.map(\.muscleIds),
            "\(creature.groups.count) groups")
    c.check("surface faces match JS", ints(mesh["faces"]) == creature.faces.map(Int.init),
            "\(creature.faces.count / 3) triangles")
    let b = blob(size: 2)
    let blobRef = ref["blob"] as! [String: Any]
    c.check("blob mesh matches JS", b.pos == floats(blobRef["pos"]) && ints(blobRef["faces"]) == b.faces.map(Int.init))

    // ------------------------------------------------------------ rest state
    do {
        let s = System<Double>()
        s.set(pos: b.pos, tets: b.tets, muscles: b.muscles)
        let e = s.pos.withUnsafeBufferPointer { s.tetsEnergy($0.baseAddress!, nil, 0) }
        c.check("elastic energy vanishes in the rest configuration", abs(e) < 1e-6, "E = \(e)")
    }

    // ------------------------------------------------------------ gradient check (Double storage)
    do {
        let s = System<Double>()
        s.set(pos: b.pos, tets: b.tets, muscles: b.muscles)
        let n = s.numVertices * 3
        var seed: UInt64 = 7
        func rand() -> Double {
            seed = (seed &* 1103515245 &+ 12345) % 2147483648
            return Double(seed) / 2147483648 - 0.5
        }
        var x = s.pos
        for i in 0..<n {
            x[i] += rand() * 0.15
            s.pos[i] += rand() * 0.05
            s.y[i] = x[i] + rand() * 0.05
        }
        for i in 0..<(n / 3) { x[i * 3 + 1] -= 0.2 }       // push into the ground
        for i in 0..<s.numMuscles { s.a[i] = 0.5 + 0.4 * rand() }
        s.grab = Grab(vertexId: 3, target: SIMD3(0.1, 0.5, -0.2))

        var grad = [Double](repeating: 0, count: n)
        _ = s.loss(x, grad: &grad)
        let eps = 1e-6
        var maxRel = 0.0
        for i in 0..<n {
            let p = x[i]
            x[i] = p + eps; let e1 = s.loss(x)
            x[i] = p - eps; let e0 = s.loss(x)
            x[i] = p
            let fd = (e1 - e0) / (2 * eps)
            maxRel = max(maxRel, abs(fd - grad[i]) / max(1, abs(fd)))
        }
        c.check("analytic gradient matches finite differences (all terms + grab)", maxRel < 1e-4,
                String(format: "max relative error = %.2e", maxRel))
    }

    // ------------------------------------------------------------ trajectories vs JS
    let runs = ref["runs"] as! [String: Any]
    for gaitName in ["evolved", "sprint", "trot"] {
        let run = runs[gaitName] as! [String: Any]
        let snaps = run["snaps"] as! [String: [String: Any]]
        let refIters = ints(run["iters"])
        let refCentroids = (run["centroids"] as! [[NSNumber]]).map { SIMD3($0[0].doubleValue, $0[1].doubleValue, $0[2].doubleValue) }

        var cr = quadruped(); cr.placeOnGround()
        let sys = System<Float>()
        sys.set(pos: cr.pos, tets: cr.tets, muscles: cr.muscles)
        let cpg = Cpg(creature: cr, params: gaits.first { $0.name == gaitName }!.params)
        var iters: [Int] = [], firstDiverged: Int? = nil
        var exactUpTo = 0
        var report: [String] = []
        for step in 1...230 {
            if step <= 30 { for i in 0..<sys.numMuscles { sys.a[i] = 1 } } else { cpg.step(sys) }
            sys.step()
            iters.append(sys.lastOptimIters)
            if let snap = snaps[String(step)] {
                let rp = floats(snap["pos"]), rv = floats(snap["vel"]), ra = floats(snap["a"])
                var dp: Float = 0
                for i in 0..<rp.count { dp = max(dp, abs(rp[i] - sys.pos[i])) }
                let exact = rp == sys.pos && rv == sys.vel && ra == sys.a
                if exact && firstDiverged == nil { exactUpTo = step }
                if !exact && firstDiverged == nil { firstDiverged = step }
                report.append("\(step):\(exact ? "=" : String(format: "%.1e", dp))")
            }
        }
        c.check("\(gaitName): bit-identical to JS (positions, velocities, muscles) through step 230", exactUpTo == 230,
                "max |dx| at " + report.joined(separator: " "))
        c.check("\(gaitName): optimizer iteration counts match JS on every step", iters == refIters)
        let fwd = sys.centroid().x - refCentroids[29].x
        let refFwd = refCentroids[229].x - refCentroids[29].x
        c.check("\(gaitName): distance walked in 200 steps equals JS", fwd == refFwd,
                String(format: "swift %.4f m, js %.4f m", fwd, refFwd))
    }

    // ------------------------------------------------------------ falling body
    do {
        var cr = quadruped(); cr.placeOnGround(clearance: 0.4)
        let s = System<Float>()
        s.set(pos: cr.pos, tets: cr.tets, muscles: cr.muscles)
        for _ in 0..<Int((3 / s.h).rounded()) { s.step() }
        var finite = true, minY = Double.infinity, maxSpeed = 0.0
        for i in 0..<s.numVertices {
            for j in 0..<3 {
                let p = Double(s.pos[i * 3 + j]), v = Double(s.vel[i * 3 + j])
                if !p.isFinite || !v.isFinite { finite = false }
                maxSpeed = max(maxSpeed, abs(v))
            }
            minY = min(minY, Double(s.pos[i * 3 + 1]))
        }
        let cen = s.centroid()
        c.check("a dropped body stays finite", finite)
        c.check("a dropped body comes to rest", maxSpeed < 0.1, String(format: "max |v| = %.4f", maxSpeed))
        c.check("a dropped body does not sink through the ground", minY > -0.05, String(format: "min y = %.4f", minY))
        c.check("a dropped body does not collapse", cen.y > 0.15, String(format: "centroid y = %.3f", cen.y))
    }

    // ============================================================ genome
    do {
        var rng = SplitMix64(seed: 11)
        var allOK = true, sizes: [Int] = []
        var musclesOK = true, closedOK = true, restOK = true
        for _ in 0..<200 {
            var g = Genome.random(&rng)
            for _ in 0..<20 {
                g.mutateOnce(&rng)
                if !g.isConnected() || g.cellCount < Genome.minCells || !(0...Genome.ampMax).contains(g.amp)
                    || !Genome.freqRange.contains(g.freq) || g.phase.contains(where: { !(0..<1).contains($0) }) {
                    allOK = false
                }
            }
            sizes.append(g.cellCount)
            let b = g.build()
            if b.creature.muscles.count != 4 * g.muscleCount || b.creature.groups.count != g.muscleCount { musclesOK = false }
            // every muscle sits on an edge of its cell: rest length = cell size
            let s = System<Double>()
            s.set(pos: b.creature.pos, tets: b.creature.tets, muscles: b.creature.muscles)
            if s.l0.contains(where: { abs($0 - 0.2) > 1e-6 }) { musclesOK = false }
            // the surface is closed: every surface edge belongs to an even number of triangles
            // (2, or 4 where two cells touch only along an edge)
            var edgeCount: [UInt32: Int] = [:]
            let f = b.creature.faces
            for i in stride(from: 0, to: f.count, by: 3) {
                for (x, y) in [(0, 1), (1, 2), (2, 0)] {
                    let a = f[i + x], c = f[i + y]
                    edgeCount[UInt32(min(a, c)) << 16 | UInt32(max(a, c)), default: 0] += 1
                }
            }
            if edgeCount.values.contains(where: { $0 % 2 != 0 }) { closedOK = false }
            // J = 1 everywhere at rest
            let e = s.pos.withUnsafeBufferPointer { s.tetsEnergy($0.baseAddress!, nil, 0) }
            if abs(e) > 1e-6 { restOK = false }
        }
        c.check("4000 mutations keep bodies connected and genes in range", allOK,
                "cells \(sizes.min()!)...\(sizes.max()!)")
        c.check("every muscle cell gets 4 edge muscles of rest length = cell size", musclesOK)
        c.check("every built body has a closed surface", closedOK)
        c.check("every built body is at rest with zero elastic energy", restOK)

        var g = Genome(size: GridSize())
        for (i, j, k) in [(0, 0, 0), (1, 0, 0), (2, 0, 0)] { g.cells[g.index(i, j, k)] = .passive }
        c.check("connectivity: a straight bar is connected", g.isConnected())
        g.cells[g.index(1, 0, 0)] = .empty
        c.check("connectivity: removing its middle splits it", !g.isConnected())
    }

    // ============================================================ muscles move tissue
    do {
        var g = Genome(size: GridSize(x: 2, y: 2, z: 2))
        for n in 0..<8 { g.cells[n] = .muscleY }
        g.amp = 0.5
        let e = Episode(g)
        for _ in 0..<Episode.settleSteps { e.step() }
        func height() -> Double { (0..<e.system.numVertices).map { Double(e.system.pos[$0 * 3 + 1]) }.max()! }
        let h0 = height()
        for i in 0..<e.system.numMuscles { e.system.a[i] = 0.6 }
        for _ in 0..<30 { e.system.step() }
        let h1 = height()
        c.check("y-muscles contracted to 0.6 squash a 2x2x2 block", h1 < h0 * 0.85, String(format: "height %.3f -> %.3f m", h0, h1))
    }

    // ============================================================ evaluation and evolution
    do {
        var rng = SplitMix64(seed: 5)
        let genomes = (0..<12).map { _ in Genome.random(&rng) }
        let serial = genomes.map { Episode.evaluate($0) }
        let evo = Evolution(config: EvolutionConfig())
        let parallel = evo.evaluateAll(genomes)
        c.check("evaluation is deterministic, and parallel equals serial", serial == parallel && serial == genomes.map { Episode.evaluate($0) })

        func run(_ seed: UInt64, workers: Int, gens: Int) -> Evolution {
            let saved = Evolution.workers
            Evolution.workers = workers
            defer { Evolution.workers = saved }
            var cfg = EvolutionConfig()
            cfg.seed = seed
            let e = Evolution(config: cfg)
            for _ in 0...gens { e.step() }
            return e
        }
        let a = run(7, workers: Evolution.workers, gens: 6), b = run(7, workers: 1, gens: 6)
        c.check("a run is reproducible from its seed, on any number of cores",
                a.population == b.population && a.history.map(\.best) == b.history.map(\.best),
                String(format: "best after 6 generations %.3f m", a.history.last!.best))
        c.check("the best never gets worse (elitism)", zip(a.history, a.history.dropFirst()).allSatisfy { $1.best >= $0.best })
        let keys = a.population.map(\.genome.shapeKey)
        c.check("no body shape fills more than \(EvolutionConfig().maxPerBody) survivor slots",
                Dictionary(grouping: keys, by: { $0 }).values.allSatisfy { $0.count <= EvolutionConfig().maxPerBody })

        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("coevo-selftest.json")
        try? a.save(to: url)
        if let snap = try? Evolution.load(url) {
            let resumed = Evolution(snapshot: snap)
            for _ in 0..<3 { resumed.step(); a.step() }
            c.check("a saved run continues exactly as the original", resumed.population == a.population
                    && resumed.history.map(\.best) == a.history.map(\.best) && resumed.history.map(\.mean) == a.history.map(\.mean))
        } else {
            c.check("a saved run can be read back", false)
        }
    }

    print(c.failures == 0 ? "\nall checks passed" : "\n\(c.failures) check(s) failed")
    return c.failures == 0
}
