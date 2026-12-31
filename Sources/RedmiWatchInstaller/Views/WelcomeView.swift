import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let wide = width == .regular
        VStack(spacing: 16) {
            Spacer()
            WatchArt(height: wide ? 180 : 150)
            Text("Hi").font(.system(size: wide ? 88 : 72, weight: .bold))
            Text("Let's set up your watch.").font(.title3).foregroundStyle(Theme.secondary)
            Spacer()
            HStack {
                Spacer()
                Button("Next") { model.screen = .signIn }
                    .buttonStyle(PrimaryButtonStyle())
                    .frame(width: wide ? 160 : 128)
                    .accessibilityIdentifier("next")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white)
    }
}
