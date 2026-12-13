import SwiftUI

/// The app's single screen: messages above, one text field and a send button below.
struct ChatView: View {
    @Bindable var model: ChatViewModel
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var fieldFocused: Bool

    private static let typingID = "typing"

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.messages) { message in
                            MessageRow(message: message, canAnswer: !model.isResponding) { yes in
                                Task { await model.answer(messageID: message.id, yes: yes) }
                            }
                            .id(message.id)
                        }
                        if model.isResponding {
                            HStack {
                                ProgressView()
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(Color(.secondarySystemBackground),
                                                in: RoundedRectangle(cornerRadius: 18))
                                Spacer()
                            }
                            .id(Self.typingID)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.messages.count) {
                    scrollToEnd(proxy)
                }
                .onChange(of: model.isResponding) {
                    scrollToEnd(proxy)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let notice = model.availabilityNotice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.yellow.opacity(0.25))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                inputBar
            }
            .navigationTitle("Aide")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            model.refreshAvailability()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshAvailability()
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField("Message", text: $model.draft)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .submitLabel(.send)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
            }
            .disabled(!model.canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        guard model.canSend else { return }
        Task { await model.send() }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if model.isResponding {
                proxy.scrollTo(Self.typingID, anchor: .bottom)
            } else if let last = model.messages.last {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let canAnswer: Bool
    let onAnswer: (Bool) -> Void

    var body: some View {
        switch message.role {
        case .owner:
            HStack {
                Spacer(minLength: 48)
                bubble(foreground: .white, background: .accentColor)
            }
        case .aide:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    bubble(foreground: .primary, background: Color(.secondarySystemBackground))
                    Spacer(minLength: 48)
                }
                if let confirmation = message.confirmation {
                    ConfirmationButtons(state: confirmation.state, enabled: canAnswer, onAnswer: onAnswer)
                }
            }
        case .notice:
            Text(message.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
    }

    private func bubble(foreground: Color, background: Color) -> some View {
        Text(message.text)
            .foregroundStyle(foreground)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(background, in: RoundedRectangle(cornerRadius: 18))
    }
}

/// Yes and Cancel under a reply that asks before deleting or moving a reminder. Once answered,
/// the buttons give way to what was chosen.
private struct ConfirmationButtons: View {
    let state: ChatMessage.Confirmation.State
    let enabled: Bool
    let onAnswer: (Bool) -> Void

    var body: some View {
        switch state {
        case .waiting:
            HStack(spacing: 12) {
                Button("Yes") { onAnswer(true) }
                    .buttonStyle(.borderedProminent)
                Button("Cancel", role: .cancel) { onAnswer(false) }
                    .buttonStyle(.bordered)
            }
            .disabled(!enabled)
            .padding(.leading, 4)
        case .confirmed:
            label("You chose Yes")
        case .cancelled:
            label("You chose Cancel")
        case .expired:
            label("Replaced by a newer request")
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }
}
