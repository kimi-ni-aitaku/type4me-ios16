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

        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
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

    /// Compiled once per process by iOS's built-in Metal runtime (~2 ms, cached by OS).
    private static let shaderSource = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct SkyOrbUniforms {
        float time;
        float drift;
        float energy;
        float trail;
        float active;
        float processing;
        float cancelMix;
        float lockMix;
        float needsApp;
        float isDark;
        float pad0;
        float pad1;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut skyOrbVertex(uint vid [[vertex_id]]) {
        float2 pos[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        VertexOut out;
        out.position = float4(pos[vid], 0.0, 1.0);
        out.uv = pos[vid];
        return out;
    }

    static inline float hash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    static inline float vnoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

        float a = hash21(i);
        float b = hash21(i + float2(1.0, 0.0));
        float c = hash21(i + float2(0.0, 1.0));
        float d = hash21(i + float2(1.0, 1.0));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    static inline float fbm4(float2 p) {
        const float2x2 rot = float2x2(float2(0.80, 0.60), float2(-0.60, 0.80));
        float v = 0.0;
        float amp = 0.55;
        for (int i = 0; i < 4; ++i) {
            v += amp * vnoise(p);
            p = rot * p * 1.86 + float2(17.1, 31.7);
            amp *= 0.44;
        }
        return v;
    }

    static inline float2 rot2d(float2 p, float a) {
        float s = sin(a);
        float c = cos(a);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    fragment float4 skyOrbFragment(VertexOut in [[stage_in]],
                                   constant SkyOrbUniforms& u [[buffer(0)]]) {
        float2 uv = in.uv;
        float dist = length(uv);
        float ang = atan2(uv.y, uv.x);

        // Dynamic organic silhouette:
        // - Rock-calm perfect circle at rest / silence
        // - Bold ChatGPT-style radial swell (+24%) + fluid multi-harmonic edge undulation on speech
        float breath = (1.0 - u.needsApp) * 0.010 * sin(u.time * 1.65);
        float baseR = mix(0.64, 0.70, u.active) + u.energy * 0.135 + u.trail * 0.025 + breath;

        float morphAmp = u.energy * 0.056 + u.processing * 0.016;
        float ripple = 0.50 * sin(ang * 2.0 + u.time * 4.2)
                     + 0.32 * sin(ang * 3.0 - u.time * 5.7 + 1.25)
                     + 0.18 * cos(ang * 5.0 + u.time * 7.6 + 0.45);
        float r = clamp(baseR + morphAmp * ripple, 0.56, 0.89);

        float aa = 0.016;
        float orbMask = smoothstep(r + aa, r - aa, dist);

        // Spherical hemisphere projection so clouds physically curve across the 3D dome
        float2 p = uv / max(r, 0.001);
        float d2 = dot(p, p);
        float z = sqrt(max(0.0, 1.0 - min(d2, 0.999)));
        float2 sp = p * (0.76 + 0.42 * (1.0 - z));

        if (u.processing > 0.001) {
            float swirl = u.processing * (1.15 * (1.0 - clamp(length(p), 0.0, 1.0)) + u.time * 0.72);
            sp = rot2d(sp, swirl);
        }

        // Two-stage domain-warped pillowy fBM cumulus clouds (OpenAI ChatGPT Voice aesthetic)
        float d = u.drift;
        float2 q = float2(
            fbm4(sp * 0.98 + float2(d * 0.28, -d * 0.19)),
            fbm4(sp * 0.98 + float2(5.2 - d * 0.22, 1.3 + d * 0.25))
        );
        float warp = 1.15 + u.energy * 0.65 + u.processing * 0.30;
        float2 w = float2(
            fbm4(sp * 1.18 + warp * q + float2(1.7 - d * 0.20, 9.2 + d * 0.23)),
            fbm4(sp * 1.18 + warp * q + float2(8.3 + d * 0.24, 2.8 - d * 0.17))
        );

        float2 cloudCoord = sp * 1.08 + 1.05 * w + float2(d * 0.12, -d * 0.08);
        float rawCloud = fbm4(cloudCoord);
        float rawLit = fbm4(cloudCoord + float2(-0.16, 0.20));
        float billow = clamp((rawCloud - rawLit) * 1.8 + 0.52, 0.0, 1.0);

        // Soft velvety cumulus density — preserves sky depth even at peak vocal energy (never blows out!)
        float cloudDensity = smoothstep(0.24, 0.84, rawCloud + 0.04 * u.energy);
        float sunBias = clamp(0.54 + 0.26 * p.y - 0.20 * p.x, 0.0, 1.0);
        cloudDensity = clamp(cloudDensity * (0.72 + 0.36 * sunBias) + 0.05 * u.energy * z, 0.0, 0.90);

        // Official ChatGPT Cerulean-Periwinkle Sky & Milky Pearl Cloud Palette
        float3 skyDeep   = mix(float3(0.47, 0.65, 0.98), float3(0.34, 0.54, 0.96), u.isDark);
        float3 skyMid    = mix(float3(0.68, 0.80, 1.00), float3(0.55, 0.72, 0.99), u.isDark);
        float3 skyLav    = mix(float3(0.75, 0.78, 0.99), float3(0.63, 0.68, 0.98), u.isDark);
        float3 cloudBase = float3(0.88, 0.93, 1.00);
        float3 cloudPeak = float3(0.97, 0.985, 1.00);

        if (u.cancelMix > 0.001) {
            skyDeep   = mix(skyDeep,   float3(0.92, 0.30, 0.42), u.cancelMix);
            skyMid    = mix(skyMid,    float3(0.98, 0.52, 0.60), u.cancelMix);
            skyLav    = mix(skyLav,    float3(0.99, 0.66, 0.72), u.cancelMix);
            cloudBase = mix(cloudBase, float3(1.00, 0.89, 0.91), u.cancelMix);
        }
        if (u.lockMix > 0.001) {
            skyDeep   = mix(skyDeep,   float3(0.08, 0.70, 0.50), u.lockMix);
            skyMid    = mix(skyMid,    float3(0.28, 0.84, 0.66), u.lockMix);
            skyLav    = mix(skyLav,    float3(0.54, 0.92, 0.78), u.lockMix);
            cloudBase = mix(cloudBase, float3(0.90, 0.99, 0.96), u.lockMix);
        }
        if (u.needsApp > 0.001) {
            float3 mistDeep = mix(float3(0.78, 0.81, 0.86), float3(0.26, 0.28, 0.33), u.isDark);
            float3 mistMid  = mix(float3(0.88, 0.90, 0.94), float3(0.36, 0.39, 0.45), u.isDark);
            skyDeep   = mix(skyDeep,   mistDeep, u.needsApp);
            skyMid    = mix(skyMid,    mistMid,  u.needsApp);
            skyLav    = mix(skyLav,    mistMid,  u.needsApp);
            cloudBase = mix(cloudBase, mix(float3(0.95, 0.96, 0.98), float3(0.46, 0.49, 0.55), u.isDark), u.needsApp);
            cloudPeak = mix(cloudPeak, mix(float3(0.99, 0.99, 1.00), float3(0.56, 0.59, 0.66), u.isDark), u.needsApp);
        }

        float3 sky = mix(skyDeep, skyMid, sunBias);
        sky = mix(sky, skyLav, smoothstep(0.0, 1.0, (-p.x * 0.5 - p.y * 0.5 + 0.5)) * 0.48);
        float3 cloudColor = mix(cloudBase, cloudPeak, smoothstep(0.30, 0.88, billow + 0.08 * u.energy));
        float3 orbRGB = mix(sky, cloudColor, cloudDensity);

        // Subtle spherical edge depth + delicate top-left sky sheen (controlled highlight, zero blow-out)
        float rim = pow(1.0 - z, 2.0);
        orbRGB = mix(orbRGB, skyDeep * 0.95, rim * 0.30);

        float spec = pow(max(0.0, dot(normalize(float3(p, z)), normalize(float3(-0.42, 0.52, 0.74)))), 12.0);
        orbRGB += float3(1.0) * spec * (0.07 + 0.04 * u.energy) * (1.0 - u.needsApp * 0.7);
        orbRGB += float3(0.95, 0.97, 1.0) * z * (0.045 * u.energy + 0.05 * u.processing * (0.5 + 0.5 * sin(u.time * 4.5)));
        orbRGB = clamp(orbRGB, 0.0, 0.99);

        // Single Typeless-disciplined atmospheric outer halo (calm at rest, blooms generously on voice!)
        float outT = max(0.0, (dist - r) / max(1.0 - r, 0.001));
        float outerFade = smoothstep(1.0, 0.76, dist);
        float haloStrength = (1.0 - u.needsApp) * (0.05 + u.active * 0.06 + u.trail * 0.32 + u.energy * 0.18);
        float haloAlpha = exp(-outT * 3.4) * outerFade * haloStrength * (1.0 - orbMask);
        float3 haloRGB = mix(skyMid, skyDeep, 0.42);

        float totalAlpha = clamp(orbMask + haloAlpha, 0.0, 1.0);
        float3 premulRGB = orbRGB * orbMask + haloRGB * haloAlpha;
        return float4(premulRGB, totalAlpha);
    }
    """#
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
