import Contacts
import ContactsUI
import SwiftUI

/// The contact Edit was tapped for.
struct ContactEditTarget: Identifiable, Equatable {
    let id: String
}

/// The system contact card for one contact, with its own Edit button, shown in a sheet.
struct ContactEditor: UIViewControllerRepresentable {
    let contactID: String
    let onDone: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let store = CNContactStore()
        let root: UIViewController
        if let contact = try? store.unifiedContact(
            withIdentifier: contactID, keysToFetch: [CNContactViewController.descriptorForRequiredKeys()]) {
            let card = CNContactViewController(for: contact)
            card.contactStore = store
            card.allowsEditing = true
            card.allowsActions = true
            root = card
        } else {
            root = UIHostingController(rootView:
                Text("This contact can't be opened here. It may have been deleted; the Contacts app has the rest.")
                    .padding())
        }
        let done = onDone
        root.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { _ in done() })
        return UINavigationController(rootViewController: root)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}
