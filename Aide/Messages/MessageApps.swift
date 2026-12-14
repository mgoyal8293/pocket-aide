import MessageUI
import SwiftUI
import UIKit

/// Asks iOS which apps can take a message. Seeing whether WhatsApp is installed needs its
/// `whatsapp` scheme listed under LSApplicationQueriesSchemes in Info.plist.
struct SystemMessageApps: MessageApps {
    @MainActor func whatsAppInstalled() -> Bool {
        guard let url = URL(string: "whatsapp://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    @MainActor func canSendText() -> Bool {
        MFMessageComposeViewController.canSendText()
    }
}

/// Opens the wa.me link: in WhatsApp itself when it takes the link, otherwise through the page
/// that hands it on to WhatsApp.
enum MessageOpener {
    @MainActor static func open(_ url: URL) async -> Bool {
        if await UIApplication.shared.open(url, options: [.universalLinksOnly: true]) {
            return true
        }
        return await UIApplication.shared.open(url)
    }
}

/// How the message composer was closed.
enum ComposerOutcome: Equatable {
    case sent
    case cancelled
    case failed

    /// The line shown in the chat afterwards.
    func line(to name: String) -> String {
        switch self {
        case .sent: return "Sent to \(name) from Messages."
        case .cancelled: return "Not sent: the message to \(name) was cancelled."
        case .failed: return "Messages couldn't send the message to \(name)."
        }
    }
}

/// The system message composer, with the recipient and his words filled in. He taps send in it;
/// Friday never sends.
struct MessageComposer: UIViewControllerRepresentable {
    let send: MessageSend
    let onFinish: (ComposerOutcome) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let composer = MFMessageComposeViewController()
        composer.recipients = [send.number]
        composer.body = send.text
        composer.messageComposeDelegate = context.coordinator
        return composer
    }

    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onFinish: (ComposerOutcome) -> Void

        init(onFinish: @escaping (ComposerOutcome) -> Void) {
            self.onFinish = onFinish
        }

        func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                          didFinishWith result: MessageComposeResult) {
            switch result {
            case .sent: onFinish(.sent)
            case .failed: onFinish(.failed)
            default: onFinish(.cancelled)
            }
        }
    }
}
