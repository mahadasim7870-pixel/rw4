import SafariServices
import SwiftUI

/// Xiaomi's sign-in page in Safari's own view: the app cannot read what is typed into it.
struct SafariPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

struct SignInPage: Identifiable {
    let url: URL
    var id: URL { url }
}
