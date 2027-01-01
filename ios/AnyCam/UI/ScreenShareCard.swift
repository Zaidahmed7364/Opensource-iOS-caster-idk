import ReplayKit
import SwiftUI

/// Starts sharing the whole screen. iOS only lets its own button do that.
struct ScreenShareCard: View {
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Share the screen over USB")
                Text("Open the screen window in AnyCam on your PC, then tap the button. The sheet also has the microphone switch.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            BroadcastButton()
                .frame(width: 52, height: 52)
                .background(Color.white.opacity(0.1), in: Circle())
                .accessibilityLabel("Share the screen")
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
