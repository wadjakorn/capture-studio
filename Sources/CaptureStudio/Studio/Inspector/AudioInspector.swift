import SwiftUI

/// Audio volume inspector — system audio and microphone levels.
struct AudioInspector: View {
    @ObservedObject var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !model.hasSystemAudioTrack && !model.hasMicTrack {
                inspectorHeading("Audio", "speaker.wave.2")
                inspectorEmptyState("This recording has no audio tracks.")
            } else {
                if model.hasSystemAudioTrack {
                    VStack(alignment: .leading, spacing: 8) {
                        inspectorHeading("System audio", "speaker.wave.2")
                        volumeSlider(systemImage: "speaker.wave.2",
                                     help: "System audio volume",
                                     value: Binding(get: { model.systemVolume },
                                                    set: { model.setSystemVolume($0) }),
                                     showPercent: true, fill: true, model: model)
                    }
                }

                if model.hasSystemAudioTrack && model.hasMicTrack {
                    Divider()
                }

                if model.hasMicTrack {
                    VStack(alignment: .leading, spacing: 8) {
                        inspectorHeading("Microphone", "mic")
                        volumeSlider(systemImage: "mic",
                                     help: "Microphone volume (up to 300% to boost quiet voice)",
                                     value: Binding(get: { model.micVolume },
                                                    set: { model.setMicVolume($0) }),
                                     range: 0...3, showPercent: true, fill: true, model: model)
                        inspectorNote("Boost up to 300% for quiet voice.")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
