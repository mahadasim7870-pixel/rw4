import SwiftUI
import UniformTypeIdentifiers

/// For when account sign-in does not work: type the key, or read it from a copy of Mi Fitness's files.
struct KeyEntryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var name = "Redmi Watch 4"
    @State private var importing = false
    @State private var found: [FoundKey] = []
    @State private var summary = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Pairing key") {
                    TextField("Watch name", text: $name)
                    SecureField("32-character key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect") {
                        dismiss()
                        model.useKey(key, name: name)
                    }
                    .disabled(PairingKey.normalize(key) == nil)
                }
                Section {
                    Button("Choose the Mi Fitness folder") { importing = true }
                    ForEach(found) { item in
                        Button(item.label.isEmpty ? "Key from \(item.field)" : "\(item.label) (\(item.field))") {
                            key = item.key
                        }
                    }
                } footer: {
                    Text(summary.isEmpty
                         ? "Folder: On My iPhone › Mi Fitness › MHWCahe › your account › VirtualDevice_registerList"
                         : summary)
                }
            }
            .navigationTitle("Add your watch")
            .toolbar { Button("Close") { dismiss() } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
                do {
                    let scan = try MiFitnessImport.scan(folder: try result.get())
                    found = scan.keys
                    summary = scan.summary
                } catch {
                    summary = error.localizedDescription
                }
            }
        }
    }
}
