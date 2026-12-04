import Foundation
import simd

/// Where things are and what a finger does: everything that moves, without drawing it.
/// Points count from the top left, cells (of `cell` points) from the bottom left.
struct HeroStage {
    static let agentCount = 8, rippleCount = 4, sparkCount = 28
    static let accentColor = 8

    enum Haptic { case light, selection }
    enum Pointer { case down, move, up }

    struct Layout {
        var width = 1.0, height = 1.0
        var top = 0.0, bottom = 0.0
        var cell = 3.0
        var tileHalfCells = 6.0
        var tileX = [Double](repeating: 0, count: agentCount)
        var vignette = SIMD2<Double>(), vignetteSize = SIMD2<Double>()
        var text = SIMD2<Double>(), textSize = SIMD2<Double>()
        var dockY = 0.0, busY = 0.0, pipsY = 0.0
        var fieldHalfWidth = 0.0
        var tileSize: Double { tileHalfCells * 2 * cell }

        func cells(_ x: Double, _ y: Double) -> SIMD2<Double> { SIMD2((x / cell).rounded(.down), ((height - y) / cell).rounded(.down)) }
        func row(_ y: Double) -> Double { ((height - y) / cell).rounded() }
    }

    struct Spark { var x = 0.0, y = 0.0, vx = 0.0, vy = 0.0, life = 0.0, maxLife = 1.0; var color = accentColor }
    struct Ripple { var x = 0.0, y = 0.0, progress = -1.0, radius = 15.0 }

    /// What one picture shows.
    struct Frame {
        var beat = 0, seconds = 0.0
        var progress: Double { seconds / HeroScore.beatSeconds }
        var reveal = 0.0, flash = 0.0
        var act = [Double](repeating: 0, count: agentCount), packet = [Double](repeating: -1, count: agentCount), pressed = [Bool](repeating: false, count: agentCount)
    }

    private(set) var layout = Layout()
    private(set) var sparks = [Spark](repeating: Spark(), count: sparkCount)
    private(set) var ripples = [Ripple](repeating: Ripple(), count: rippleCount)
    private(set) var pointerCell = SIMD2<Double>(-999, -999)
    private(set) var pointerAlpha = 0.0
    var onHaptic: ((Haptic) -> Void)?

    private var clock = 0.0, offset = 0.0
    private var act = [Double](repeating: 0, count: agentCount), press = [Double](repeating: 0, count: agentCount), packet = [Double](repeating: -1, count: agentCount)
    private var lastStrum = [Double](repeating: -10, count: agentCount)
    private var flash = 0.0
    private var nextSpark = 0, nextRipple = 0
    private var isDown = false, swiped = false
    private var down = SIMD2<Double>(), trail = 0.0
    private var random: UInt32 = 0x9e37_79b9

    private mutating func rand() -> Double {
        random ^= random << 13
        random ^= random >> 17
        random ^= random << 5
        return Double(random % 1_000_000) / 1_000_000
    }

    // MARK: time

    /// `time`: seconds of the animation. `dt`: since the last picture, 0 for a still one.
    mutating func advance(to time: Double, dt: Double, beats: [HeroScore.Beat]) -> Frame {
        clock = time
        if dt > 0 { decay(dt) }
        let t = HeroScore.wrap(time + offset)
        var frame = Frame()
        frame.beat = min(HeroScore.beatCount - 1, Int(t / HeroScore.beatSeconds))
        frame.seconds = t - Double(frame.beat) * HeroScore.beatSeconds
        let leaving = 1 - Self.smooth(HeroScore.beatSeconds - 0.28, HeroScore.beatSeconds, frame.seconds)
        frame.reveal = Self.smooth(0, 0.24, frame.seconds) * leaving
        frame.flash = min(1, max(flash, exp(-frame.seconds * 4.5) * 0.65))
        let agents = beats[frame.beat].agents
        for i in 0..<Self.agentCount {
            var idle = 0.0, sent = -1.0
            if let position = agents.firstIndex(of: i) {
                let age = frame.seconds - Double(position) * (agents.count > 2 ? 0.24 : 0.45)
                if age >= 0 {
                    idle = Self.smooth(0, 0.16, age) * leaving * (agents.count > 2 ? 0.92 : 1)
                    if age >= 0.08, age < 0.44 { sent = (age - 0.08) / 0.36 }
                }
            }
            frame.act[i] = min(1, max(idle, act[i]))
            frame.packet[i] = packet[i] >= 0 ? packet[i] : sent
            frame.pressed[i] = press[i] > 0
        }
        return frame
    }

