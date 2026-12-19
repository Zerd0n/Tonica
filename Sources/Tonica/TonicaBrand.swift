import AppKit
import SwiftUI

enum TonicaAppearance: String {
    case system, light, dark

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct TonicaLogo: View {
    static let tagline = "Convert. Customize. Sync."

    @Environment(\.colorScheme) private var colorScheme
    var includesTagline = false

    var body: some View {
        let dark = colorScheme == .dark
        let name = includesTagline ? (dark ? "logo-tagline-dark" : "logo-tagline") : (dark ? "logo-dark" : "logo-primary")
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        if let url = bundle.url(forResource: name, withExtension: "svg", subdirectory: "Brand"),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .accessibilityLabel(includesTagline ? "Tonica. \(Self.tagline)" : "Tonica")
        } else {
            VStack(spacing: 4) {
                Text("Tonica").font(.headline)
                if includesTagline { Text(Self.tagline) }
            }
        }
    }
}

struct TonicaAboutView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            TonicaLogo(includesTagline: true)
                .frame(width: 272, height: 90)
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text(tr("Версия \(version)", "Version \(version)"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(28)
        .background(Color(white: Double(colorScheme == .dark ? 16 : 245) / 255))
    }
}

struct TonicaAboutCommand: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(tr("О программе Tonica", "About Tonica")) {
                openWindow(id: "about")
            }
        }
    }
}
