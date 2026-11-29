import Foundation

// The physics, ported line by line from algovivo3d/src/algovivo3d/System.js and energies/*.js.
//
// Backward Euler as an optimization problem, as in algovivo:
//
//   x1 = argmin_x  0.5 * m * |x - (x0 + h * v0)|^2  +  h^2 * E(x, a)
//   v1 = (x1 - x0) / h
//
// solved with gradient descent and a backtracking line search.
//
// The JavaScript original stores every array as Float32Array but does all arithmetic in
// double precision (JS numbers), rounding to float only when it writes into an array.
// This port does exactly the same with `S = Float`: storage is S, every expression is Double,
// and the expressions keep the original evaluation order. That makes a Swift run follow the
// JavaScript run to the last bit for hundreds of steps (checked by --self-test).
// `S = Double` is used by the gradient check, where finite differences need full precision.

struct Grab {
    var vertexId: Int
    var target: SIMD3<Double>
}

final class System<S: BinaryFloatingPoint> {
    var h = 0.033
    var g = 9.8
    // The elastic constants are algovivo's; mass and muscle strength were retuned for 3D
    // by the original author (see the comment in System.js).
    var vertexMass = 2.0
    var kCollision = 14000.0
    var kFriction = 300.0
    var muscleK = 900.0
    var mu = 500.0
    var lambda = 50.0

    var maxOptimIters = 100
    var maxLineSearchIters = 20
    var backtrackingScale = 0.3
    var gradTol2 = 0.5e-5

    /// interactive grab: a spring pulling one vertex towards a target point
    var kGrab = 20000.0
    var grab: Grab?

    private(set) var numVertices = 0
    private(set) var numTets = 0
    private(set) var numMuscles = 0
    private(set) var lastOptimIters = 0

    var pos: [S] = []        // x0, the current state
    var vel: [S] = []
    var a: [S] = []          // muscle commands, 1 = relaxed
    var y: [S] = []
    private(set) var tets: [Int32] = []
    private(set) var muscles: [Int32] = []
    private(set) var rsi: [S] = []
    private(set) var tetVolume: [S] = []
    private(set) var tetMu: [S] = []
    private(set) var tetLambda: [S] = []
    private(set) var tetW: [S] = []
    private(set) var l0: [S] = []

    private var posNext: [S] = []
    private var posTmp: [S] = []
    private var grad: [S] = []

    init() {}

    func set(pos p: [Float], tets t: [Tet], muscles m: [(Int32, Int32)]) {
        numVertices = p.count / 3
        pos = p.map { S($0) }
        vel = [S](repeating: 0, count: p.count)
        posNext = vel; posTmp = vel; grad = vel; y = vel

        numTets = t.count
        tets = t.flatMap { [$0.0, $0.1, $0.2, $0.3] }
        rsi = [S](repeating: 0, count: numTets * 9)
        tetVolume = [S](repeating: 0, count: numTets)
        computeRestShape()
        var meanVolume = 0.0
        for i in 0..<numTets { meanVolume += Double(tetVolume[i]) }
        meanVolume /= Double(numTets)
        tetMu = [S](repeating: S(mu), count: numTets)
        tetLambda = [S](repeating: S(lambda), count: numTets)
        // relative element weight, so an uneven mesh behaves like a material
        tetW = tetVolume.map { S(Double($0) / meanVolume) }

        numMuscles = m.count
        muscles = m.flatMap { [$0.0, $0.1] }
        a = [S](repeating: 1, count: numMuscles)
        l0 = (0..<numMuscles).map { i in
            let i1 = Int(muscles[i * 2]) * 3, i2 = Int(muscles[i * 2 + 1]) * 3
            let dx = Double(pos[i1]) - Double(pos[i2])
            let dy = Double(pos[i1 + 1]) - Double(pos[i2 + 1])
            let dz = Double(pos[i1 + 2]) - Double(pos[i2 + 2])
            return S((dx * dx + dy * dy + dz * dz).squareRoot())
        }
    }