    static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private mutating func decay(_ dt: Double) {
        if !isDown { pointerAlpha *= exp(-dt * 4.5) }
        flash *= exp(-dt * 4)
        for i in 0..<Self.agentCount {
            act[i] *= exp(-dt * 1.6)
            press[i] = max(0, press[i] - dt)
            guard packet[i] >= 0 else { continue }
            packet[i] += dt / 0.36
            if packet[i] >= 1 {
                packet[i] = -1
                spark(SIMD2((layout.tileX[i] / layout.cell).rounded(), layout.row(layout.busY)), count: 3, color: i, speed: 9)
            }
        }
        for k in ripples.indices where ripples[k].progress >= 0 {
            ripples[k].progress += dt / 0.7
            if ripples[k].progress >= 1 { ripples[k].progress = -1 }
        }
        for k in sparks.indices where sparks[k].life > 0 {
            sparks[k].life = max(0, sparks[k].life - dt)
            sparks[k].x += sparks[k].vx * dt
            sparks[k].y += sparks[k].vy * dt
            sparks[k].vx *= exp(-dt * 3.8)
            sparks[k].vy *= exp(-dt * 3.8)
        }
    }

    private mutating func spark(_ at: SIMD2<Double>, count: Int, color: Int, speed: Double) {
        for _ in 0..<count {
            let angle = rand() * .pi * 2, v = speed * (0.4 + rand() * 0.75)
            var s = Spark()
            s.x = at.x + (rand() - 0.5) * 4
            s.y = at.y + (rand() - 0.5) * 4
            (s.vx, s.vy) = (cos(angle) * v, sin(angle) * v)
            s.maxLife = 0.28 + rand() * 0.25
            s.life = s.maxLife
            s.color = color
            sparks[nextSpark] = s
            nextSpark = (nextSpark + 1) % Self.sparkCount
        }
    }

    // MARK: the finger

    /// Tap or swipe the stage for another scene, tap or stroke the agents, or draw a trail of light.
    mutating func pointer(_ phase: Pointer, x: Double, y: Double) {
        let cell = layout.cells(x, y)
        switch phase {
        case .down:
            (isDown, swiped, down) = (true, false, SIMD2(x, y))
            (pointerCell, pointerAlpha) = (cell, 1)
            if let agent = agent(x, y) {
                trigger(agent, pressed: true)
                swiped = true
            }
        case .move:
            trail += simd_length(cell - pointerCell)
            (isDown, pointerCell, pointerAlpha) = (true, cell, 1)
            if trail >= 3 {
                trail = 0
                spark(cell, count: 1, color: Self.accentColor, speed: 5)
            }
            if let agent = agent(x, y), clock - lastStrum[agent] > 0.35 {
                trigger(agent, pressed: false)
                swiped = true
            } else if !swiped, abs(x - down.x) > 42, abs(x - down.x) > abs(y - down.y) * 1.2 {
                swiped = true
                jump(x < down.x ? 1 : -1)
            }
        case .up:
            isDown = false
            guard !swiped, simd_length(SIMD2(x, y) - down) < 18 else { return }
            if y < layout.dockY - layout.tileSize / 2 - 6 { jump(1) }
            ripples[nextRipple] = Ripple(x: cell.x, y: cell.y, progress: 0, radius: 14 + (rand() * 5).rounded(.down))
            nextRipple = (nextRipple + 1) % Self.rippleCount
            spark(cell, count: 4, color: Self.accentColor, speed: 10)
        }
    }

    private func agent(_ x: Double, _ y: Double) -> Int? {
        let reach = layout.tileSize / 2 + 5
        return layout.tileX.firstIndex { abs(x - $0) <= reach && abs(y - layout.dockY) <= reach }
    }

    private mutating func trigger(_ agent: Int, pressed: Bool) {
        lastStrum[agent] = clock
        act[agent] = 1
        if pressed { press[agent] = 0.14 }
        packet[agent] = 0
        spark(layout.cells(layout.tileX[agent], layout.dockY), count: pressed ? 6 : 3, color: agent, speed: pressed ? 14 : 9)
        onHaptic?(pressed ? .light : .selection)
    }

    private mutating func jump(_ by: Int) {
        let now = Int(HeroScore.wrap(clock + offset) / HeroScore.beatSeconds)
        let next = (now + by + HeroScore.beatCount) % HeroScore.beatCount
        offset = HeroScore.wrap(Double(next) * HeroScore.beatSeconds + 0.02 - clock)
        flash = 1
        spark(layout.cells(layout.vignette.x, layout.vignette.y), count: 10, color: Self.accentColor, speed: 16)
        onHaptic?(.light)
    }

