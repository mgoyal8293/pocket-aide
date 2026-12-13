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
                            MessageRow(message: message)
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

    var body: some View {
        switch message.role {
        case .owner:
            HStack {
                Spacer(minLength: 48)
                bubble(foreground: .white, background: .accentColor)
            }
        case .aide:
            HStack {
                bubble(foreground: .primary, background: Color(.secondarySystemBackground))
                Spacer(minLength: 48)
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
