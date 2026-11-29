import AppKit
import MetalKit
import simd
import UniformTypeIdentifiers

private let accent = NSColor(srgbRed: 1.0, green: 0.353, blue: 0.373, alpha: 1)
private let dim = NSColor(srgbRed: 0.545, green: 0.565, blue: 0.627, alpha: 1)
private let fg = NSColor(srgbRed: 0.906, green: 0.914, blue: 0.933, alpha: 1)

// MARK: - views

final class CreatureView: MTKView {
    weak var controller: AppController?
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self) }
    override func mouseDragged(with e: NSEvent) {
        controller?.camera.orbit(dx: Double(e.deltaX), dy: Double(e.deltaY))
    }
    override func scrollWheel(with e: NSEvent) {
        let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 4 : e.scrollingDeltaY * 40
        controller?.camera.zoom(-Double(d))
    }
    override func magnify(with e: NSEvent) {
        guard let c = controller else { return }
        c.camera.distance = min(max(c.camera.distance / (1 + Double(e.magnification)), 1.2), 20)
    }
    override func keyDown(with e: NSEvent) {
        if !(controller?.key(e.charactersIgnoringModifiers ?? "") ?? false) { super.keyDown(with: e) }
    }
}

/// Rounded translucent panel, drawn by hand so that cacheDisplay captures it.
final class PanelView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor(srgbRed: 20 / 255, green: 22 / 255, blue: 28 / 255, alpha: 0.86).setFill()
        path.fill()
        NSColor(white: 1, alpha: 0.09).setStroke()
        path.stroke()
    }
}

/// Best and survivor-mean distance per generation.
final class FitnessChart: NSView {
    var history: [GenerationStats] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { false }

    override func draw(_ r: NSRect) {
        let inset = NSRect(x: 30, y: 16, width: bounds.width - 36, height: bounds.height - 22)
        NSColor(white: 1, alpha: 0.04).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
                                                    .foregroundColor: dim]
        guard history.count >= 2 else {
            ("best and mean distance per generation" as NSString).draw(at: NSPoint(x: 10, y: bounds.midY - 6), withAttributes: attrs)
            return
        }
        let maxY = max(0.5, (history.map(\.best).max() ?? 1) * 1.1)
        let n = history.count - 1
        func pt(_ i: Int, _ v: Double) -> NSPoint {
            NSPoint(x: inset.minX + inset.width * CGFloat(i) / CGFloat(max(n, 1)), y: inset.minY + inset.height * CGFloat(v / maxY))
        }
        // grid
        NSColor(white: 1, alpha: 0.07).setStroke()
        for f in [0.0, 0.5, 1.0] {
            let p = NSBezierPath()
            p.move(to: NSPoint(x: inset.minX, y: inset.minY + inset.height * f))
            p.line(to: NSPoint(x: inset.maxX, y: inset.minY + inset.height * f))
            p.stroke()
            (String(format: "%.0f", maxY * f) as NSString).draw(at: NSPoint(x: 4, y: inset.minY + inset.height * f - 6), withAttributes: attrs)
        }
        ("m" as NSString).draw(at: NSPoint(x: 4, y: inset.maxY - 2), withAttributes: attrs)
        ("gen \(history.last!.generation)" as NSString).draw(at: NSPoint(x: inset.maxX - 44, y: 2), withAttributes: attrs)
        for (key, color, width) in [(\GenerationStats.mean, dim, CGFloat(1)), (\GenerationStats.best, accent, CGFloat(1.6))] {
            let p = NSBezierPath()
            for (i, s) in history.enumerated() {
                let q = pt(i, s[keyPath: key])
                if i == 0 { p.move(to: q) } else { p.line(to: q) }
            }
            color.setStroke()
            p.lineWidth = width
            p.stroke()
        }
    }
}

final class ActionTarget: NSObject {
    let f: (Any) -> Void
    init(_ f: @escaping (Any) -> Void) { self.f = f }
    @objc func fire(_ sender: Any) { f(sender) }
}

private func label(_ s: String, size: CGFloat = 11, color: NSColor = dim) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = .systemFont(ofSize: size)
    l.textColor = color
    return l
}

private func valueLabel(_ s: String = "") -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    l.textColor = fg
    l.alignment = .right
    return l
}

private func pairRow(_ left: NSView, _ right: NSView) -> NSStackView {
    let s = NSStackView(views: [left, NSView(), right])
    s.orientation = .horizontal
    s.spacing = 4
    left.setContentHuggingPriority(.required, for: .horizontal)
    right.setContentHuggingPriority(.required, for: .horizontal)
    return s
}

