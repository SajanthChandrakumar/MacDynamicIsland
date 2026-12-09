// Run from the repository root:
// xcrun swiftc -swift-version 5 boringNotch/components/Music/MusicVisualizer.swift boringNotchTests/AnimationLifecycleChecks.swift -o /tmp/animation-checks && /tmp/animation-checks
import AppKit
import SwiftUI

@main
struct AnimationLifecycleChecks {
    @MainActor
    static func main() {
        let spectrum = AudioSpectrum(frame: .zero)
        spectrum.setPlaying(true)
        checkAnimation(spectrum, expected: true, message: "Playing starts the spectrum")

        AudioSpectrumView.dismantleNSView(spectrum, coordinator: ())
        checkAnimation(spectrum, expected: false, message: "Removing the view stops animation and its timer")

        spectrum.setPlaying(true)
        checkAnimation(spectrum, expected: true, message: "The spectrum can restart")
        spectrum.setPlaying(false)
        checkAnimation(spectrum, expected: false, message: "Pausing stops the spectrum")
        print("PASS: 4 animation lifecycle checks")
    }

    @MainActor
    private static func checkAnimation(_ spectrum: AudioSpectrum, expected: Bool, message: String) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let animating = spectrum.layer?.sublayers?.contains {
            !($0.animationKeys() ?? []).isEmpty
        } ?? false
        guard animating == expected else {
            print("FAIL: \(message)")
            exit(1)
        }
    }
}
