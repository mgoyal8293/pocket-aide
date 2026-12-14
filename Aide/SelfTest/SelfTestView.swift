import SwiftUI

/// The self-test screen, opened from the top bar. It runs its checks when it opens and says
/// plainly what passed.
struct SelfTestView: View {
    @State var runner: SelfTestRunner
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    summary
                }
                Section("Checks") {
                    ForEach(runner.checks) { check in
                        CheckRow(check: check)
                    }
                    if runner.isRunning {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Running...")
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                Section {
                    if let result = runner.conversationResult {
                        CheckRow(check: result)
                    }
                    if let progress = runner.conversationProgress {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(progress)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    Button(runner.conversationResult == nil ? "Run conversation check" : "Run conversation check again") {
                        Task { await runner.runConversationCheck() }
                    }
                    .disabled(runner.conversationRunning)
                } header: {
                    Text("Conversation check")
                } footer: {
                    Text("Replays the conversation scenarios that need the model through this phone's on-device model, against test data only. It takes a few minutes.")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Self-test")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Run again") {
                        Task { await runner.run() }
                    }
                    .disabled(runner.isRunning)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
        .task {
            await runner.run()
        }
    }

    @ViewBuilder
    private var summary: some View {
        if runner.isRunning && runner.checks.isEmpty {
            Text("Checking this build on the phone...")
                .foregroundStyle(Theme.textPrimary)
        } else if runner.allPassed {
            Label("Everything that can be checked here passed.", systemImage: "checkmark.seal.fill")
                .foregroundStyle(Theme.textPrimary)
        } else {
            Label("Something failed - see the lines marked Failed.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.error)
        }
    }
}

private struct CheckRow: View {
    let check: SelfTestCheck

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(check.name)
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(word)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(check.result == .failed ? Theme.error : Theme.textSecondary)
            }
            Text(check.detail)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var word: String {
        switch check.result {
        case .passed: return "Passed"
        case .failed: return "Failed"
        case .info: return "Info"
        }
    }
}