// MARK: - controller

final class AppController: NSObject, NSApplicationDelegate, MTKViewDelegate {
    let renderer: Renderer
    let runner: Runner
    var camera = OrbitCamera()
    let window: NSWindow
    let view: CreatureView
    let panel = PanelView()
    let chart = FitnessChart()
    private var targets: [ActionTarget] = []

    // latest state from the evolution
    private(set) var state: Runner.State?
    // what is being played in the view
    private(set) var episode: Episode?
    private(set) var watched: Individual?
    private var accumulator = 0.0
    private var lastTime: CFTimeInterval?
    var followChampion = true
    var playbackSpeed = 1.0

    // controls
    private(set) var runButton: NSButton!
    private(set) var newRunButton: NSButton!
    private(set) var replayButton: NSButton!
    private(set) var seedField: NSTextField!
    private(set) var rankPopup: NSPopUpButton!
    private(set) var checks: [String: NSButton] = [:]
    private var stats: [String: NSTextField] = [:]
    private var bodyText: NSTextField!

    init(renderer: Renderer, config: EvolutionConfig, loaded: Evolution.Snapshot?) {
        self.renderer = renderer
        runner = Runner(config: config)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 880),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        view = CreatureView(frame: window.contentLayoutRect, device: renderer.device)
        super.init()
        window.title = "algovivo3d coevo"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0.055, green: 0.06, blue: 0.075, alpha: 1)
        window.minSize = NSSize(width: 900, height: 640)
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.sampleCount = Renderer.sampleCount
        view.clearColor = renderer.clearColor
        view.preferredFramesPerSecond = 60
        view.delegate = self
        view.controller = self
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        buildPanel()
        seedField.stringValue = "\(config.seed)"

        runner.onUpdate = { [weak self] s in self?.receive(s) }
        if let loaded {
            runner.replace { Evolution(snapshot: loaded) }
            seedField.stringValue = "\(loaded.config.seed)"
        } else {
            _ = runner.stepSync(0)    // publishes the empty state
        }
    }

    private func target(_ f: @escaping (Any) -> Void) -> ActionTarget {
        let t = ActionTarget(f)
        targets.append(t)
        return t
    }

    private func buildPanel() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)
        panel.appearance = NSAppearance(named: .darkAqua)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            stack.topAnchor.constraint(equalTo: panel.topAnchor),
            stack.widthAnchor.constraint(equalToConstant: 300),
        ])
        func fill(_ v: NSView, after spacing: CGFloat? = nil) {
            stack.addArrangedSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
            if let spacing { stack.setCustomSpacing(spacing, after: v) }
        }
        func header(_ s: String) {
            let l = label(s.uppercased(), size: 10)
            l.font = .systemFont(ofSize: 10, weight: .semibold)
            if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(14, after: last) }
            fill(l, after: 4)
        }

        let title = NSMutableAttributedString(string: "algovivo", attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: fg])
        title.append(NSAttributedString(string: "3d", attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: accent]))
        title.append(NSAttributedString(string: " coevo", attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .regular), .foregroundColor: dim]))
        fill(NSTextField(labelWithAttributedString: title), after: 2)
        let sub = NSTextField(wrappingLabelWithString: "bodies and their muscle rhythms, evolved together")
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = dim
        fill(sub)

        // evolution
        header("evolution")
        runButton = NSButton(title: "run", target: target { [unowned self] _ in toggleRun() }, action: #selector(ActionTarget.fire(_:)))
        newRunButton = NSButton(title: "new run", target: target { [unowned self] _ in newRun() }, action: #selector(ActionTarget.fire(_:)))
        let row = NSStackView(views: [runButton, newRunButton])
        row.distribution = .fillEqually
        row.spacing = 8
        fill(row, after: 8)
        seedField = NSTextField(string: "1")
        seedField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        seedField.alignment = .right
        seedField.widthAnchor.constraint(equalToConstant: 90).isActive = true
        fill(pairRow(label("seed for a new run"), seedField), after: 8)
        for name in ["generation", "evaluations", "best distance", "time per generation"] {
            let v = valueLabel()
            stats[name] = v
            fill(pairRow(label(name), v), after: 2)
        }
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(8, after: last) }
        fill(chart)
        chart.heightAnchor.constraint(equalToConstant: 120).isActive = true

        // the body being watched
        header("watching")
        rankPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        rankPopup.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        rankPopup.target = target { [unowned self] _ in
            followChampion = rankPopup.indexOfSelectedItem == 0
            checks["follow champion"]?.state = followChampion ? .on : .off
            watchRank(rankPopup.indexOfSelectedItem)
        }
        rankPopup.action = #selector(ActionTarget.fire(_:))
        fill(rankPopup, after: 6)
        bodyText = NSTextField(wrappingLabelWithString: "")
        bodyText.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        bodyText.textColor = fg
        fill(bodyText, after: 6)
        for name in ["walked", "walk time"] {
            let v = valueLabel()
            stats[name] = v
            fill(pairRow(label(name), v), after: 2)
        }
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(8, after: last) }
        replayButton = NSButton(title: "replay", target: target { [unowned self] _ in replay() }, action: #selector(ActionTarget.fire(_:)))
        let saveButton = NSButton(title: "save run…", target: target { [unowned self] _ in saveRunPanel() }, action: #selector(ActionTarget.fire(_:)))
        let loadButton = NSButton(title: "open run…", target: target { [unowned self] _ in openRunPanel() }, action: #selector(ActionTarget.fire(_:)))
        let row2 = NSStackView(views: [replayButton, saveButton, loadButton])
        row2.distribution = .fillEqually
        row2.spacing = 6
        fill(row2, after: 10)

        // view toggles
        let toggles: [(String, (Bool) -> Void)] = [
            ("follow champion", { [unowned self] on in
                followChampion = on
                if on { rankPopup.selectItem(at: 0); watchRank(0) }
            }),
            ("x-ray", { [unowned self] in renderer.xray = $0 }),
            ("muscles", { [unowned self] in renderer.showMuscles = $0 }),
            ("mesh", { [unowned self] in renderer.showWireframe = $0 }),
            ("camera follows", { [unowned self] in camera.follow = $0 }),
        ]
        let rows: [NSStackView] = [NSStackView(), NSStackView()]
        for (n, (name, apply)) in toggles.enumerated() {
            let b = NSButton(checkboxWithTitle: name, target: nil, action: nil)
            b.target = target { s in apply((s as! NSButton).state == .on) }
            b.action = #selector(ActionTarget.fire(_:))
            b.state = .on
            b.font = .systemFont(ofSize: 11)
            b.controlSize = .small
            checks[name] = b
            rows[n < 2 ? 0 : 1].addArrangedSubview(b)
        }
        for r in rows { r.spacing = 10; fill(r, after: 4) }
        let hint = NSTextField(wrappingLabelWithString: "drag to orbit · scroll to zoom · space runs / pauses evolution · R replays · N new run")
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = dim.withAlphaComponent(0.8)
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(10, after: last) }
        fill(hint)

        view.addSubview(panel)
        layoutPanel()
    }

    func layoutPanel() {
        panel.subviews.first?.layoutSubtreeIfNeeded()
        let h = panel.subviews.first?.fittingSize.height ?? 600
        panel.frame = NSRect(x: 18, y: 18, width: 300, height: h)
    }

    // MARK: evolution state

    func receive(_ s: Runner.State) {
        state = s
        chart.history = s.history
        stats["generation"]!.stringValue = s.population.isEmpty ? "–" : "\(s.generation)"
        stats["evaluations"]!.stringValue = "\(s.evaluations)"
        stats["best distance"]!.stringValue = s.population.first.map { String(format: "%.2f m", $0.eval.fitness) } ?? "–"
        stats["time per generation"]!.stringValue = s.history.last.map { String(format: "%.2f s", $0.seconds) } ?? "–"

        let selected = rankPopup.indexOfSelectedItem
        rankPopup.removeAllItems()
        for (r, ind) in s.population.enumerated() {
            rankPopup.addItem(withTitle: String(format: "#%d  %.2f m  %d cells  (id %d)", r + 1, ind.eval.fitness, ind.genome.cellCount, ind.id))
        }
        if s.population.isEmpty { rankPopup.addItem(withTitle: "no population yet — press run") }
        if followChampion {
            rankPopup.selectItem(at: 0)
            if let best = s.population.first, best.id != watched?.id { watch(best) }
        } else if selected >= 0, selected < s.population.count {
            rankPopup.selectItem(at: selected)
        }
        if s.population.isEmpty { watched = nil; episode = nil; describeWatched() }
    }

    func watchRank(_ r: Int) {
        guard let pop = state?.population, r < pop.count else { return }
        watch(pop[r])
    }

    func watch(_ ind: Individual) {
        watched = ind
        replay()
    }

    func replay() {
        guard let ind = watched else { return }
        let e = Episode(ind.genome)
        episode = e
        renderer.setCreature(e.creature)
        camera.target = e.system.centroid()
        accumulator = 0
        describeWatched()
    }

    private func describeWatched() {
        guard let ind = watched else { bodyText.stringValue = "–"; return }
        let g = ind.genome
        let counts = [CellType.passive, .muscleX, .muscleY, .muscleZ].map { t in g.cells.filter { $0 == t }.count }
        bodyText.stringValue = String(format: "%d cells: %d passive, muscles %d x / %d y / %d z\n%.2f Hz, amplitude %.2f, born gen %d\nscored %.2f m in %.1f s",
                                      g.cellCount, counts[0], counts[1], counts[2], counts[3], g.freq, g.amp, ind.born,
                                      ind.eval.fitness, Double(Episode.walkSteps) * 0.033)
        layoutPanel()
    }

    func toggleRun() {
        if runner.isRunning { runner.pause() } else { runner.start() }
        runButton.title = runner.isRunning ? "pause" : "run"
    }

    func newRun() {
        var cfg = state?.config ?? EvolutionConfig()
        cfg.seed = UInt64(seedField.stringValue.trimmingCharacters(in: .whitespaces)) ?? cfg.seed &+ 1
        seedField.stringValue = "\(cfg.seed)"
        watched = nil
        runner.replace { Evolution(config: cfg) }
        runButton.title = "run"
    }

    func key(_ k: String) -> Bool {
        switch k.lowercased() {
        case " ": toggleRun()
        case "r": replay()
        case "n": newRun()
        default: return false
        }
        return true
    }

    // MARK: save / open

    func saveRun(to url: URL) throws { try runner.save(to: url) }

    func openRun(from url: URL) throws {
        let snap = try Evolution.load(url)
        watched = nil
        runner.replace { Evolution(snapshot: snap) }
        seedField.stringValue = "\(snap.config.seed)"
        runButton.title = "run"
    }

    private func saveRunPanel() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.json]
        p.nameFieldStringValue = "coevo-seed\(state?.config.seed ?? 0)-gen\(state?.generation ?? 0).json"
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let url = p.url else { return }
            do { try self.saveRun(to: url) } catch { NSAlert(error: error).runModal() }
        }
    }

    private func openRunPanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let url = p.url else { return }
            do { try self.openRun(from: url) } catch { NSAlert(error: error).runModal() }
        }
    }

    // MARK: frame loop

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    /// Advances the watched episode in real time (at most 6 physics steps per frame).
    func advance(wall: Double) {
        guard let e = episode else { return }
        accumulator += min(wall, 0.1) * playbackSpeed
        var n = 0
        while accumulator >= e.system.h && n < 6 {
            e.step()
            accumulator -= e.system.h
            n += 1
        }
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let wall = lastTime.map { now - $0 } ?? 0
        lastTime = now
        advance(wall: wall)
        if let e = episode {
            let c = e.system.centroid()
            camera.lookAtSmooth(SIMD3(c.x, max(0.3, c.y), c.z), frames: max(wall * 60, 0))
            stats["walked"]!.stringValue = String(format: "%.2f m", e.distance)
            stats["walk time"]!.stringValue = String(format: "%.1f s", e.walkTime)
        }
        guard let rp = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = renderer.queue.makeCommandBuffer(),
              let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        if let e = episode {
            renderer.encode(enc, system: e.system, camera: camera, aMin: Genome.aMin, size: view.drawableSize)
        }
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    // MARK: offscreen check (nothing is shown)

    func uiShot(to path: String) throws -> Bool {
        view.isPaused = true
        var ok = true
        func expect(_ c: Bool, _ what: String) {
            print("\(c ? "PASS" : "FAIL")  ui: \(what)")
            if !c { ok = false }
        }
        func fire(_ c: NSControl) { c.sendAction(c.action, to: c.target) }

        seedField.stringValue = "3"
        fire(newRunButton)
        expect(state?.config.seed == 3 && state?.population.isEmpty == true && runButton.title == "run",
               "new run takes the seed from the field")
        // run / pause through the real button, then wait for generations from the background
        fire(runButton)
        expect(runButton.title == "pause" && runner.isRunning, "run starts the background evolution")
        let deadline = Date().addingTimeInterval(60)
        while (state?.generation ?? 0) < 3 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        fire(runButton)
        expect(runButton.title == "run" && !runner.isRunning, "pause stops it")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))   // let the last generation land
        let g = state?.generation ?? -1
        expect(g >= 3, "generations arrive from the background (\(g))")
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        expect(state?.generation == g, "no generations while paused")
        expect(watched?.id == state?.population.first?.id && episode != nil, "follows the champion")
        expect(chart.history.count == g + 1, "chart has one point per generation")

        // continue headless to a more interesting population
        _ = runner.stepSync(120 - g)
        expect(state?.generation == 120, "stepped on to generation 120")

        rankPopup.selectItem(at: 2); fire(rankPopup)
        expect(!followChampion && watched?.id == state?.population[2].id && checks["follow champion"]!.state == .off,
               "rank popup picks the #3 body and stops following")
        let b = checks["follow champion"]!
        b.state = .on; fire(b)
        expect(followChampion && watched?.id == state?.population.first?.id && rankPopup.indexOfSelectedItem == 0,
               "follow champion goes back to #1")
        for (name, get) in [("x-ray", { self.renderer.xray }), ("muscles", { self.renderer.showMuscles }),
                            ("mesh", { self.renderer.showWireframe }), ("camera follows", { self.camera.follow })] {
            let c = checks[name]!
            c.state = .off; fire(c)
            let off = !get()
            c.state = .on; fire(c)
            expect(off && get(), "\(name) checkbox toggles")
        }

        // the watched episode replays the evaluation exactly
        replay()
        for _ in 0..<(Episode.settleSteps + Episode.walkSteps) { episode!.step() }
        expect(abs(episode!.distance - watched!.eval.fitness) < 1e-12,
               String(format: "watched replay reproduces the evaluation (%.4f m)", episode!.distance))

        // save and open through the same code as the panels
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("coevo-ui-check.json")
        try saveRun(to: tmp)
        let before = state!
        try openRun(from: tmp)
        expect(state!.population == before.population && state!.history == before.history, "save then open restores the run")
        _ = runner.stepSync(1)
        let resumed = state!.population
        let ref = Evolution(snapshot: try Evolution.load(tmp))
        ref.step()
        expect(resumed == ref.population, "an opened run continues exactly")

        // the picture: the champion mid-walk
        followChampion = true
        watchRank(0)
        for _ in 0..<(Episode.settleSteps + 120) { episode!.step() }
        let c = episode!.system.centroid()
        camera.target = SIMD3(c.x, max(0.3, c.y), c.z)
        camera.distance = 3.4
        stats["walked"]!.stringValue = String(format: "%.2f m", episode!.distance)
        stats["walk time"]!.stringValue = String(format: "%.1f s", episode!.walkTime)

        let size = CGSize(width: 1400, height: 880)
        window.setContentSize(size)
        layoutPanel()
        chart.display()
        let scale = 2
        let W = Int(size.width) * scale, H = Int(size.height) * scale
        guard let scene = renderer.renderImage(system: episode!.system, camera: camera, aMin: Genome.aMin, width: W, height: H),
              let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(scene, in: CGRect(x: 0, y: 0, width: W, height: H))
        if let rep = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) {
            panel.cacheDisplay(in: panel.bounds, to: rep)
            if let img = rep.cgImage {
                let f = panel.frame
                ctx.draw(img, in: CGRect(x: f.minX * CGFloat(scale), y: CGFloat(H) - f.maxY * CGFloat(scale),
                                         width: f.width * CGFloat(scale), height: f.height * CGFloat(scale)))
            }
        }
        guard let out = ctx.makeImage() else { return false }
        try writePNG(out, to: path)
        print("wrote \(path) (\(W)x\(H))")
        return ok
    }
}

func runApp(device: MTLDevice, config: EvolutionConfig, loaded: Evolution.Snapshot?, uiShot: String?, autorun: Bool) throws {
    let renderer = try Renderer(device: device)
    let app = NSApplication.shared
    app.setActivationPolicy(uiShot == nil ? .regular : .prohibited)
    let controller = AppController(renderer: renderer, config: config, loaded: loaded)
    if let path = uiShot {
        exit(try controller.uiShot(to: path) ? 0 : 1)
    }
    if autorun { controller.toggleRun() }
    let menu = NSMenu()
    let appItem = NSMenuItem()
    menu.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "Quit algovivo3d coevo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    app.mainMenu = menu
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
}