    /// Dm^-1 and the rest volume of every tetrahedron.
    private func computeRestShape() {
        for t in 0..<numTets {
            let ia = Int(tets[t * 4]) * 3, ib = Int(tets[t * 4 + 1]) * 3
            let ic = Int(tets[t * 4 + 2]) * 3, id = Int(tets[t * 4 + 3]) * 3
            let P = { (i: Int) in Double(self.pos[i]) }
            let m00 = P(ib) - P(ia), m01 = P(ic) - P(ia), m02 = P(id) - P(ia)
            let m10 = P(ib + 1) - P(ia + 1), m11 = P(ic + 1) - P(ia + 1), m12 = P(id + 1) - P(ia + 1)
            let m20 = P(ib + 2) - P(ia + 2), m21 = P(ic + 2) - P(ia + 2), m22 = P(id + 2) - P(ia + 2)
            let c00 = m11 * m22 - m12 * m21
            let c01 = m12 * m20 - m10 * m22
            let c02 = m10 * m21 - m11 * m20
            let det = m00 * c00 + m01 * c01 + m02 * c02
            precondition(det != 0, "degenerate tetrahedron \(t)")
            let invDet = 1 / det
            let ro = t * 9
            rsi[ro] = S(c00 * invDet)
            rsi[ro + 1] = S((m02 * m21 - m01 * m22) * invDet)
            rsi[ro + 2] = S((m01 * m12 - m02 * m11) * invDet)
            rsi[ro + 3] = S(c01 * invDet)
            rsi[ro + 4] = S((m00 * m22 - m02 * m20) * invDet)
            rsi[ro + 5] = S((m02 * m10 - m00 * m12) * invDet)
            rsi[ro + 6] = S(c02 * invDet)
            rsi[ro + 7] = S((m01 * m20 - m00 * m21) * invDet)
            rsi[ro + 8] = S((m00 * m11 - m01 * m10) * invDet)
            // restVolumeOfPos computes the same determinant with a different association
            let detV = m00 * (m11 * m22 - m12 * m21)
                     + m01 * (m12 * m20 - m10 * m22)
                     + m02 * (m10 * m21 - m11 * m20)
            tetVolume[t] = S(detV / 6)
        }
    }

    // MARK: energies

    /// 0.5 * m * |x - y|^2 + h^2 * E(x), adding the gradient to `grad` when given one.
    func loss(_ x: UnsafePointer<S>, _ grad: UnsafeMutablePointer<S>?) -> Double {
        let hh = h * h
        let e = inertialEnergy(x, grad)
        var potential = 0.0
        potential += tetsEnergy(x, grad, hh)
        potential += musclesEnergy(x, grad, hh)
        potential += gravityEnergy(x, grad, hh)
        potential += collisionEnergy(x, grad, hh)
        potential += frictionEnergy(x, grad, hh)
        if let grab {
            let o = grab.vertexId * 3
            for j in 0..<3 {
                let d = Double(x[o + j]) - grab.target[j]
                potential += 0.5 * kGrab * d * d
                if let grad { grad[o + j] = S(Double(grad[o + j]) + hh * kGrab * d) }
            }
        }
        return e + hh * potential
    }

    /// Convenience for tests.
    func loss(_ x: [S], grad: inout [S]) -> Double {
        x.withUnsafeBufferPointer { xp in grad.withUnsafeMutableBufferPointer { loss(xp.baseAddress!, $0.baseAddress!) } }
    }

    func loss(_ x: [S]) -> Double {
        x.withUnsafeBufferPointer { loss($0.baseAddress!, nil) }
    }

    /// 0.5 * m * |x - (x0 + h v0)|^2, the inertia term of backward Euler.
    private func inertialEnergy(_ x: UnsafePointer<S>, _ grad: UnsafeMutablePointer<S>?) -> Double {
        var energy = 0.0
        let m = vertexMass
        y.withUnsafeBufferPointer { y in
            for i in 0..<(numVertices * 3) {
                let d = Double(x[i]) - Double(y[i])
                energy += d * d
                if let grad { grad[i] = S(Double(grad[i]) + m * d) }
            }
        }
        return 0.5 * m * energy
    }

