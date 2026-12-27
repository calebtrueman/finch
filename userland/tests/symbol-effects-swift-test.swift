// SPDX-License-Identifier: MIT OR Apache-2.0
// Symbols' Swift API: every effect and its variants, configurations, options and repeat
// behaviours, printed whole, their equality and sizes, and the Objective-C object each
// stands for (what AppKit is given); compared with Apple's.
import Foundation
import ObjectiveC
import Symbols

extension SymbolEffect {
  // (the frameworks' own way across, which AppKit uses)
  @_silgen_name("$s7Symbols12SymbolEffectPAAE04objcC0So08NSSymbolC0CSgvg") func objcEffect_() -> AnyObject?
  @_silgen_name("$s7Symbols12SymbolEffectPAAE14objcTransitionSo015NSSymbolContentE0CSgvg") func objcTransition_() -> AnyObject?

  func report(_ name: String) {
    show(name, self)
    show(name + "'s configuration", configuration)
    print("  equal to itself:", self == self, configuration == configuration, "hash:", hashValue == hashValue)
    print("  effect:", objc(objcEffect_()), "transition:", objc(objcTransition_()))
  }
}

extension SymbolEffectOptions {
  @_silgen_name("$s7Symbols19SymbolEffectOptionsV18objcRepresentationSo08NSSymbolcD0Cvg") func objc_() -> AnyObject
  @_silgen_name("$s7Symbols19SymbolEffectOptionsV18objcRepresentationACSo08NSSymbolcD0C_tcfC") static func from(_ o: __owned AnyObject) -> SymbolEffectOptions
}

func show<T>(_ name: String, _ value: T) {
  print("== \(name): \(value)")
  dump(value)
}

/// An object as its class and instance variables.
func objc(_ o: AnyObject?) -> String {
  guard let o = o as? NSObject else { return "nil" }
  var s = "\(type(of: o))("
  var c: AnyClass? = type(of: o)
  while let k = c, k != NSObject.self {
    var n: UInt32 = 0
    let ivars = class_copyIvarList(k, &n)
    for i in 0..<Int(n) {
      let name = String(cString: ivar_getName(ivars![i])!)
      let value = o.value(forKey: name)
      s += "\(name)=\(value.map { ($0 as? NSNumber)?.stringValue ?? objc($0 as AnyObject) } ?? "nil") "
    }
    free(ivars)
    c = class_getSuperclass(k)
  }
  return s + ")"
}

