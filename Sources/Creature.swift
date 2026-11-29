import Foundation

// Creatures, ported from algovivo3d/src/algovivo3d/creatures.js.
//
// A creature is a tetrahedral body plus muscles grouped by function. Each group gets a
// single activation value, which is all a controller ever sets.

struct MuscleGroup {
    var name: String
    var muscleIds: [Int]
}

struct Creature {
    var name: String
    var pos: [Float]
    var tets: [Tet]
    var muscles: [(Int32, Int32)]
    var groups: [MuscleGroup]
    var faces: [UInt16]
    var numVertices: Int { pos.count / 3 }

    /// Drops the body so that its lowest vertex sits on the ground, and centres it.
    mutating func placeOnGround(clearance: Double = 0) {
        let n = numVertices
        var minY = Double.infinity, sumX = 0.0, sumZ = 0.0
        for i in 0..<n {
            minY = min(minY, Double(pos[i * 3 + 1]))
            sumX += Double(pos[i * 3])
            sumZ += Double(pos[i * 3 + 2])
        }
        let dx = sumX / Double(n), dz = sumZ / Double(n)
        for i in 0..<n {
            pos[i * 3] = Float(Double(pos[i * 3]) - dx)
            pos[i * 3 + 1] = Float(Double(pos[i * 3 + 1]) + (clearance - minY))
            pos[i * 3 + 2] = Float(Double(pos[i * 3 + 2]) - dz)
        }
    }
}

let legNames = ["fl", "fr", "bl", "br"]
let roleNames = ["lift", "swing", "push"]

/// The quadruped body plan (i = forward, j = up, k = lateral): a 6 x 2 x 3 block on
/// four legs 3 cells tall, with lift / swing / push muscle groups on every leg.
func quadruped(cellSize: Double = 0.2, bodyLength: Int = 6, bodyHeight: Int = 2,
               bodyWidth: Int = 3, legHeight: Int = 3) -> Creature {
    var cells: [(Int, Int, Int)] = []
    for i in 0..<bodyLength {
        for j in 0..<bodyHeight {
            for k in 0..<bodyWidth { cells.append((i, legHeight + j, k)) }
        }
    }
    // front-left, front-right, back-left, back-right
    let legCells = [(0, 0), (0, bodyWidth - 1), (bodyLength - 1, 0), (bodyLength - 1, bodyWidth - 1)]
    for (i, k) in legCells {
        for j in 0..<legHeight { cells.append((i, j, k)) }
    }

    let lattice = TetLattice(cells: cells, cellSize: cellSize)
    var muscles: [(Int32, Int32)] = []
    var groups: [MuscleGroup] = []
    func addGroup(_ name: String, _ pairs: [(Int32?, Int32?)]) {
        var ids: [Int] = []
        for (a, b) in pairs {
            guard let a, let b, a != b else { continue }
            ids.append(muscles.count)
            muscles.append((a, b))
        }
        groups.append(MuscleGroup(name: name, muscleIds: ids))
    }

    let topJ = legHeight + bodyHeight
    for (legIndex, (li, lk)) in legCells.enumerated() {
        var feet: [Int32?] = [], hips: [Int32?] = []
        for di in [0, 1] {
            for dk in [0, 1] {
                feet.append(lattice.vertexAt(li + di, 0, lk + dk))
                hips.append(lattice.vertexAt(li + di, legHeight, lk + dk))
            }
        }
        let leg = legNames[legIndex]
        // shortening this group lifts the foot towards the body
        addGroup("\(leg).lift", feet.enumerated().map { ($0.element, hips[$0.offset]) })

        // diagonals to the top of the body, ahead of and behind the leg
        let front = li == 0 ? 0 : bodyLength - 3
        let back = li == 0 ? 3 : bodyLength
        let anchors = { (di: Int) in [lattice.vertexAt(di, topJ, lk), lattice.vertexAt(di, topJ, lk + 1)] }
        let outerFeet = [feet[0], feet[3]]
        addGroup("\(leg).swing", outerFeet.flatMap { f in anchors(front).map { (f, $0) } })
        addGroup("\(leg).push", outerFeet.flatMap { f in anchors(back).map { (f, $0) } })
    }

    return Creature(name: "quadruped", pos: lattice.pos, tets: lattice.tets, muscles: muscles,
                    groups: groups, faces: surfaceFaces(tets: lattice.tets, pos: lattice.pos))
}

/// A single block of tissue with vertical muscles: the smallest interesting body.
func blob(size: Int = 2, cellSize: Double = 0.3) -> Creature {
    var cells: [(Int, Int, Int)] = []
    for i in 0..<size { for j in 0..<size { for k in 0..<size { cells.append((i, j, k)) } } }
    let lattice = TetLattice(cells: cells, cellSize: cellSize)
    var muscles: [(Int32, Int32)] = []
    var ids: [Int] = []
    for i in 0...size {
        for k in 0...size {
            ids.append(muscles.count)
            muscles.append((lattice.vertexAt(i, 0, k)!, lattice.vertexAt(i, size, k)!))
        }
    }
    return Creature(name: "blob", pos: lattice.pos, tets: lattice.tets, muscles: muscles,
                    groups: [MuscleGroup(name: "all.squash", muscleIds: ids)],
                    faces: surfaceFaces(tets: lattice.tets, pos: lattice.pos))
}
