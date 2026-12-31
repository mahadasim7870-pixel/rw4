import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct InstallView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var width
    @State private var picking = false
    @State private var removing: WatchApp?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Install").screenTitle()
                Text("Add apps to your watch.").foregroundStyle(Theme.secondary)

                Button { picking = true } label: {
                    Label(width == .regular ? "Choose or drag in an .rpk file" : "Choose .rpk from Files",
                          systemImage: "plus")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 88)
                        .background(.white, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18)
                            .strokeBorder(Color(hex: 0x8FBCEB), style: StrokeStyle(lineWidth: 2, dash: [8])))
                }

                Text("Ready to install").font(.headline)
                if model.files.isEmpty {
                    Text("No files yet.").foregroundStyle(Theme.secondary).card()
                }
                ForEach(model.files) { file in fileRow(file) }

                Text("On your watch").font(.headline).padding(.top, 8)
                if let apps = model.apps, !apps.isEmpty {
                    ForEach(apps) { app in appRow(app) }
                } else {
                    Text(model.apps == nil ? "Connect your watch to see its apps." : "No apps yet.")
                        .foregroundStyle(Theme.secondary).card()
                }
            }
            .padding(24)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .onAppear { model.loadFiles() }
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return true
        }
        .sheet(isPresented: $picking) { CopyPicker { model.add($0) }.ignoresSafeArea() }
        .confirmationDialog("Remove \(removing?.name ?? "app") from your watch?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            if let app = removing {
                Button("Remove", role: .destructive) { model.remove(app) }
            }
        }
    }

    private func initialTile(_ name: String, icon: Data?) -> some View {
        Group {
            if let image = icon.flatMap(UIImage.init(data:)) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(name.prefix(1).uppercased())
                    .font(.title3.bold())
                    .foregroundStyle(Theme.accentDeep)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.tint)
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func fileRow(_ file: RPKFile) -> some View {
        let name = file.manifest?.name ?? file.url.deletingPathExtension().lastPathComponent
        let size = ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)
        return VStack(spacing: 10) {
            HStack(spacing: 12) {
                initialTile(name, icon: file.icon)
                VStack(alignment: .leading) {
                    Text(name).font(.headline)
                    Text(file.manifest == nil ? "Not a readable RPK"
                         : [file.manifest?.versionName, size].compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button("Install") { model.install(file) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(model.transfer != nil || !model.connected || file.manifest == nil)
                    .accessibilityIdentifier("install")
            }
            if let transfer = model.transfer, transfer.file == file.url {
                ProgressView(value: transfer.progress) {
                    Text(transfer.progress < 1 ? "Sending… keep this app open" : "Waiting for the watch…")
                        .font(.footnote)
                }
            }
        }
        .card(padding: 12)
        .contextMenu {
            Button("Delete file", systemImage: "trash", role: .destructive) { model.deleteFile(file) }
        }
    }

    private func appRow(_ app: WatchApp) -> some View {
        HStack(spacing: 12) {
            initialTile(app.name, icon: nil)
            Text(app.name).font(.headline)
            Spacer()
            if model.removing == app.package {
                ProgressView()
            } else if app.canRemove {
                Button("Remove", role: .destructive) { removing = app }
                    .disabled(!model.connected || model.transfer != nil)
            }
        }
        .card(padding: 12)
    }
}
