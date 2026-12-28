import Metal
import QuartzCore
import SwiftUI
import UIKit

/// Must match `SkyOrbUniforms` in `SkyOrbShader.metal` byte-for-byte (48 bytes, 16-byte aligned).
private struct SkyOrbUniforms {
    var time: Float = 0
    var drift: Float = 0
    var energy: Float = 0
    var trail: Float = 0
    var active: Float = 0
    var processing: Float = 0
    var cancelMix: Float = 0
    var lockMix: Float = 0
    var needsApp: Float = 0
    var isDark: Float = 0
    var pad0: Float = 0
    var pad1: Float = 0
}

/// Process-wide singleton holding the single compiled Metal pipeline state.
/// Shared across all orb instances (zero duplicate pipeline compilation or leaks).
private final class SkyOrbMetalEngine {
    static let shared: SkyOrbMetalEngine? = SkyOrbMetalEngine()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue()
        else { return nil }

        let library: MTLLibrary?
        if let bundleLib = try? device.makeDefaultLibrary(bundle: Bundle(for: SkyOrbMetalEngine.self)) {
            library = bundleLib
        } else {
            library = device.makeDefaultLibrary()
        }
        guard let library,
              let vfn = library.makeFunction(name: "skyOrbVertex"),
              let ffn = library.makeFunction(name: "skyOrbFragment")
        else { return nil }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }
}

@MainActor
private final class DisplayLinkTarget: NSObject {
    weak var owner: SkyOrbMetalUIView?
    init(owner: SkyOrbMetalUIView) { self.owner = owner }
    @objc func tick(_ link: CADisplayLink) { owner?.renderTick(link) }
}

