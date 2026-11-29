import Foundation

// The genome: body and controller in one string of genes, so that evolution changes both
// together.
//
// Body. A grid of cells (x = forward, y = up, z = sideways). Each cell is empty, passive
// tissue, or tissue with a muscle along x, y or z. Occupied cells must form one
// face-connected piece. Every cell becomes 5 tetrahedra of the same neo-Hookean material as
// algovivo3d (see Mesh.swift).
//
// Muscles. A cell with a muscle along an axis gets four muscle springs on its four edges
// parallel to that axis, so contracting it squeezes the cell along that axis.
//
// Controller. Every muscle cell carries its own phase; the whole body shares one frequency
// and one amplitude. A muscle cell's activation follows the same law as the original CPG:
//
//   a(t) = clamp(1 - amp * 0.5 * (1 + sin(2pi (freq t + phase))), aMin, 1)
//
// This is a direct encoding (one gene per cell), the simplest thing that lets body and
// control evolve together; see README for what it does not do.

enum CellType: Int8, Codable, CaseIterable {
    case empty = -1
    case passive = 0
    case muscleX = 1      // along x, forward
    case muscleY = 2      // along y, up
    case muscleZ = 3      // along z, sideways

    var isMuscle: Bool { rawValue > 0 }
    var name: String { ["empty", "passive", "muscle x", "muscle y", "muscle z"][Int(rawValue) + 1] }
}

struct GridSize: Codable, Equatable {
    var x = 6, y = 4, z = 4
    var count: Int { x * y * z }
}

struct Genome: Codable, Equatable {
    var size = GridSize()
    var cells: [CellType]
    var phase: [Double]          // one per cell, in [0, 1)
    var freq: Double             // Hz
    var amp: Double              // 0 ... ampMax

    static let freqRange = 0.4...3.0
    static let ampMax = 0.6
    static let aMin = 0.35
    static let minCells = 3

    init(size: GridSize = GridSize()) {
        self.size = size
        cells = [CellType](repeating: .empty, count: size.count)
        phase = [Double](repeating: 0, count: size.count)
        freq = 1.5
        amp = 0.35
    }

    func index(_ i: Int, _ j: Int, _ k: Int) -> Int { (i * size.y + j) * size.z + k }
    func coords(_ n: Int) -> (Int, Int, Int) { (n / (size.y * size.z), (n / size.z) % size.y, n % size.z) }
    func inside(_ i: Int, _ j: Int, _ k: Int) -> Bool {
        i >= 0 && j >= 0 && k >= 0 && i < size.x && j < size.y && k < size.z
    }

    var occupied: [Int] { cells.indices.filter { cells[$0] != .empty } }
    var cellCount: Int { cells.reduce(0) { $0 + ($1 == .empty ? 0 : 1) } }
    var muscleCount: Int { cells.reduce(0) { $0 + ($1.isMuscle ? 1 : 0) } }

