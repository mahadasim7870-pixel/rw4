import SwiftUI

struct SignInView: View {
    @EnvironmentObject private var model: AppModel
    @State private var otherWays = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                model.cancelSignIn()
                model.screen = .welcome
            } label: {
                Label("Back", systemImage: "chevron.left")
            }
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Sign in with your Mi Account").screenTitle()
                    Text("This finds the watches linked to your account.").foregroundStyle(Theme.secondary)
                    VStack(alignment: .leading, spacing: 16) {
                        note("lock.shield", "Your password stays with Xiaomi",
                             "You type it on Xiaomi's own sign-in page, not in this app.")
                        Divider()
                        note("key", "Your pairing key stays on this device", "Stored in the iOS Keychain.")
                    }
                    .card()
                    if model.watch != nil {
                        Button("Use the saved watch") { model.screen = .sync; model.connect() }
                    }
                }
            }

            VStack(spacing: 12) {
                if model.signInState == .idle {
                    Button("Continue to Xiaomi sign-in") { model.signIn() }
                        .buttonStyle(PrimaryButtonStyle())
                        .accessibilityIdentifier("signIn")
                } else {
                    ProgressView(model.signInState == .opening ? "Opening Xiaomi…" : "Waiting for your sign-in…")
                    Button("Open the sign-in page again") { model.signIn() }
                    Button("Cancel", role: .cancel) { model.cancelSignIn() }
                }
                Button("Other ways to add your watch") { otherWays = true }.font(.subheadline)
                Text("Independent app. Not affiliated with Xiaomi.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(24)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .sheet(item: $model.signInPage) { SafariPage(url: $0.url).ignoresSafeArea() }
        .sheet(isPresented: $otherWays) { KeyEntryView() }
    }

    private func note(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }
    }
}