/// Tiny (`192×192`, ~0.29 MB VRAM) GPU-accelerated ChatGPT Sky-Cloud Fluid Orb view.
/// Safe for both Main App and iOS 16 Keyboard Extension:
/// - Automatically pauses when off-screen, backgrounded, or `reduceMotion` is on.
/// - Never submits Metal command buffers while backgrounded.
/// - Zero per-frame heap allocations; weak display-link proxy guarantees zero retain cycles.
final class SkyOrbMetalUIView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private let engine: SkyOrbMetalEngine? = SkyOrbMetalEngine.shared
    private var displayLink: CADisplayLink?
    private var proxy: DisplayLinkTarget?

    private var meter: AudioLevelMeter?
    private var mood: SignatureVoiceOrb.Mood = .idle
    private var isDark = false
    private var reduceMotion = false
    private var externallyPaused = false
    private var isBackgrounded = false

    // Smoothly integrated animation & shader transition state
    private var uniforms = SkyOrbUniforms()
    private var smoothedEnergy: Double = 0
    private var peakTrail: Double = 0
    private var driftPhase: Double = 1.8
    private var elapsed: Double = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var observers: [NSObjectProtocol] = []

    static var isMetalAvailable: Bool { SkyOrbMetalEngine.shared != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        stopDisplayLink()
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func setup() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false

        if let engine {
            metalLayer.device = engine.device
            metalLayer.pixelFormat = .bgra8Unorm
            metalLayer.framebufferOnly = true
            metalLayer.maximumDrawableCount = 2
            metalLayer.isOpaque = false
            metalLayer.presentsWithTransaction = false
            // 192×192 × 4 B × 2 = 294 KB VRAM (60× smaller than full-screen Canvas)
            metalLayer.drawableSize = CGSize(width: 192, height: 192)
        }

        // Extension-safe background/foreground notifications (avoids UIApplication.shared in .appex)
        let bgNames: [Notification.Name] = [
            Notification.Name("UIApplicationDidEnterBackgroundNotification"),
            Notification.Name("NSExtensionHostDidEnterBackgroundNotification"),
        ]
        let fgNames: [Notification.Name] = [
            Notification.Name("UIApplicationWillEnterForegroundNotification"),
            Notification.Name("NSExtensionHostWillEnterForegroundNotification"),
        ]
        for name in bgNames {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.isBackgrounded = true
                self?.updateDisplayLinkState()
            })
        }
        for name in fgNames {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.isBackgrounded = false
                self?.lastTimestamp = 0
                self?.updateDisplayLinkState()
            })
        }
    }

    func configure(
        meter: AudioLevelMeter,
        mood: SignatureVoiceOrb.Mood,
        isDark: Bool,
        reduceMotion: Bool,
        paused: Bool
    ) {
        let stateChanged = (self.mood != mood || self.isDark != isDark || self.reduceMotion != reduceMotion || self.externallyPaused != paused)
        self.meter = meter
        self.mood = mood
        self.isDark = isDark
        self.reduceMotion = reduceMotion
        self.externallyPaused = paused

        if stateChanged {
            updateDisplayLinkState()
            if reduceMotion || mood == .needsApp {
                snapUniformsToTargets()
                drawOnce()
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            lastTimestamp = 0
            snapUniformsToTargets()
            drawOnce()
            updateDisplayLinkState()
        } else {
            stopDisplayLink()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Keep fixed ultra-compact 192×192 backing surface regardless of scale factor.
        if metalLayer.drawableSize != CGSize(width: 192, height: 192) {
            metalLayer.drawableSize = CGSize(width: 192, height: 192)
        }
    }

    private var isActiveMood: Bool {
        switch mood {
        case .holding, .cancel, .lock, .locked, .processing: return true
        case .idle, .needsApp: return false
        }
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil, engine != nil else { return }
        let target = DisplayLinkTarget(owner: self)
        proxy = target
        let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        proxy = nil
    }

    private func updateDisplayLinkState() {
        guard window != nil, !isBackgrounded, !externallyPaused, engine != nil else {
            stopDisplayLink()
            return
        }
        if reduceMotion {
            stopDisplayLink()
            return
        }
        startDisplayLinkIfNeeded()
        // 60 fps while actively speaking/processing; ultra-calm 18 fps cloud drift when idle.
        let highFPS = isActiveMood || isTransitioning
        let preferred: Float = highFPS ? 60 : 18
        displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: preferred)
        displayLink?.isPaused = false
    }

    private var isTransitioning: Bool {
        let tActive: Float = isActiveMood ? 1 : 0
        let tProc: Float = mood == .processing ? 1 : 0
        let tCancel: Float = mood == .cancel ? 1 : 0
        let tLock: Float = mood == .lock ? 1 : 0
        let tNeeds: Float = mood == .needsApp ? 1 : 0
        return abs(uniforms.active - tActive) > 0.02
            || abs(uniforms.processing - tProc) > 0.02
            || abs(uniforms.cancelMix - tCancel) > 0.02
            || abs(uniforms.lockMix - tLock) > 0.02
            || abs(uniforms.needsApp - tNeeds) > 0.02
            || smoothedEnergy > 0.02
            || peakTrail > 0.02
    }

    private func snapUniformsToTargets() {
        uniforms.active = isActiveMood ? 1 : 0
        uniforms.processing = mood == .processing ? 1 : 0
        uniforms.cancelMix = mood == .cancel ? 1 : 0
        uniforms.lockMix = mood == .lock ? 1 : 0
        uniforms.needsApp = mood == .needsApp ? 1 : 0
        uniforms.isDark = isDark ? 1 : 0
        if !isActiveMood {
            smoothedEnergy = 0
            peakTrail = 0
            uniforms.energy = 0
            uniforms.trail = 0
        }
        uniforms.drift = Float(driftPhase)
        uniforms.time = Float(elapsed)
    }

    fileprivate func renderTick(_ link: CADisplayLink) {
        guard window != nil, !isBackgrounded, !externallyPaused else {
            stopDisplayLink()
            return
        }
        let now = link.timestamp
        let dt = lastTimestamp > 0 ? min(0.05, max(0.001, now - lastTimestamp)) : (1.0 / 30.0)
        lastTimestamp = now
        elapsed += dt

        // Read live lock-free audio level
        let rawTarget: Double = {
            switch mood {
            case .holding, .cancel, .lock, .locked:
                return Double(meter?.current ?? 0)
            case .processing:
                return 0.24 + 0.14 * sin(elapsed * 3.6)
            case .idle, .needsApp:
                return 0
            }
        }()

        // Snappy syllable attack (24/s) + fluid weighted release (7.5/s)
        let attackRate = rawTarget > smoothedEnergy ? 24.0 : 7.5
        smoothedEnergy += (rawTarget - smoothedEnergy) * (1.0 - exp(-attackRate * dt))
        if smoothedEnergy < 0.004 && rawTarget == 0 { smoothedEnergy = 0 }

        let trailRate = smoothedEnergy > peakTrail ? 9.0 : 3.2
        peakTrail += (smoothedEnergy - peakTrail) * (1.0 - exp(-trailRate * dt))
        if peakTrail < 0.004 && smoothedEnergy == 0 { peakTrail = 0 }

        // Dreamy calm cloud drift at rest; vivid billowing swirl when speaking!
        let procFactor: Double = mood == .processing ? 1.15 : 0
        let idleSpeed: Double = mood == .needsApp ? 0.12 : 0.36
        driftPhase += dt * (idleSpeed + smoothedEnergy * 3.6 + procFactor)

        // Smooth uniform interpolation for zero harsh mood snaps
        let blend = Float(1.0 - exp(-11.0 * dt))
        uniforms.active += ((isActiveMood ? 1 : 0) - uniforms.active) * blend
        uniforms.processing += ((mood == .processing ? 1 : 0) - uniforms.processing) * blend
        uniforms.cancelMix += ((mood == .cancel ? 1 : 0) - uniforms.cancelMix) * blend
        uniforms.lockMix += ((mood == .lock ? 1 : 0) - uniforms.lockMix) * blend
        uniforms.needsApp += ((mood == .needsApp ? 1 : 0) - uniforms.needsApp) * blend
        uniforms.isDark += ((isDark ? 1 : 0) - uniforms.isDark) * blend
        uniforms.time = Float(elapsed)
        uniforms.drift = Float(driftPhase)
        uniforms.energy = Float(smoothedEnergy)
        uniforms.trail = Float(peakTrail)

        drawOnce()

        // Drop back to 18 fps once transition & trail settle cleanly at idle.
        if !isActiveMood && !isTransitioning {
            displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 24, preferred: 18)
        }
    }

    private func drawOnce() {
        guard !isBackgrounded,
              let engine,
              let drawable = metalLayer.nextDrawable(),
              let cmd = engine.queue.makeCommandBuffer()
        else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(engine.pipeline)
        var u = uniforms
        enc.setFragmentBytes(&u, length: MemoryLayout<SkyOrbUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()

        cmd.present(drawable)
        cmd.commit()
    }
}

struct SkyOrbMetalRepresentable: UIViewRepresentable {
    let meter: AudioLevelMeter
    let mood: SignatureVoiceOrb.Mood
    let isDark: Bool
    let reduceMotion: Bool
    var paused: Bool = false

    func makeUIView(context: Context) -> SkyOrbMetalUIView {
        let view = SkyOrbMetalUIView(frame: .zero)
        view.configure(meter: meter, mood: mood, isDark: isDark, reduceMotion: reduceMotion, paused: paused)
        return view
    }

    func updateUIView(_ uiView: SkyOrbMetalUIView, context: Context) {
        uiView.configure(meter: meter, mood: mood, isDark: isDark, reduceMotion: reduceMotion, paused: paused)
    }
}