func effects() {
  let v = VariableColorSymbolEffect.variableColor
  let w = WiggleSymbolEffect.wiggle
  let r = ReplaceSymbolEffect.replace
  let all: [(String, any SymbolEffect)] = [
    ("pulse", PulseSymbolEffect.pulse), ("pulse by layer", PulseSymbolEffect.pulse.byLayer),
    ("bounce", BounceSymbolEffect.bounce), ("bounce up by layer", BounceSymbolEffect.bounce.up.byLayer),
    ("bounce down whole", BounceSymbolEffect.bounce.down.wholeSymbol),
    ("variable colour", v), ("variable colour 2", v.reversing.iterative.hideInactiveLayers),
    ("variable colour 3", v.nonReversing.cumulative.dimInactiveLayers),
    ("scale", ScaleSymbolEffect.scale), ("scale up", ScaleSymbolEffect.scale.up),
    ("scale down by layer", ScaleSymbolEffect.scale.down.byLayer),
    ("appear", AppearSymbolEffect.appear), ("appear up", AppearSymbolEffect.appear.up),
    ("disappear", DisappearSymbolEffect.disappear), ("disappear down whole", DisappearSymbolEffect.disappear.down.wholeSymbol),
    ("replace", r), ("replace down up", ReplaceSymbolEffect.downUp), ("replace up up by layer", ReplaceSymbolEffect.upUp.byLayer),
    ("replace off up whole", ReplaceSymbolEffect.offUp.wholeSymbol), ("magic", r.magic(fallback: .upUp.byLayer)),
    ("automatic", AutomaticSymbolEffect.automatic),
    ("wiggle", w), ("wiggle clockwise", w.clockwise), ("wiggle counter", w.counterClockwise), ("wiggle left", w.left),
    ("wiggle right", w.right), ("wiggle up", w.up), ("wiggle down", w.down), ("wiggle forward", w.forward),
    ("wiggle backward by layer", w.backward.byLayer), ("wiggle 45", w.custom(angle: 45).wholeSymbol),
    ("wiggle -725", w.custom(angle: -725)), ("wiggle -90", w.custom(angle: -90)),
    ("rotate", RotateSymbolEffect.rotate), ("rotate clockwise", RotateSymbolEffect.rotate.clockwise),
    ("rotate counter by layer", RotateSymbolEffect.rotate.counterClockwise.byLayer),
    ("breathe", BreatheSymbolEffect.breathe), ("breathe pulse", BreatheSymbolEffect.breathe.pulse),
    ("breathe plain whole", BreatheSymbolEffect.breathe.plain.wholeSymbol),
    ("draw on", DrawOnSymbolEffect.drawOn), ("draw on by layer", DrawOnSymbolEffect.drawOn.byLayer),
    ("draw on individually", DrawOnSymbolEffect.drawOn.individually), ("draw on whole", DrawOnSymbolEffect.drawOn.wholeSymbol),
    ("draw off", DrawOffSymbolEffect.drawOff), ("draw off reversed", DrawOffSymbolEffect.drawOff.reversed),
    ("draw off not reversed", DrawOffSymbolEffect.drawOff.nonReversed.individually),
  ]

  for (name, effect) in all { effect.report(name) }
  print("equal:", PulseSymbolEffect.pulse == PulseSymbolEffect.pulse.wholeSymbol, BounceSymbolEffect.bounce == BounceSymbolEffect.bounce.up,
    w.right == w.custom(angle: 0), w.right == w.custom(angle: 360))
}

func options() {
  typealias O = SymbolEffectOptions
  let odd: O = .repeat(.periodic(4, delay: 2))
  let all: [(String, O)] = [
    ("default", .default), ("speed", .speed(2)), ("negative speed", .speed(-3)), ("endless speed", .speed(.infinity)),
    ("repeating", .repeating), ("not repeating", .nonRepeating), ("three times", .repeat(3)), ("nil times", .repeat(nil as Int?)),
    ("no times", .repeat(0)), ("-1 times", .repeat(-1)), ("periodic", .repeat(.periodic)), ("periodic 4", odd),
    ("negative delay", .repeat(.periodic(delay: -1))), ("continuous", .repeat(.continuous)), ("periodic 0", .repeat(.periodic(0))),
    ("speed, count, continuous", .speed(2).repeat(3).repeat(.continuous)), ("then not repeating", odd.nonRepeating),
    ("then repeating", odd.repeating), ("then periodic", odd.repeat(.periodic)),
    ("continuous, repeating", .repeat(.continuous).repeating), ("continuous, 5", .repeat(.continuous).repeat(5)),
  ]
  for (name, o) in all {
    show(name, o)
    print("  as an object:", objc(o.objc_()), "back:", O.from(o.objc_()), O.from(o.objc_()) == o)
  }
  for b: O.RepeatBehavior in [.periodic, .periodic(3, delay: 2), .continuous, .periodic(delay: 1), .periodic(-4)] { show("behaviour", b) }

  let three = __NSSymbolEffectOptions(repeatCount: 3)
  for o in [
    three, three.withNonRepeating(), three.withRepeating(), .init(repeatCount: 0), .init(repeatCount: -2).withSpeed(-1), .init(),
  ] { print("from an object:", objc(o), O.from(o)) }
}

@main struct Test {
  static func main() {
    print(String(cString: class_getImageName(NSClassFromString("NSSymbolEffect")!)!))
    effects()
    options()
    print("sizes:", MemoryLayout<PulseSymbolEffect>.size, MemoryLayout<WiggleSymbolEffect>.size, MemoryLayout<SymbolEffectOptions>.size,
      MemoryLayout<SymbolEffectConfiguration>.size, MemoryLayout<SymbolEffectOptions.RepeatBehavior>.size,
      MemoryLayout<ReplaceSymbolEffect.MagicReplace>.size, MemoryLayout<AutomaticSymbolEffect>.size)
  }
}
