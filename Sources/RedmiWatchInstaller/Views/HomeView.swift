import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showLog = false
    @State private var confirmForget = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    Text(model.connected ? "You're ready to go" : "Your watch").screenTitle()
                    Spacer()
                    Menu {
                        Button("Sync again", systemImage: "arrow.clockwise") { model.connect() }
                        Button("Connection log", systemImage: "doc.text") { showLog = true }
                        Button("Forget this watch", systemImage: "trash", role: .destructive) { confirmForget = true }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title2)
                    }
                    .accessibilityLabel("More")
                }
                Text(model.connected ? "Your watch is connected and synced."
                     : model.step < .done && model.syncError == nil ? "Connecting…" : "Not connected.")
                    .foregroundStyle(Theme.secondary)

                HStack(spacing: 16) {
                    WatchArt(height: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.watch?.name ?? "Watch").font(.title3.bold())
                        Label(model.connected ? "Connected" : "Disconnected", systemImage: "circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(model.connected ? Theme.success : Theme.secondary)
                        if let firmware = model.info?.firmware, !firmware.isEmpty {
                            Text("Firmware \(firmware)").font(.footnote).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                .card()

                HStack(spacing: 12) {
                    tile("Battery", model.battery.map { "\($0)%" } ?? "–")
                    tile("Free space", model.storage.map {
                        ByteCountFormatter.string(fromByteCount: Int64(clamping: $0.free), countStyle: .file)
                    } ?? "–")
                }

                if model.connected {
                    Button("Install an app") { model.tab = .install }
                        .buttonStyle(PrimaryButtonStyle())
                        .accessibilityIdentifier("installAnApp")
                } else {
                    Button("Connect") { model.connect() }.buttonStyle(PrimaryButtonStyle())
                }
            }
            .padding(24)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await model.refresh() }
        .sheet(isPresented: $showLog) { LogView() }
        .confirmationDialog("Forget this watch?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { model.forget() }
        }
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(Theme.secondary)
            Text(value).font(.title.bold())
        }
        .card()
    }
}
