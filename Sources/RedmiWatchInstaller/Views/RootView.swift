import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            switch model.screen {
            case .welcome: WelcomeView()
            case .signIn: SignInView()
            case .sync: SyncView()
            case .main: MainView()
            }
        }
        .foregroundStyle(Theme.text)
        .sheet(isPresented: $model.choosing) { WatchPickerView() }
        .alert(model.message ?? "", isPresented: Binding(
            get: { model.message != nil && !model.choosing },
            set: { if !$0 { model.message = nil } }
        )) { Button("OK", role: .cancel) {} }
    }
}
