import SwiftUI

struct WatchPickerView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selected: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Which watch?").font(.title.bold())
            Text("Linked to your Mi Account").foregroundStyle(Theme.secondary)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(model.choices) { watch in
                        Button { selected = watch.id } label: { row(watch) }
                            .buttonStyle(.plain)
                    }
                }
            }
            Button("Connect") {
                if let watch = model.choices.first(where: { $0.id == current }) { model.choose(watch) }
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("connect")
        }
        .padding(24)
        .foregroundStyle(Theme.text)
        .presentationDetents([.medium, .large])
    }

    /// Preselects the Redmi Watch 4 if it is there.
    private var current: String? {
        selected ?? model.choices.first { $0.name.localizedCaseInsensitiveContains("watch 4") }?.id
            ?? model.choices.first?.id
    }

    private func row(_ watch: AccountWatch) -> some View {
        HStack(spacing: 12) {
            WatchArt(height: 48)
            VStack(alignment: .leading) {
                Text(watch.name).font(.headline)
                if !watch.model.isEmpty { Text(watch.model).font(.footnote).foregroundStyle(Theme.secondary) }
            }
            Spacer()
            Image(systemName: current == watch.id ? "largecircle.fill.circle" : "circle")
                .font(.title2)
                .foregroundStyle(current == watch.id ? Theme.accent : Theme.secondary)
        }
        .padding(12)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityAddTraits(current == watch.id ? .isSelected : [])
    }
}
