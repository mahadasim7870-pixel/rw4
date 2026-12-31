import SwiftUI

struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if width == .regular {
            HStack(spacing: 0) {
                sidebar.frame(width: 260).background(.white)
                Divider()
                content
            }
            .background(Theme.background.ignoresSafeArea())
        } else {
            content
                .safeAreaInset(edge: .bottom) {
                    HStack(spacing: 4) {
                        tabButton(.watch, "Watch", "applewatch")
                        tabButton(.install, "Install", "square.and.arrow.down")
                    }
                    .padding(6)
                    .background(.white, in: Capsule())
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                    .padding(.bottom, 4)
                }
                .background(Theme.background.ignoresSafeArea())
        }
    }

    private var content: some View {
        Group {
            if model.tab == .watch { HomeView() } else { InstallView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("My watch").font(.title2.bold()).padding(.bottom, 12)
            sidebarButton(.watch, "Watch", "applewatch")
            sidebarButton(.install, "Install", "square.and.arrow.down")
            Spacer()
        }
        .padding(16)
    }

    private func sidebarButton(_ tab: AppModel.Tab, _ title: String, _ icon: String) -> some View {
        Button { model.tab = tab } label: {
            Label(title, systemImage: icon)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(model.tab == tab ? Theme.tint : .clear, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(model.tab == tab ? Theme.accentDeep : Theme.text)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tab.\(title)")
    }

    private func tabButton(_ tab: AppModel.Tab, _ title: String, _ icon: String) -> some View {
        Button { model.tab = tab } label: {
            VStack(spacing: 2) {
                Image(systemName: icon)
                Text(title).font(.caption.weight(.semibold))
            }
            .frame(width: 100, height: 48)
            .background(model.tab == tab ? Theme.tint : .clear, in: Capsule())
            .foregroundStyle(model.tab == tab ? Theme.accentDeep : Theme.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tab.\(title)")
    }
}
