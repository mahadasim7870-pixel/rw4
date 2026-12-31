import SwiftUI

struct SyncView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showLog = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 8)
            ZStack {
                Circle().stroke(Color(hex: 0xD6E8FB), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: CGFloat(model.step.rawValue) / 3 + (model.step == .done ? 0 : 0.12))
                    .stroke(model.syncError == nil ? Theme.accent : .orange,
                            style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut, value: model.step)
                WatchArt(height: 120)
            }
            .frame(width: 210, height: 210)

            Text(model.syncError != nil ? "Couldn't connect" : model.step == .done ? "All synced" : "Syncing")
                .screenTitle()
            Text(model.syncError ?? "Keep your watch close to your iPhone or iPad.")
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.secondary)

            VStack(spacing: 14) {
                row("Found watch", .finding)
                row("Secure pairing", .pairing)
                row("Syncing time and info", .syncing)
            }
            .card()

            Spacer(minLength: 8)

            if model.syncError != nil {
                Button("Try again") { model.connect() }.buttonStyle(PrimaryButtonStyle())
                HStack(spacing: 24) {
                    Button("Connection log") { showLog = true }
                    Button("Choose another watch") { model.cancelSync() }
                }
                Text("Close Mi Fitness, wake the watch and keep Bluetooth on.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
            } else {
                Button("Continue") { model.finishSync() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.step != .done)
                    .accessibilityIdentifier("continue")
                Button("Cancel") { model.cancelSync() }
                    .opacity(model.step == .done ? 0 : 1)
            }
        }
        .padding(24)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .sheet(isPresented: $showLog) { LogView() }
    }

    private func row(_ title: String, _ step: AppModel.SyncStep) -> some View {
        HStack {
            Text(title)
            Spacer()
            if model.step > step {
                Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
            } else if model.step == step {
                Text(model.syncError == nil ? "Working…" : "Stopped").foregroundStyle(Theme.secondary)
            } else {
                Text("Waiting").foregroundStyle(Theme.secondary)
            }
        }
        .font(.subheadline)
    }
}
