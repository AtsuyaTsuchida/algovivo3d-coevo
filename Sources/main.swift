import Foundation
import Metal

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
Coevo [options]
  (no command)              open the window (evolution starts paused; space or "run" starts it)
  --run                     open the window and start evolving at once
  --open RUN.json           open the window on a saved run
  --self-test               physics vs the JavaScript original, genome, evolution
  --evolve GENS             evolve headless, print one line per generation
      --seed S --mu M --lambda L --max-per-body K --out RUN.json
  --shot RUN.json:RANK:STEP:PATH[,...]   render a body of a saved run after STEP physics steps
  --ui-shot PATH            drive the panel offscreen, check it, render the window to PNG
  --width W --height H      size of --shot images (default 1600x1000)
"""

func fail(_ s: String) -> Never {
    FileHandle.standardError.write("error: \(s)\n".data(using: .utf8)!)
    exit(1)
}

let argv = Array(CommandLine.arguments.dropFirst())
func arg(_ name: String) -> String? {
    guard let i = argv.firstIndex(of: name) else { return nil }
    guard i + 1 < argv.count else { fail("missing value for \(name)") }
    return argv[i + 1]
}
func intArg(_ name: String) -> Int? {
    guard let v = arg(name) else { return nil }
    guard let n = Int(v) else { fail("\(name): not an integer: \(v)") }
    return n
}

if argv.contains("-h") || argv.contains("--help") { print(usage); exit(0) }
if argv.contains("--self-test") { exit(runSelfTest() ? 0 : 1) }

var config = EvolutionConfig()
if let v = arg("--seed") {
    guard let n = UInt64(v) else { fail("--seed: not an integer: \(v)") }
    config.seed = n
}
if let v = intArg("--mu") { config.mu = v }
if let v = intArg("--lambda") { config.lambda = v }
if let v = intArg("--max-per-body") { config.maxPerBody = v }

if let gens = intArg("--evolve") {
    let evo = Evolution(config: config)
    let t0 = Date()
    for _ in 0...gens {
        evo.step()
        let s = evo.history.last!
        print(String(format: "gen %4d  best %7.3f m  mean %7.3f m  cells %2d  muscles %2d  %.2f s",
                     s.generation, s.best, s.mean, s.bestCells, s.bestMuscles, s.seconds))
    }
    print(String(format: "%d evaluations in %.1f s on %d workers", evo.evaluations, Date().timeIntervalSince(t0), Evolution.workers))
    print("champion, layers from top (columns x, blocks z):\n" + evo.best!.genome.sketch)
    if let out = arg("--out") {
        do { try evo.save(to: URL(fileURLWithPath: out)) } catch { fail("\(error)") }
        print("wrote \(out)")
    }
    exit(0)
}

guard let device = MTLCreateSystemDefaultDevice() else { fail("no Metal device") }

if let spec = arg("--shot") {
    let width = intArg("--width") ?? 1600, height = intArg("--height") ?? 1000
    do {
        let renderer = try Renderer(device: device)
        var cache: [String: Evolution.Snapshot] = [:]
        for part in spec.split(separator: ",") {
            let f = part.split(separator: ":").map(String.init)
            guard f.count == 4, let rank = Int(f[1]), let steps = Int(f[2]) else { fail("bad --shot \(part)") }
            let snap = try cache[f[0]] ?? Evolution.load(URL(fileURLWithPath: f[0]))
            cache[f[0]] = snap
            guard rank >= 1, rank <= snap.population.count else { fail("rank \(rank) not in 1...\(snap.population.count)") }
            let e = Episode(snap.population[rank - 1].genome)
            renderer.setCreature(e.creature)
            for _ in 0..<steps { e.step() }
            var camera = OrbitCamera()
            camera.distance = 3.4
            let c = e.system.centroid()
            camera.target = SIMD3(c.x, max(0.3, c.y), c.z)
            guard let img = renderer.renderImage(system: e.system, camera: camera, aMin: Genome.aMin, width: width, height: height) else {
                fail("render failed")
            }
            try writePNG(img, to: f[3])
            print(String(format: "rank %d, step %d (walked %.2f m): wrote %@", rank, steps, e.distance, f[3]))
        }
    } catch { fail("\(error)") }
    exit(0)
}

do {
    let loaded = try arg("--open").map { try Evolution.load(URL(fileURLWithPath: $0)) }
    try runApp(device: device, config: config, loaded: loaded, uiShot: arg("--ui-shot"), autorun: argv.contains("--run"))
} catch {
    fail("\(error)")
}
