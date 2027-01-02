import ReplayKit
import SwiftUI

/// Starts sharing the whole screen.
struct ScreenShareCard: View {
    var body: some View {
        #if canImport(ScreenCaptureKit)
        if #available(iOS 27.0, *), ScreenCapture.isAvailable {
            CardWithFullResolution()
        } else {
            BroadcastCard()
        }
        #else
        BroadcastCard()
        #endif
    }
}

#if canImport(ScreenCaptureKit)
@available(iOS 27.0, *)
private struct CardWithFullResolution: View {
    @StateObject private var capture = ScreenCapture()

    var body: some View {
        if capture.isSharing {
            Card(text: "Your screen is being shared at full resolution.") {
                Button(action: capture.stop) {
                    Image(systemName: "stop.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                        .frame(width: 52, height: 52)
                }
                .accessibilityLabel("Stop sharing")
            }
        } else {
            VStack(spacing: 6) {
                BroadcastCard()
                Button("Try full resolution (experimental)", action: capture.askToStart)
                    .font(.footnote)
                if let problem = capture.problem {
                    Text("Full resolution stopped: \(problem) Use the round button instead.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }
}
#endif

/// Uses the broadcast extension. iOS only lets its own button start that.
private struct BroadcastCard: View {
    var body: some View {
        Card(text: "Open the screen window in AnyCam on your PC, then tap the button. The sheet also has the microphone switch.") {
            BroadcastButton()
                .accessibilityLabel("Share the screen")
        }
    }
}

private struct Card<Control: View>: View {
    let text: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Share the screen over USB")
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            control
                .frame(width: 52, height: 52)
                .background(Color.white.opacity(0.1), in: Circle())
        }
        .padding()
        .frame(maxWidth: 520)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct BroadcastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 52, height: 52))
        picker.showsMicrophoneButton = true
        picker.preferredExtension = Self.extensionID
        return picker
    }

    func updateUIView(_ picker: RPSystemBroadcastPickerView, context: Context) {}

    /// Read from the installed app, because sideloading tools change the identifier.
    private static let extensionID: String? = {
        guard let folder = Bundle.main.builtInPlugInsURL else { return nil }
        return Bundle(url: folder.appendingPathComponent("AnyCamScreen.appex"))?.bundleIdentifier
    }()
}
