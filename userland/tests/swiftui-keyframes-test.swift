// SPDX-License-Identifier: MIT OR Apache-2.0
// Keyframes: the values and speeds of timelines of every kind of keyframe at nine times,
// compared with Apple's measured ones, tracks, conditions, and what phases and keyframes
// draw before they start.
import AppKit
import SwiftUI

printImage()

func timeline<K: Keyframes>(_ name: String, from start: Double = 0, @KeyframesBuilder<Double> _ content: () -> K) where K.Value == Double {
    let t = KeyframeTimeline(initialValue: start, content: content), h = 1e-4
    let values = (0...8).map { t.value(time: t.duration * Double($0) / 8) }
    let speeds = (1...7).map { i -> Double in
        let x = t.duration * (Double(i) + 0.05) / 8
        return (t.value(time: x + h) - t.value(time: x - h)) / (2 * h)
    }
    func text(_ v: [Double]) -> String { v.map { String(format: "%.3f", $0) }.joined(separator: " ") }
    compare(name, "\(text([t.duration])) values \(text(values)) speeds \(text(speeds)) beyond \(text([t.value(time: 100), t.value(progress: 0.5)]))", within: 0.06)
}

func keyframes() {
    timeline("cubic") { CubicKeyframe(10, duration: 1) }
    timeline("cubics") { CubicKeyframe(10, duration: 1); CubicKeyframe(30, duration: 0.5); CubicKeyframe(0, duration: 1) }
    timeline("cubic speeds") { CubicKeyframe(10, duration: 1, startVelocity: 5, endVelocity: -3); CubicKeyframe(30, duration: 1) }
    timeline("cubic start speed") { CubicKeyframe(10, duration: 1); CubicKeyframe(30, duration: 1, startVelocity: 7) }
    timeline("linear cubic") { LinearKeyframe(10, duration: 1); CubicKeyframe(30, duration: 1) }
    timeline("cubic linear") { CubicKeyframe(10, duration: 1); LinearKeyframe(30, duration: 1) }
    timeline("linear curves") { LinearKeyframe(10, duration: 1, timingCurve: .easeIn); LinearKeyframe(30, duration: 1, timingCurve: .easeInOut) }
    timeline("moves") { MoveKeyframe(5); CubicKeyframe(10, duration: 1); MoveKeyframe(50); CubicKeyframe(60, duration: 1) }
    timeline("spring") { SpringKeyframe(10, duration: 1) }
    timeline("spring settles") { SpringKeyframe(10, spring: .bouncy) }
    timeline("springs") { SpringKeyframe(10, duration: 0.5); SpringKeyframe(0, duration: 1, spring: .bouncy) }
    timeline("cubic spring") { CubicKeyframe(10, duration: 1); SpringKeyframe(30, duration: 1) }
    timeline("spring cubic") { SpringKeyframe(10, duration: 0.5); CubicKeyframe(30, duration: 1) }
    timeline("spring speed") { SpringKeyframe(10, duration: 1, startVelocity: 40) }
    timeline("spring linear") { SpringKeyframe(10, duration: 0.5); LinearKeyframe(30, duration: 0.5) }
    timeline("none", from: 3) {}
    for second in [true, false] {
        timeline("condition \(second)") {
            KeyframeTrack {
                LinearKeyframe(10, duration: 1)
                if second { LinearKeyframe(0, duration: 1) } else { CubicKeyframe(20, duration: 2) }
                for i in 0..<2 { LinearKeyframe(Double(i), duration: 0.25) }
            }
        }
    }
}

struct Pose {
    var angle = 0.0, scale = 1.0
}

func tracks() {
    let t = KeyframeTimeline(initialValue: Pose()) {
        KeyframeTrack(\.angle) { LinearKeyframe(90, duration: 1); CubicKeyframe(0, duration: 0.5) }
        KeyframeTrack(\.scale) { CubicKeyframe(2, duration: 2) }
    }
    let values = stride(from: 0, through: 2, by: 0.25).flatMap { x -> [Double] in let p = t.value(time: x); return [p.angle, p.scale] }
    compare("tracks", "\(t.duration) \(values.map { String(format: "%.3f", $0) }.joined(separator: " "))", within: 0.06)
}

@MainActor func views() {
    let red = Color(.sRGB, red: 1, green: 0, blue: 0), points = [(2, 2), (12, 2), (22, 2)]
    check("keyframe animator at rest", KeyframeAnimator(initialValue: 20.0) { value in
        red.frame(width: value, height: 10)
    } keyframes: { _ in LinearKeyframe(30, duration: 1) }.frame(width: 30, height: 10, alignment: .leading), points)
    check("keyframe modifier at rest", red.frame(width: 10, height: 10).keyframeAnimator(initialValue: 0.0, trigger: 1) { content, value in
        content.offset(x: 10 + value)
    } keyframes: { _ in LinearKeyframe(30, duration: 1) }.frame(width: 30, height: 10, alignment: .leading), points)
    check("phases at rest", PhaseAnimator([10.0, 30.0], trigger: 1) { phase in red.frame(width: phase, height: 10) }
        .frame(width: 30, height: 10, alignment: .leading), points)
    check("phase modifier at rest", red.frame(width: 10, height: 10).phaseAnimator([5.0, 0], trigger: 0) { $0.offset(x: $1 * 4) }
        .frame(width: 30, height: 10, alignment: .leading), points)
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    keyframes()
    tracks()
    views()
}