    /// Neo-Hookean tetrahedra with log J replaced by q(J) = -1.5 + 2J - 0.5J^2:
    ///   psi = 0.5 mu (I1 - 3) - mu q(J) + 0.5 lambda q(J)^2,   summed with weights w.
    func tetsEnergy(_ x: UnsafePointer<S>, _ grad: UnsafeMutablePointer<S>?, _ gscale: Double) -> Double {
        var energy = 0.0
        tets.withUnsafeBufferPointer { tets in
        rsi.withUnsafeBufferPointer { rsi in
        tetMu.withUnsafeBufferPointer { mu in
        tetLambda.withUnsafeBufferPointer { lambda in
        tetW.withUnsafeBufferPointer { w in
        for t in 0..<numTets {
            let o = t * 4
            let ia = Int(tets[o]) * 3, ib = Int(tets[o + 1]) * 3
            let ic = Int(tets[o + 2]) * 3, id = Int(tets[o + 3]) * 3

            let ax = Double(x[ia]), ay = Double(x[ia + 1]), az = Double(x[ia + 2])
            let dx1 = Double(x[ib]) - ax, dx2 = Double(x[ic]) - ax, dx3 = Double(x[id]) - ax
            let dy1 = Double(x[ib + 1]) - ay, dy2 = Double(x[ic + 1]) - ay, dy3 = Double(x[id + 1]) - ay
            let dz1 = Double(x[ib + 2]) - az, dz2 = Double(x[ic + 2]) - az, dz3 = Double(x[id + 2]) - az

            let ro = t * 9
            let r00 = Double(rsi[ro]), r01 = Double(rsi[ro + 1]), r02 = Double(rsi[ro + 2])
            let r10 = Double(rsi[ro + 3]), r11 = Double(rsi[ro + 4]), r12 = Double(rsi[ro + 5])
            let r20 = Double(rsi[ro + 6]), r21 = Double(rsi[ro + 7]), r22 = Double(rsi[ro + 8])

            // F = Ds * Dm^-1
            let f00 = dx1 * r00 + dx2 * r10 + dx3 * r20
            let f01 = dx1 * r01 + dx2 * r11 + dx3 * r21
            let f02 = dx1 * r02 + dx2 * r12 + dx3 * r22
            let f10 = dy1 * r00 + dy2 * r10 + dy3 * r20
            let f11 = dy1 * r01 + dy2 * r11 + dy3 * r21
            let f12 = dy1 * r02 + dy2 * r12 + dy3 * r22
            let f20 = dz1 * r00 + dz2 * r10 + dz3 * r20
            let f21 = dz1 * r01 + dz2 * r11 + dz3 * r21
            let f22 = dz1 * r02 + dz2 * r12 + dz3 * r22

            let c00 = f11 * f22 - f12 * f21, c01 = f12 * f20 - f10 * f22, c02 = f10 * f21 - f11 * f20
            let c10 = f02 * f21 - f01 * f22, c11 = f00 * f22 - f02 * f20, c12 = f01 * f20 - f00 * f21
            let c20 = f01 * f12 - f02 * f11, c21 = f02 * f10 - f00 * f12, c22 = f00 * f11 - f01 * f10

            var i1 = f00 * f00 + f01 * f01 + f02 * f02
            i1 = i1 + f10 * f10 + f11 * f11 + f12 * f12
            i1 = i1 + f20 * f20 + f21 * f21 + f22 * f22
            let j = f00 * c00 + f01 * c01 + f02 * c02
            let q = -1.5 + 2 * j - 0.5 * j * j

            let mut = Double(mu[t]), lam = Double(lambda[t]), wt = Double(w[t])
            energy += wt * (0.5 * mut * (i1 - 3) - mut * q + 0.5 * lam * q * q)

            guard let grad else { continue }
            // dpsi/dF = mu F + (lambda q - mu) q'(J) cof(F),  q'(J) = 2 - J
            let s = gscale * wt
            let cc = (lam * q - mut) * (2 - j)
            let p00 = s * (mut * f00 + cc * c00), p01 = s * (mut * f01 + cc * c01), p02 = s * (mut * f02 + cc * c02)
            let p10 = s * (mut * f10 + cc * c10), p11 = s * (mut * f11 + cc * c11), p12 = s * (mut * f12 + cc * c12)
            let p20 = s * (mut * f20 + cc * c20), p21 = s * (mut * f21 + cc * c21), p22 = s * (mut * f22 + cc * c22)

            // dE/dDs = dpsi/dF * Dm^-T; columns map to vertices b, c, d
            let gb0 = p00 * r00 + p01 * r01 + p02 * r02
            let gc0 = p00 * r10 + p01 * r11 + p02 * r12
            let gd0 = p00 * r20 + p01 * r21 + p02 * r22
            let gb1 = p10 * r00 + p11 * r01 + p12 * r02
            let gc1 = p10 * r10 + p11 * r11 + p12 * r12
            let gd1 = p10 * r20 + p11 * r21 + p12 * r22
            let gb2 = p20 * r00 + p21 * r01 + p22 * r02
            let gc2 = p20 * r10 + p21 * r11 + p22 * r12
            let gd2 = p20 * r20 + p21 * r21 + p22 * r22

            @inline(__always) func add(_ i: Int, _ v: Double) { grad[i] = S(Double(grad[i]) + v) }
            add(ib, gb0); add(ib + 1, gb1); add(ib + 2, gb2)
            add(ic, gc0); add(ic + 1, gc1); add(ic + 2, gc2)
            add(id, gd0); add(id + 1, gd1); add(id + 2, gd2)
            grad[ia] = S(Double(grad[ia]) - (gb0 + gc0 + gd0))
            grad[ia + 1] = S(Double(grad[ia + 1]) - (gb1 + gc1 + gd1))
            grad[ia + 2] = S(Double(grad[ia + 2]) - (gb2 + gc2 + gd2))
        }
        }}}}}
        return energy
    }

