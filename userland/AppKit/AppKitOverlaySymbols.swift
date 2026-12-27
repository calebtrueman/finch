// SPDX-License-Identifier: MIT OR Apache-2.0
// Finch: NSImageView's symbol effects in Swift, over the Objective-C methods
// (NSImageViewSymbolEffects.m). Symbols turns its Swift effects and options into the
// Objective-C objects through two entry points it keeps private, as Apple's does.

@_exported import AppKit
import Foundation
import Symbols

@available(macOS 14.0, *)
extension SymbolEffect {
  @_silgen_name("$s7Symbols12SymbolEffectPAAE04objcC0So08NSSymbolC0CSgvg")
  fileprivate func finchObjCEffect() -> __NSSymbolEffect?
  @_silgen_name("$s7Symbols12SymbolEffectPAAE14objcTransitionSo015NSSymbolContentE0CSgvg")
  fileprivate func finchObjCTransition() -> __NSSymbolContentTransition?
}

@available(macOS 14.0, *)
extension SymbolEffectOptions {
  @_silgen_name("$s7Symbols19SymbolEffectOptionsV18objcRepresentationSo08NSSymbolcD0Cvg")
  fileprivate func finchObjCOptions() -> __NSSymbolEffectOptions
}

@available(macOS 14.0, *)
extension NSImageView {
  @MainActor private func add(_ effect: some SymbolEffect, _ options: SymbolEffectOptions, _ animated: Bool) {
    guard let effect = effect.finchObjCEffect() else { return }
    __add(effect, options: options.finchObjCOptions(), animated: animated)
  }

  /// (Apple's doesn't pass `animated` on: the method is always told yes.)
  @MainActor private func remove(_ effect: some SymbolEffect, _ options: SymbolEffectOptions, _ animated: Bool) {
    guard let effect = effect.finchObjCEffect() else { return }
    __removeSymbolEffect(ofType: effect, options: options.finchObjCOptions())
  }

  @MainActor @preconcurrency public func addSymbolEffect(
    _ effect: some SymbolEffect & DiscreteSymbolEffect, options: SymbolEffectOptions = .default, animated: Bool = true
  ) { add(effect, options, animated) }

  @MainActor @preconcurrency public func addSymbolEffect(
    _ effect: some SymbolEffect & IndefiniteSymbolEffect, options: SymbolEffectOptions = .default, animated: Bool = true
  ) { add(effect, options, animated) }

  @MainActor @preconcurrency public func addSymbolEffect(
    _ effect: some SymbolEffect & IndefiniteSymbolEffect & DiscreteSymbolEffect, options: SymbolEffectOptions = .default, animated: Bool = true
  ) { add(effect, options, animated) }

  @MainActor @preconcurrency public func removeSymbolEffect(
    ofType effect: some SymbolEffect & DiscreteSymbolEffect, options: SymbolEffectOptions = .default, animated: Bool = true
  ) { remove(effect, options, animated) }

  @MainActor @preconcurrency public func removeSymbolEffect(
    ofType effect: some SymbolEffect & IndefiniteSymbolEffect, options: SymbolEffectOptions = .default, animated: Bool = true
  ) { remove(effect, options, animated) }

  @MainActor @preconcurrency public func removeSymbolEffect(
    ofType effect: some SymbolEffect & IndefiniteSymbolEffect & DiscreteSymbolEffect, options: SymbolEffectOptions = .default, animated: Bool = true
  ) { remove(effect, options, animated) }

  @MainActor @preconcurrency public func removeAllSymbolEffects(options: SymbolEffectOptions = .default, animated: Bool = true) {
    __removeAllSymbolEffects(with: options.finchObjCOptions(), animated: animated)
  }

  @MainActor @preconcurrency public func setSymbolImage(
    _ image: NSImage, contentTransition: some SymbolEffect & ContentTransitionSymbolEffect, options: SymbolEffectOptions = .default
  ) {
    guard let transition = contentTransition.finchObjCTransition() else {
      self.image = image
      return
    }
    __setSymbolImage(image, with: transition, options: options.finchObjCOptions())
  }
}
