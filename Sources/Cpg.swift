import Foundation

// The central pattern generator and the gait presets, ported from control/Cpg.js and
// demo/gaits.js. One oscillator per leg, one activation curve per muscle role:
//
//   a_role,leg(t) = 1 - bias_role - amp_role * 0.5 * (1 + sin(2pi (f t + phase_role + phase_leg)))
//
// Roles are indexed as roleNames (lift, swing, push), legs as legNames (fl, fr, bl, br).

struct GaitParams: Equatable {
    var freq: Double
    var aMin: Double = 0.35
    var amp: [Double]
    var bias: [Double]
    var phase: [Double]
    var legPhase: [Double]
}

struct Gait {
    let name: String
    let params: GaitParams
}

private let textbook = GaitParams(freq: 1.2, amp: [0.35, 0.35, 0.35], bias: [0, 0, 0],
                                  phase: [0, 0.25, 0.75], legPhase: [0, 0.5, 0.5, 0])
private func textbookGait(freq: Double, legPhase: [Double]) -> GaitParams {
    var p = textbook
    p.freq = freq
    p.legPhase = legPhase
    return p
}

/// "evolved" and "sprint" came out of the original's offline evolution strategy
/// (tools/search.sh in algovivo3d); the rest are the textbook phase relations.
let gaits: [Gait] = [
    Gait(name: "evolved", params: GaitParams(
        freq: 1.6146, amp: [0.326, 0.3483, 0.4906], bias: [0.1654, 0, 0],
        phase: [0.9834, 0.3807, 0.9448], legPhase: [0, 0.471, 0.5584, 0.0865])),
    Gait(name: "sprint", params: GaitParams(
        freq: 2.2758, amp: [0.65, 0.1522, 0], bias: [0, 0.4, 0],
        phase: [0.9438, 0.336, 0.1817], legPhase: [0, 0.2909, 0.2724, 0.7852])),
    Gait(name: "trot", params: textbookGait(freq: 1.2, legPhase: [0, 0.5, 0.5, 0])),
    Gait(name: "pace", params: textbookGait(freq: 1.2, legPhase: [0, 0.5, 0, 0.5])),
    Gait(name: "bound", params: textbookGait(freq: 1.2, legPhase: [0, 0, 0.5, 0.5])),
    Gait(name: "walk", params: textbookGait(freq: 0.9, legPhase: [0, 0.5, 0.25, 0.75])),
]

final class Cpg {
    var params: GaitParams
    private(set) var t = 0.0
    /// group index -> (leg, role), from names like "fl.lift"
    private let groupRoles: [(leg: Int?, role: Int?)]
    private let groups: [MuscleGroup]

    init(creature: Creature, params: GaitParams) {
        self.params = params
        groups = creature.groups
        groupRoles = creature.groups.map { g in
            let parts = g.name.split(separator: ".").map(String.init)
            return (legNames.firstIndex(of: parts[0]), roleNames.firstIndex(of: parts.count > 1 ? parts[1] : ""))
        }
    }

    func reset() { t = 0 }

    func step<S>(_ system: System<S>, dt: Double? = nil) {
        let p = params
        t += dt ?? system.h
        for (gi, group) in groups.enumerated() {
            let (leg, role) = groupRoles[gi]
            let amp = role.map { p.amp[$0] } ?? 0
            let bias = role.map { p.bias[$0] } ?? 0
            let phase = (role.map { p.phase[$0] } ?? 0) + (leg.map { p.legPhase[$0] } ?? 0)
            let s = 0.5 * (1 + sin(2 * Double.pi * (p.freq * t + phase)))
            let a = min(max(1 - bias - amp * s, p.aMin), 1)
            for mi in group.muscleIds { system.a[mi] = S(a) }
        }
    }
}