    /// Action-dependent muscle springs: 0.5 k (l(x) / (a l0) - 1)^2.
    private func musclesEnergy(_ x: UnsafePointer<S>, _ grad: UnsafeMutablePointer<S>?, _ gscale: Double) -> Double {
        var energy = 0.0
        let k = muscleK
        for i in 0..<numMuscles {
            let i1 = Int(muscles[i * 2]) * 3, i2 = Int(muscles[i * 2 + 1]) * 3
            let dx = Double(x[i1]) - Double(x[i2])
            let dy = Double(x[i1 + 1]) - Double(x[i2 + 1])
            let dz = Double(x[i1 + 2]) - Double(x[i2 + 2])
            let l = (dx * dx + dy * dy + dz * dz + 1e-6).squareRoot()
            let al0 = Double(a[i]) * Double(l0[i])
            let dl = (l - al0) / al0
            energy += 0.5 * k * dl * dl
            guard let grad else { continue }
            let s = gscale * k * dl / (al0 * l)
            let gx = s * dx, gy = s * dy, gz = s * dz
            grad[i1] = S(Double(grad[i1]) + gx); grad[i1 + 1] = S(Double(grad[i1 + 1]) + gy); grad[i1 + 2] = S(Double(grad[i1 + 2]) + gz)
            grad[i2] = S(Double(grad[i2]) - gx); grad[i2 + 1] = S(Double(grad[i2 + 1]) - gy); grad[i2 + 2] = S(Double(grad[i2 + 2]) - gz)
        }
        return energy
    }

    private func gravityEnergy(_ x: UnsafePointer<S>, _ grad: UnsafeMutablePointer<S>?, _ gscale: Double) -> Double {
        var energy = 0.0
        let f = vertexMass * g
        for i in 0..<numVertices {
            energy += Double(x[i * 3 + 1]) * f
            if let grad { grad[i * 3 + 1] = S(Double(grad[i * 3 + 1]) + gscale * f) }
        }
        return energy
    }

