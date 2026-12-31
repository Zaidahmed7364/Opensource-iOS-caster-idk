import SwiftUI

struct ContentView: View {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            if model.permission == .denied {
                permissionHelp
            } else {
                CameraPreview(session: model.camera.session, onReady: model.previewReady)
                    .ignoresSafeArea()
                    .accessibilityLabel("Camera preview")
                panel
            }
        }
        .preferredColorScheme(.dark)
        .task {
            await model.askForCamera()
            // Wi-Fi and Personal Hotspot can change at any time.
            while !Task.isCancelled {
                model.refreshAddresses()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.becameActive()
            case .background: model.enteredBackground()
            default: break
            }
        }
    }

    private var permissionHelp: some View {
        VStack(spacing: 16) {
            Text("OpenCaster needs the camera").font(.headline)
            Text("Turn on Camera for OpenCaster in Settings.")
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxHeight: .infinity)
    }

    private var panel: some View {
        VStack(spacing: 12) {
            if let problem = model.cameraProblem {
                Text(problem).foregroundStyle(.yellow)
            }
            connection
            HStack(spacing: 16) {
                Button(action: model.switchCamera) {
                    Image(systemName: "arrow.triangle.2.circlepath.camera").font(.title2)
                }
                .accessibilityLabel(
                    model.position == .back ? "Switch to front camera" : "Switch to back camera")

                Button(action: model.toggleStreaming) {
                    Text(model.isStreaming ? "Stop" : "Start streaming")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(model.isStreaming ? .red : .blue)
                .controlSize(.large)
                .disabled(model.permission != .granted)

                Picker("Resolution", selection: $model.resolution) {
                    ForEach(Camera.Resolution.allCases) { Text($0.rawValue).tag($0) }
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: 520)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding()
    }

    @ViewBuilder private var connection: some View {
        switch model.serverState {
        case .stopped:
            Text("Not streaming. Nobody can see your camera.")
        case .starting:
            ProgressView()
        case .failed(let reason):
            Text("Could not start streaming: \(reason)").foregroundStyle(.yellow)
        case .running:
            if let link = model.links.first {
                Text("On a computer on the same Wi-Fi, open").font(.footnote)
                Text(link).font(.title3.monospaced().bold()).textSelection(.enabled)
                    .minimumScaleFactor(0.6).lineLimit(1)
                HStack {
                    Text("Access code")
                    Text(model.accessCode).font(.title3.monospaced().bold())
                        .accessibilityLabel(model.accessCode.map(String.init).joined(separator: " "))
                    Button("New code", action: model.makeNewCode).font(.footnote)
                }
                ForEach(model.links.dropFirst(), id: \.self) { other in
                    Text("or \(other)").font(.footnote.monospaced())
                }
                Text(model.viewers == 0
                    ? "Waiting for a viewer"
                    : "Viewers connected: \(model.viewers)")
                    .font(.footnote)
            } else {
                Text("Connect this phone to Wi-Fi, or turn on Personal Hotspot.")
            }
        }
    }
}