    static let faceNeighbours = [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)]

    func neighbours(_ n: Int) -> [Int] {
        let (i, j, k) = coords(n)
        return Genome.faceNeighbours.compactMap { d in
            inside(i + d.0, j + d.1, k + d.2) ? index(i + d.0, j + d.1, k + d.2) : nil
        }
    }

    /// True when the occupied cells form one face-connected piece.
    func isConnected(_ cells: [CellType]? = nil) -> Bool {
        let c = cells ?? self.cells
        guard let start = c.indices.first(where: { c[$0] != .empty }) else { return false }
        var seen = Set([start]), stack = [start]
        while let n = stack.popLast() {
            for m in neighbours(n) where c[m] != .empty && !seen.contains(m) {
                seen.insert(m)
                stack.append(m)
            }
        }
        return seen.count == c.reduce(0) { $0 + ($1 == .empty ? 0 : 1) }
    }

    /// Empty cells that touch the body through a face.
    var frontier: [Int] {
        var out = Set<Int>()
        for n in occupied { for m in neighbours(n) where cells[m] == .empty { out.insert(m) } }
        return out.sorted()
    }

    // MARK: random bodies and mutation

    static func random(_ rng: inout SplitMix64, size: GridSize = GridSize(), cells count: ClosedRange<Int> = 6...14) -> Genome {
        var g = Genome(size: size)
        g.freq = rng.uniform(1.0, 2.2)
        g.amp = rng.uniform(0.25, 0.45)
        let seed = g.index(size.x / 2, 0, size.z / 2)
        g.cells[seed] = rng.cellType()
        g.phase[seed] = rng.next01()
        let target = Int(rng.uniform(Double(count.lowerBound), Double(count.upperBound) + 1))
        while g.cellCount < target {
            let f = g.frontier
            let n = f[rng.int(f.count)]
            g.cells[n] = rng.cellType()
            g.phase[n] = rng.next01()
        }
        return g
    }

    /// One random change. Returns a description of what changed (for logs and tests).
    @discardableResult
    mutating func mutateOnce(_ rng: inout SplitMix64) -> String {
        let r = rng.next01()
        if r < 0.15 {                                   // grow
            let f = frontier
            guard !f.isEmpty else { return "grow: no room" }
            let n = f[rng.int(f.count)]
            cells[n] = rng.cellType()
            phase[n] = rng.next01()
            return "grow \(coords(n))"
        } else if r < 0.30 {                            // shrink, keeping the body in one piece
            let occ = occupied
            guard occ.count > Genome.minCells else { return "shrink: too small" }
            for n in rng.shuffled(occ) {
                var c = cells
                c[n] = .empty
                if isConnected(c) {
                    cells = c
                    return "shrink \(coords(n))"
                }
            }
            return "shrink: nothing removable"
        } else if r < 0.50 {                            // change a cell's type
            let occ = occupied
            let n = occ[rng.int(occ.count)]
            cells[n] = rng.cellType(excluding: cells[n])
            return "retype \(coords(n)) -> \(cells[n].name)"
        } else if r < 0.80 {                            // shift a phase
            let occ = occupied.filter { cells[$0].isMuscle }
            guard !occ.isEmpty else { return "phase: no muscles" }
            let n = occ[rng.int(occ.count)]
            phase[n] = wrap01(phase[n] + rng.normal() * 0.15)
            return "phase \(coords(n))"
        } else if r < 0.90 {
            freq = min(max(freq * exp(rng.normal() * 0.1), Genome.freqRange.lowerBound), Genome.freqRange.upperBound)
            return "freq \(String(format: "%.2f", freq))"
        } else {
            amp = min(max(amp + rng.normal() * 0.05, 0.05), Genome.ampMax)
            return "amp \(String(format: "%.2f", amp))"
        }
    }

    /// A child: 1 + Poisson-ish extra mutations.
    func mutated(_ rng: inout SplitMix64) -> Genome {
        var g = self
        g.mutateOnce(&rng)
        while rng.next01() < 0.5 { g.mutateOnce(&rng) }
        return g
    }

    // MARK: genome -> body

    struct Built {
        var creature: Creature
        /// per muscle group (one per muscle cell): its phase
        var groupPhase: [Double]
        /// per muscle group: its cell index in the genome
        var groupCell: [Int]
    }

    func build(cellSize: Double = 0.2) -> Built {
        let occ = occupied
        let lattice = TetLattice(cells: occ.map { coords($0) }, cellSize: cellSize)
        var muscles: [(Int32, Int32)] = []
        var groups: [MuscleGroup] = []
        var groupPhase: [Double] = [], groupCell: [Int] = []
        for n in occ where cells[n].isMuscle {
            let (i, j, k) = coords(n)
            // the four edges of the cell parallel to the muscle's axis
            let edges: [((Int, Int, Int), (Int, Int, Int))]
            switch cells[n] {
            case .muscleX: edges = [(0, 0), (1, 0), (0, 1), (1, 1)].map { ((0, $0.0, $0.1), (1, $0.0, $0.1)) }
            case .muscleY: edges = [(0, 0), (1, 0), (0, 1), (1, 1)].map { (($0.0, 0, $0.1), ($0.0, 1, $0.1)) }
            default:       edges = [(0, 0), (1, 0), (0, 1), (1, 1)].map { (($0.0, $0.1, 0), ($0.0, $0.1, 1)) }
            }
            var ids: [Int] = []
            for (a, b) in edges {
                let va = lattice.vertexAt(i + a.0, j + a.1, k + a.2)!
                let vb = lattice.vertexAt(i + b.0, j + b.1, k + b.2)!
                ids.append(muscles.count)
                muscles.append((va, vb))
            }
            groups.append(MuscleGroup(name: "cell\(n)", muscleIds: ids))
            groupPhase.append(phase[n])
            groupCell.append(n)
        }
        var c = Creature(name: "evolved", pos: lattice.pos, tets: lattice.tets, muscles: muscles,
                         groups: groups, faces: surfaceFaces(tets: lattice.tets, pos: lattice.pos))
        c.placeOnGround()
        return Built(creature: c, groupPhase: groupPhase, groupCell: groupCell)
    }

    /// The body's occupancy moved to the grid corner, as text: equal for bodies that differ
    /// only by position or by their muscles.
    var shapeKey: String {
        let occ = occupied.map { coords($0) }
        let mi = occ.map(\.0).min() ?? 0, mj = occ.map(\.1).min() ?? 0, mk = occ.map(\.2).min() ?? 0
        return occ.map { "\($0.0 - mi),\($0.1 - mj),\($0.2 - mk)" }.sorted().joined(separator: ";")
    }

    /// Short text picture, one layer (y) per block, for logs.
    var sketch: String {
        let glyph: [CellType: Character] = [.empty: ".", .passive: "o", .muscleX: "x", .muscleY: "y", .muscleZ: "z"]
        var lines: [String] = []
        for j in stride(from: size.y - 1, through: 0, by: -1) {
            var row = "y\(j) "
            for k in 0..<size.z {
                for i in 0..<size.x { row.append(glyph[cells[index(i, j, k)]]!) }
                row += " "
            }
            lines.append(row)
        }
        return lines.joined(separator: "\n")
    }
}

func wrap01(_ x: Double) -> Double { x - floor(x) }

// MARK: - deterministic random numbers

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func next01() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func uniform(_ a: Double, _ b: Double) -> Double { a + (b - a) * next01() }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func normal() -> Double {
        let u1 = max(next01(), 1e-300), u2 = next01()
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }
    /// passive tissue half the time, otherwise a muscle along a random axis
    mutating func cellType(excluding: CellType? = nil) -> CellType {
        while true {
            let t: CellType = next01() < 0.4 ? .passive : [.muscleX, .muscleY, .muscleZ][int(3)]
            if t != excluding { return t }
        }
    }
    mutating func shuffled<T>(_ a: [T]) -> [T] {
        var a = a
        for i in stride(from: a.count - 1, to: 0, by: -1) { a.swapAt(i, int(i + 1)) }
        return a
    }
}