    // MARK: layout

    /// `stage`: the free part of the screen, from the top, between the bar and the text above the buttons.
    mutating func lay(width: Double, height: Double, stage: ClosedRange<Double>?) {
        var l = Layout()
        (l.width, l.height) = (width, height)
        (l.top, l.bottom) = (stage?.lowerBound ?? height * 0.11, stage?.upperBound ?? height * 0.57)
        let stageHeight = max(210, l.bottom - l.top), agents = Double(Self.agentCount)
        let aspect = Double(HeroPixelScene.height) / Double(HeroPixelScene.width), textAspect = HeroTypewriter.height / HeroTypewriter.width
        func textSize(_ w: Double) -> SIMD2<Double> { SIMD2(w, (w * textAspect).rounded()) }
        let dockGap: Double, bus: Double
        var gap1, gap2, gap3: Double
        let large = width >= 680 && stageHeight >= 320

        if large {
            let scale = max(1.08, min(1.85, (stageHeight - 36) / 326, min(width - 96, 1280) / 680))
            l.cell = scale >= 1.24 ? 4 : 3
            l.tileHalfCells = l.cell == 4 ? (scale >= 1.48 ? 7 : 6) : 7
            let tile = l.tileSize
            let halfW = max(26, (min(width - 96, 184 * min(1.92, scale * 1.06)) / (2 * l.cell)).rounded())
            func picture(_ half: Double, atLeast: Double) -> SIMD2<Double> {
                let w = half * 2 * l.cell
                return SIMD2(w, max(atLeast, (w * aspect / (2 * l.cell)).rounded()) * 2 * l.cell)
            }
            l.vignetteSize = picture(halfW, atLeast: 12)
            l.textSize = textSize(min(width - 64, (368 * scale).rounded()))
            let widest = ((width - 96 - agents * tile) / (agents - 1)).rounded(.down)
            dockGap = max(6, min(20, (10 * scale).rounded(), widest))
            (gap1, gap2, gap3) = ((14 * scale).rounded(), (22 * scale).rounded(), (18 * scale).rounded())
            let stack = l.vignetteSize.y + gap1 + l.textSize.y + gap2 + tile + gap3 + l.cell * 2
            if stack > stageHeight - 32 {
                let shrink = (stageHeight - 32) / stack
                l.vignetteSize = picture(max(24, (halfW * shrink).rounded(.down)), atLeast: 11)
                l.textSize = textSize(max(320, (l.textSize.x * shrink).rounded()))
                (gap1, gap2, gap3) = (max(10, (gap1 * shrink).rounded()), max(16, (gap2 * shrink).rounded()), max(12, (gap3 * shrink).rounded()))
            }
            bus = max(l.cell * 3, (gap2 * 0.56).rounded())
        } else {
            let compact = stageHeight < 285
            l.tileHalfCells = width >= 375 ? 6 : 5
            dockGap = min(8, max(4, ((width - 36 - agents * l.tileSize) / (agents - 1)).rounded(.down)))
            let w = ((compact ? 156 : 180) / l.cell).rounded() * l.cell
            l.vignetteSize = SIMD2(w, (w * aspect / l.cell).rounded() * l.cell)
            l.textSize = textSize(min(width - 16, compact ? 328 : 370))
            (gap1, gap2, gap3, bus) = compact ? (10, 16, 15, 10) : (15, 22, 20, 14)
        }

        let tile = l.tileSize, dockWidth = agents * tile + (agents - 1) * dockGap
        let stack = l.vignetteSize.y + gap1 + l.textSize.y + gap2 + tile + gap3 + l.cell * 2
        let start = l.top + max(6, (stageHeight - stack) * (large ? 0.5 : 0.48))
        func snap(_ value: Double) -> Double { (value / l.cell).rounded() * l.cell }
        l.vignette = SIMD2(width / 2, snap(start + l.vignetteSize.y / 2))
        l.text = SIMD2(width / 2, (start + l.vignetteSize.y + gap1 + l.textSize.y / 2).rounded())
        l.dockY = snap(start + l.vignetteSize.y + gap1 + l.textSize.y + gap2 + tile / 2)
        l.busY = snap(l.dockY - tile / 2 - bus)
        l.pipsY = snap(l.dockY + tile / 2 + gap3)
        for i in 0..<Self.agentCount { l.tileX[i] = snap((width - dockWidth) / 2 + tile / 2 + Double(i) * (tile + dockGap)) }
        l.fieldHalfWidth = large ? min(width / 2, max(l.textSize.x * 0.82, width * 0.44)) : width / 2
        layout = l
    }
}
