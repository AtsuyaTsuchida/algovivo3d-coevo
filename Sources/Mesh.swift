import Foundation

// Tetrahedral meshing, ported from algovivo3d/src/algovivo3d/mesh.js.
//
// A body is a set of occupied cells on a regular grid. Each cell is split into 5
// tetrahedra whose orientation alternates with the parity of the cell, so that
// neighbouring cells agree on their shared diagonals and the mesh stays conforming.

typealias Tet = (Int32, Int32, Int32, Int32)

private let evenPattern: [[(Int, Int, Int)]] = [
    [(0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, 1)],
    [(1, 1, 0), (1, 0, 0), (0, 1, 0), (1, 1, 1)],
    [(1, 0, 1), (1, 0, 0), (0, 0, 1), (1, 1, 1)],
    [(0, 1, 1), (0, 1, 0), (0, 0, 1), (1, 1, 1)],
    [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)],
]
private let oddPattern = evenPattern.map { $0.map { (1 - $0.0, $0.1, $0.2) } }

struct GridKey: Hashable { let i, j, k: Int }

struct TetLattice {
    var pos: [Float] = []           // xyz per vertex
    var tets: [Tet] = []
    var grid: [GridKey] = []        // vertex id -> grid coordinate
    var ids: [GridKey: Int32] = [:]
    var cellSize: Double

    var numVertices: Int { grid.count }

    func vertexAt(_ i: Int, _ j: Int, _ k: Int) -> Int32? { ids[GridKey(i: i, j: j, k: k)] }

    init(cells: [(Int, Int, Int)], cellSize: Double = 0.25, origin: (Double, Double, Double) = (0, 0, 0)) {
        self.cellSize = cellSize
        for (ci, cj, ck) in cells {
            let pattern = (ci + cj + ck) % 2 == 0 ? evenPattern : oddPattern
            for tet in pattern {
                var t = [Int32]()
                for (x, y, z) in tet {
                    let key = GridKey(i: ci + x, j: cj + y, k: ck + z)
                    if let id = ids[key] { t.append(id); continue }
                    let id = Int32(grid.count)
                    ids[key] = id
                    grid.append(key)
                    pos.append(Float(origin.0 + Double(key.i) * cellSize))
                    pos.append(Float(origin.1 + Double(key.j) * cellSize))
                    pos.append(Float(origin.2 + Double(key.k) * cellSize))
                    t.append(id)
                }
                tets.append(orient((t[0], t[1], t[2], t[3])))
            }
        }
    }

    /// Positive volume, so that J = 1 in the rest configuration.
    private func orient(_ t: Tet) -> Tet {
        let p = { (v: Int32, c: Int) in Double(pos[Int(v) * 3 + c]) }
        let e1 = (p(t.1, 0) - p(t.0, 0), p(t.1, 1) - p(t.0, 1), p(t.1, 2) - p(t.0, 2))
        let e2 = (p(t.2, 0) - p(t.0, 0), p(t.2, 1) - p(t.0, 1), p(t.2, 2) - p(t.0, 2))
        let e3 = (p(t.3, 0) - p(t.0, 0), p(t.3, 1) - p(t.0, 1), p(t.3, 2) - p(t.0, 2))
        let det = e1.0 * (e2.1 * e3.2 - e2.2 * e3.1)
                + e1.1 * (e2.2 * e3.0 - e2.0 * e3.2)
                + e1.2 * (e2.0 * e3.1 - e2.1 * e3.0)
        return det < 0 ? (t.0, t.1, t.3, t.2) : t
    }
}

/// Triangles that belong to exactly one tetrahedron, oriented outwards
/// (counter-clockwise seen from outside). Same order as the JS version.
func surfaceFaces(tets: [Tet], pos: [Float]) -> [UInt16] {
    struct Entry { var face: (Int32, Int32, Int32); var apex: Int32; var count: Int }
    var order: [[Int32]] = []
    var seen: [[Int32]: Entry] = [:]
    func add(_ v0: Int32, _ v1: Int32, _ v2: Int32, _ apex: Int32) {
        let key = [v0, v1, v2].sorted()
        if seen[key] == nil {
            seen[key] = Entry(face: (v0, v1, v2), apex: apex, count: 1)
            order.append(key)
        } else {
            seen[key]!.count += 1
        }
    }
    for (a, b, c, d) in tets {
        add(a, b, c, d)
        add(a, b, d, c)
        add(a, c, d, b)
        add(b, c, d, a)
    }
    var faces: [UInt16] = []
    for key in order {
        let e = seen[key]!
        guard e.count == 1 else { continue }
        let (i, j, k) = (Int(e.face.0), Int(e.face.1), Int(e.face.2))
        let apex = Int(e.apex)
        let p = { (v: Int, c: Int) in Double(pos[v * 3 + c]) }
        let u = (p(j, 0) - p(i, 0), p(j, 1) - p(i, 1), p(j, 2) - p(i, 2))
        let v = (p(k, 0) - p(i, 0), p(k, 1) - p(i, 1), p(k, 2) - p(i, 2))
        let n = (u.1 * v.2 - u.2 * v.1, u.2 * v.0 - u.0 * v.2, u.0 * v.1 - u.1 * v.0)
        let w = (p(i, 0) - p(apex, 0), p(i, 1) - p(apex, 1), p(i, 2) - p(apex, 2))
        if n.0 * w.0 + n.1 * w.1 + n.2 * w.2 < 0 {
            faces += [UInt16(i), UInt16(k), UInt16(j)]
        } else {
            faces += [UInt16(i), UInt16(j), UInt16(k)]
        }
    }
    return faces
}