    /// k_c y^2 below the ground plane y = 0.
    private func collisionEnergy(_ x: UnsafePointer<S>, _ grad: UnsafeMutablePointer<S>?, _ gscale: Double) -> Double {
        var energy = 0.0
        for i in 0..<numVertices {
            let py = Double(x[i * 3 + 1])
            if py < 0 {
                energy += kCollision * py * py
                if let grad { grad[i * 3 + 1] = S(Double(grad[i * 3 + 1]) + gscale * 2 * kCollision * py) }
            }
        }
        return energy
    }

    /// k_f (vx^2 + vz^2) * -height while a vertex of the current state is on the ground.
    private func frictionEnergy(_ x: UnsafePointer<S>, _ grad: UnsafeMutablePointer<S>?, _ gscale: Double) -> Double {
        var energy = 0.0
        let eps = 1e-2
        for i in 0..<numVertices {
            let o = i * 3
            let height = Double(pos[o + 1]) - eps
            if height >= 0 { continue }
            let vx = (Double(x[o]) - Double(pos[o])) / h
            let vz = (Double(x[o + 2]) - Double(pos[o + 2])) / h
            energy += kFriction * (vx * vx + vz * vz) * -height
            if let grad {
                let s = gscale * 2 * kFriction * -height / h
                grad[o] = S(Double(grad[o]) + s * vx)
                grad[o + 2] = S(Double(grad[o + 2]) + s * vz)
            }
        }
        return energy
    }

    // MARK: time step

    func step() {
        let n3 = numVertices * 3
        guard n3 > 0 else { return }
        for i in 0..<n3 { y[i] = S(Double(pos[i]) + h * Double(vel[i])) }
        for i in 0..<n3 { posNext[i] = y[i] }

        var iter = 0
        posNext.withUnsafeMutableBufferPointer { xn in
        posTmp.withUnsafeMutableBufferPointer { xt in
        grad.withUnsafeMutableBufferPointer { gb in
            let xn = xn.baseAddress!, xt = xt.baseAddress!, g = gb.baseAddress!
            while iter < maxOptimIters {
                for i in 0..<n3 { g[i] = 0 }
                let loss0 = loss(xn, g)
                if converged(g) { break }

                var stepSize = 1.0
                for _ in 0..<maxLineSearchIters {
                    for i in 0..<n3 { xt[i] = S(Double(xn[i]) - stepSize * Double(g[i])) }
                    if loss(xt, nil) < loss0 { break }
                    stepSize *= backtrackingScale
                }
                for i in 0..<n3 { xn[i] = S(Double(xn[i]) - stepSize * Double(g[i])) }
                iter += 1
            }
        }}}
        lastOptimIters = iter

        for i in 0..<n3 {
            vel[i] = S((Double(posNext[i]) - Double(pos[i])) / h)
            pos[i] = posNext[i]
        }
    }

    private func converged(_ g: UnsafeMutablePointer<S>) -> Bool {
        var maxQ = 0.0
        for i in 0..<numVertices {
            let o = i * 3
            let q = Double(g[o]) * Double(g[o]) + Double(g[o + 1]) * Double(g[o + 1]) + Double(g[o + 2]) * Double(g[o + 2])
            if q > maxQ { maxQ = q }
        }
        return maxQ < gradTol2
    }

    func centroid() -> SIMD3<Double> {
        var c = SIMD3<Double>(0, 0, 0)
        for i in 0..<numVertices {
            c.x += Double(pos[i * 3]); c.y += Double(pos[i * 3 + 1]); c.z += Double(pos[i * 3 + 2])
        }
        return c / Double(numVertices)
    }

    func vertex(_ i: Int) -> SIMD3<Double> {
        SIMD3(Double(pos[i * 3]), Double(pos[i * 3 + 1]), Double(pos[i * 3 + 2]))
    }
}
