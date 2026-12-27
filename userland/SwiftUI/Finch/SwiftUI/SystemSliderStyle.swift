// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The default slider style, as Apple's on macOS: an AppKit slider, its label on the leading
// side, and the minimum and maximum value labels at its ends when the slider has them.
// Upstream's draws nothing yet; this replaces it.

import SwiftUICore

/// The slider itself. (A view, as a style's environment isn't read.)
private struct SliderTrack: View {
    var configuration: Slider<SliderStyleLabel, SliderStyleValueLabel>
    @Environment(\._finchSliderThumb) private var thumb

    var body: some View {
        let extras = configuration._finchExtras
        if thumb == .hidden {
            _FinchThumblessSlider(value: configuration.$value, neutral: extras?.neutral ?? 0, onEditingChanged: configuration.onEditingChanged)
        } else {
            // (a slider that draws its own ticks shows none for its steps)
            _FinchSlider(value: configuration.$value, discreteValueCount: extras == nil ? configuration.discreteValueCount : 0,
                         onEditingChanged: configuration.onEditingChanged)
        }
    }
}

private struct SystemSliderStyle: SliderStyle {
    func body(configuration: Slider<SliderStyleLabel, SliderStyleValueLabel>) -> some View {
        _FinchLabeled(configuration.label) {
            HStack(spacing: 6) {
                if configuration.hasCustomMinMaxValueLabels {
                    configuration._minimumValueLabel
                }
                if let extras = configuration._finchExtras, extras.hasTicks {
                    // the marks begin under the track, inside the slider's own height
                    SliderTrack(configuration: configuration)
                        .padding(.bottom, extras.ticks.contains { $0.label != nil } ? 15 : 2)
                        .overlay(alignment: .top) { _FinchSliderTicks(ticks: extras.ticks).padding(.top, 14) }
                } else {
                    SliderTrack(configuration: configuration)
                }
                if configuration.hasCustomMinMaxValueLabels {
                    configuration._maximumValueLabel
                }
            }
        }
    }
}

extension AnySliderStyle {
    static let `default` = AnySliderStyle(style: SystemSliderStyle())
}
