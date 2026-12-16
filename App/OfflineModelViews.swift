import SwiftUI

/// Settings row: download, watch progress, or remove the on-device model.
struct OfflineModelRow: View {
    @ObservedObject private var manager = LocalModelManager.shared
    @ObservedObject private var connectivity = ConnectivityMonitor.shared
    @State private var confirmingDownload = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(LocalModelFile.displayName) · \(LocalModelFile.sizeLabel)")
                .font(.system(size: 15, weight: .semibold))
            switch manager.state {
            case .notDownloaded:
                Text(connectivity.isMetered
                     ? "Not downloaded. You're on mobile data — the download will use \(LocalModelFile.sizeLabel) of your bundle."
                     : "Not downloaded.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Download") { confirmingDownload = true }
                    .accessibilityIdentifier("offlineModelDownload")
            case .downloading(let progress):
                ProgressView(value: progress)
                Text("Downloading… \(Int(progress * 100))%")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("offlineModelProgress")
                HStack(spacing: 20) {
                    Button("Pause") { manager.pause() }
                        .accessibilityIdentifier("offlineModelPause")
                    Button("Cancel") { manager.cancel() }
                        .accessibilityIdentifier("offlineModelCancel")
                }
            case .paused(let progress):
                ProgressView(value: progress)
                Text("Paused at \(Int(progress * 100))%")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("offlineModelPausedLabel")
                HStack(spacing: 20) {
                    Button("Resume") { manager.start() }
                        .accessibilityIdentifier("offlineModelResume")
                    Button("Cancel") { manager.cancel() }
                        .accessibilityIdentifier("offlineModelCancel")
                }
            case .ready:
                Text("Ready — Ask VISION can answer offline.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("offlineModelReady")
                Button("Remove from this phone") { manager.remove() }
                    .accessibilityIdentifier("offlineModelRemove")
            case .failed(let message):
                Text(message).font(.footnote).foregroundStyle(.secondary)
                Button("Download") { confirmingDownload = true }
                    .accessibilityIdentifier("offlineModelDownload")
            }
        }
        .padding(.vertical, 4)
        .modifier(DownloadConfirmation(isPresented: $confirmingDownload, onMobileData: connectivity.isMetered) { manager.start() })
    }
}

/// One-time homepage prompt offering the offline model. The user chooses —
/// Wi-Fi or mobile data both work; on mobile data the card says so. "Not
/// now" hides it for good (Settings still has the download).
struct OfflineModelPromptCard: View {
    @ObservedObject private var manager = LocalModelManager.shared
    @ObservedObject private var connectivity = ConnectivityMonitor.shared
    @AppStorage("offline_model_prompt_dismissed") private var dismissed = false
    @State private var confirmingDownload = false

    private var shouldShow: Bool {
        if dismissed { return false }
        switch manager.state {
        case .ready: return false
        default: return true
        }
    }

    var body: some View {
        if shouldShow {
            VStack(alignment: .leading, spacing: 10) {
                Text(manager.isDownloadingOrPaused ? "Offline Ask VISION" : "Get offline Ask VISION")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                switch manager.state {
                case .downloading(let progress):
                    ProgressView(value: progress).tint(.white)
                    Text("Downloading… \(Int(progress * 100))%")
                        .font(.system(size: 13)).foregroundStyle(HomeTheme.textSecondary)
                    HStack(spacing: 20) {
                        Button("Pause") { manager.pause() }
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("offlineModelPromptPause")
                        Button("Cancel") { manager.cancel() }
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                            .frame(minHeight: 44)
                    }
                case .paused(let progress):
                    ProgressView(value: progress).tint(.white)
                    Text("Paused at \(Int(progress * 100))% — resume any time, it carries on from where it stopped.")
                        .font(.system(size: 13)).foregroundStyle(HomeTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        Button(action: { manager.start() }) {
                            Text("Resume")
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.black)
                                .padding(.horizontal, 18).frame(minHeight: 44)
                                .background(Capsule().fill(Color.white))
                        }
                        .accessibilityIdentifier("offlineModelPromptResume")
                        Button("Cancel") { manager.cancel() }
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                            .frame(minHeight: 44)
                    }
                case .failed(let message):
                    Text(message).font(.system(size: 13)).foregroundStyle(HomeTheme.textSecondary)
                    buttons
                default:
                    Text(connectivity.isMetered
                         ? "Ask questions without using internet connectivity. The \(LocalModelFile.sizeLabel) download will use your mobile data."
                         : "Ask questions without using internet connectivity. One-time \(LocalModelFile.sizeLabel) download, kept on your phone.")
                        .font(.system(size: 13)).foregroundStyle(HomeTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    buttons
                }
            }
            .homeCard(padding: 16)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("offlineModelPrompt")
            .modifier(DownloadConfirmation(isPresented: $confirmingDownload, onMobileData: connectivity.isMetered) { manager.start() })
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Button(action: { confirmingDownload = true }) {
                Text("Download")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 18).frame(minHeight: 44)
                    .background(Capsule().fill(Color.white))
            }
            .accessibilityIdentifier("offlineModelPromptDownload")
            Button("Not now") { dismissed = true; manager.setOptedOut(true) }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(minHeight: 44)
                .accessibilityIdentifier("offlineModelPromptDismiss")
        }
    }
}

/// Asks before the offline model downloads, saying how big it is. Nothing
/// is fetched until the person taps Download here.
private struct DownloadConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let onMobileData: Bool
    let start: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Download offline Ask VISION (\(LocalModelFile.sizeLabel))?",
            isPresented: $isPresented,
            titleVisibility: .visible
        ) {
            Button("Download \(LocalModelFile.sizeLabel)") { start() }
            Button("Not now", role: .cancel) {}
        } message: {
            Text(LocalModelFile.downloadDisclosure(onMobileData: onMobileData))
        }
    }
}
