import SwiftUI

/// Says when a newer build is on GitHub. iOS doesn't let a sideloaded app install it by itself.
struct UpdateNotice: View {
    @State private var newerBuild: Int?

    var body: some View {
        // A view that is always there, so that the check runs.
        VStack(spacing: 0) {
            if let newerBuild, let howTo = UpdateCheck.instructions {
                HStack {
                    Link("Build \(newerBuild) is out. How to update", destination: howTo)
                        .font(.footnote.weight(.semibold))
                    Spacer()
                    Button {
                        self.newerBuild = nil
                    } label: {
                        Image(systemName: "xmark")
                            .frame(width: 32, height: 32)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Hide")
                }
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .task { newerBuild = await UpdateCheck.newerBuild() }
    }
}

private enum UpdateCheck {
    private struct Release: Decodable {
        let build: Int
    }

    private static let repository = Bundle.main.object(forInfoDictionaryKey: "AnyCamRepository") as? String ?? ""

    static let instructions = URL(string: "https://github.com/\(repository)/blob/HEAD/docs/SETUP.md#update-the-iphone-app")

    /// The newest build if it is newer than this one. Nil as well when offline, or when this isn't a release.
    static func newerBuild() async -> Int? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "AnyCamBuild") as? String,
              let installed = Int(text), installed > 0,
              let url = URL(string: "https://github.com/\(repository)/releases/latest/download/update.json") else {
            return nil
        }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Release.self, from: data) else {
            return nil
        }
        return release.build > installed ? release.build : nil
    }
}
