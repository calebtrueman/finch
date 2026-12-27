// SPDX-License-Identifier: MIT OR Apache-2.0
// NSImageView's symbol effects from Swift: which Objective-C effect, options and flags each
// overlay method passes on, seen by a subclass, and which method the short Objective-C
// forms end in; compared with Apple's.
import AppKit
import Symbols

final class Watcher: NSImageView {
  func note(_ name: String, _ effect: AnyObject?, _ options: AnyObject?, _ animated: Bool?) {
    func value(_ o: AnyObject?, _ key: String) -> String { (o as? NSObject)?.value(forKey: key).map { "\($0)" } ?? "nil" }
    print("\(name): \(effect.map { "\(type(of: $0)) \(value($0, "_effectType"))" } ?? "-")",
      options == nil ? "no options" : "speed \(value(options, "_speed")) repeat \(value(options, "_repeatBehavior")) \(value(options, "_repeatCount"))",
      animated.map { $0 ? "animated" : "at once" } ?? "")
  }
  override func __add(_ e: __NSSymbolEffect, options o: __NSSymbolEffectOptions, animated a: Bool) { note("add", e, o, a) }
  override func __removeSymbolEffect(ofType e: __NSSymbolEffect, options o: __NSSymbolEffectOptions, animated a: Bool) { note("remove", e, o, a) }
  override func __removeAllSymbolEffects(with o: __NSSymbolEffectOptions, animated a: Bool) { note("remove all", nil, o, a) }
  override func __setSymbolImage(_ image: NSImage, with t: __NSSymbolContentTransition, options o: __NSSymbolEffectOptions) {
    note("set \(image.accessibilityDescription ?? "")", t, o, nil)
  }
}

@main struct Test {
  @MainActor static func main() {
    print(String(cString: class_getImageName(NSImageView.self)!))
    _ = NSApplication.shared
    let v = Watcher(image: NSImage(systemSymbolName: "star", accessibilityDescription: "star")!)
    let heart = NSImage(systemSymbolName: "heart", accessibilityDescription: "heart")!
    v.addSymbolEffect(.pulse)
    v.addSymbolEffect(.bounce.up, options: .speed(2).repeat(3))
    v.addSymbolEffect(.scale.up.byLayer, animated: false)
    v.addSymbolEffect(.disappear)
    v.addSymbolEffect(.appear, options: .nonRepeating)
    v.addSymbolEffect(.wiggle.left)
    v.addSymbolEffect(.rotate, options: .repeat(.continuous))
    v.addSymbolEffect(.breathe, options: .repeating)
    v.addSymbolEffect(.drawOn)
    v.addSymbolEffect(.drawOff)
    v.addSymbolEffect(.variableColor.reversing)
    v.removeSymbolEffect(ofType: .pulse)
    v.removeSymbolEffect(ofType: .bounce)
    v.removeSymbolEffect(ofType: .scale, options: .speed(2), animated: false)
    v.removeSymbolEffect(ofType: .bounce, animated: false)
    v.removeSymbolEffect(ofType: .pulse, animated: false)
    v.removeAllSymbolEffects()
    v.removeAllSymbolEffects(options: .nonRepeating, animated: false)
    v.setSymbolImage(heart, contentTransition: .replace)
    v.setSymbolImage(heart, contentTransition: .automatic, options: .speed(2))
    v.setSymbolImage(heart, contentTransition: .replace.magic(fallback: .offUp))

    print("the short forms")
    let pulse = __NSSymbolPulseEffect()
    v.perform(NSSelectorFromString("addSymbolEffect:"), with: pulse)
    v.perform(NSSelectorFromString("addSymbolEffect:options:"), with: pulse, with: __NSSymbolEffectOptions(speed: 2))
    v.perform(NSSelectorFromString("removeSymbolEffectOfType:"), with: pulse)
    v.perform(NSSelectorFromString("removeSymbolEffectOfType:options:"), with: pulse, with: __NSSymbolEffectOptions(speed: 2))
    v.perform(NSSelectorFromString("removeAllSymbolEffects"))
    v.perform(NSSelectorFromString("removeAllSymbolEffectsWithOptions:"), with: __NSSymbolEffectOptions(speed: 2))
    v.perform(NSSelectorFromString("setSymbolImage:withContentTransition:"), with: heart, with: __NSSymbolAutomaticContentTransition())
  }
}
