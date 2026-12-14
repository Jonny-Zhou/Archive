//
//  ZCSourceCapsule.swift
//  LiveContainerSwiftUI
//
//  The 软件源 install session's floating progress capsule
//  and success card, ported from Jonny's LC fork
//  (LCDownloadView.swift). Shown only inside the 软件源
//  screen, floating above zContainer's Home button bar;
//  zContainer's desktop keeps its own installing icons.
//

import SwiftUI
import UIKit

private struct CapsuleFillBackground: View {
    var progress: Double?
    var indeterminate: Bool

    @State private var indeterminatePhase: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 22)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
                if let progress {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.35))
                        .frame(width: width * CGFloat(min(max(progress, 0), 1)))
                        .animation(.easeOut(duration: 0.3), value: progress)
                } else if indeterminate {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.35))
                        .frame(width: width * 0.3)
                        .offset(x: width * indeterminatePhase)
                        .onAppear {
                            indeterminatePhase = -0.3
                            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                                indeterminatePhase = 1
                            }
                        }
                }
            }
        }
    }
}

// Floating download progress capsule (Ann 2026-11-24, plan A):
// replaces the old full-screen DownloadAlert, whose dim layer
// swallowed every touch and froze the whole app for the length of
// a download. The capsule floats above the tab bar and is the
// only touchable surface it adds — everything behind it stays
// fully usable while a download runs.
struct DownloadCapsule : View {
    @ObservedObject var helper : DownloadHelper
    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let iconURL = helper.downloadIconURL {
                    SourceIconView(url: iconURL)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(UIColor.tertiarySystemFill))
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(helper.downloadName ?? "")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                if helper.isDownloading {
                    if helper.totalSize > 0 {
                        // Size rides on the status line (Ann
                        // 2026-12-14): in the name row's corner
                        // it crowded the buttons.
                        Text("\(helper.isPaused ? "lc.download.paused".loc : "lc.download.downloading".loc) \(Int(clampedProgress * 100))% · \(sizeText)\(remainingSuffix)")
                            .numericTextTransition()
                            .animation(.easeOut(duration: 0.3), value: Int(clampedProgress * 100))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("\(helper.isPaused ? "lc.download.paused".loc : "lc.download.downloading".loc) · \(sizeText)\(remainingSuffix)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    // Install phase of the current job: the capsule
                    // stays up with the real decompress/sign
                    // progress instead of disappearing until the
                    // next download starts.
                    Text("\("lc.download.installing".loc) \(Int(clampedInstallProgress * 100))%\(remainingSuffix)")
                        .numericTextTransition()
                        .animation(.easeOut(duration: 0.3), value: Int(clampedInstallProgress * 100))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            // Full width in both phases: without the old bar
            // forcing the stretch, the capsule would shrink
            // to its text and change width between phases.
            .frame(maxWidth: .infinity, alignment: .leading)

            if helper.isDownloading {
                // Pause / resume (Ann 2026-11-24): pauses the
                // transfer where it stands; while paused the
                // button becomes the start button.
                Button(action: togglePause) {
                    Image(systemName: helper.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color(UIColor.tertiarySystemFill)))
                }
                .buttonStyle(.plain)
            }
            if helper.isDownloading {
                Button(action: cancelDownload) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color(UIColor.tertiarySystemFill)))
                }
                .buttonStyle(.plain)
            }
        }
        .downloadCapsuleChrome(fillProgress: fillProgress,
                               indeterminate: helper.isDownloading && helper.totalSize == 0)
    }

    private var clampedProgress: Float {
        min(max(helper.downloadProgress, 0), 1)
    }

    private var clampedInstallProgress: Float {
        min(max(helper.installProgressPercentage, 0), 1)
    }

    /// Background fill fraction: download progress while
    /// downloading (nil when the total is unknown — the
    /// indeterminate slide takes over), install progress
    /// after that. One fill across both phases (Ann
    /// 2026-12-14).
    private var fillProgress: Double? {
        if helper.isDownloading {
            return helper.totalSize > 0 ? Double(clampedProgress) : nil
        }
        return Double(clampedInstallProgress)
    }

    /// " · 还剩 N 个" while more jobs are waiting behind this one.
    private var remainingSuffix: String {
        helper.queuedInstallCount > 0
            ? " · " + "lc.download.queuedRemaining %lld".localizeWithFormat(helper.queuedInstallCount)
            : ""
    }

    private var sizeText: String {
        if helper.totalSize > 0 {
            return "\(formatBytes(helper.downloadedSize)) / \(formatBytes(helper.totalSize))"
        }
        return formatBytes(helper.downloadedSize)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB] // Allow KB, MB, and GB
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    func cancelDownload() {
        lcConfirmCancelDownload {
            helper.cancel()
        }
    }

    func togglePause() {
        if helper.isPaused {
            helper.resumePausedDownload()
        } else {
            helper.pauseDownload()
        }
    }
}

/// Content of the capsule's success card. Fresh installs and
/// updates deliberately look different (Ann 2026-11-24, as drawn):
/// a green check for a new install, a blue up-arrow for an update,
/// and one counts card for a whole batch.
/// The success card that replaces the progress capsule in place
/// when an install session ends.
struct CompletionCapsule: View {
    @ObservedObject var helper: DownloadHelper
    let completion: InstallCompletion

    var body: some View {
        Group {
            if completion.hasFailures {
                Button(action: openSummary) {
                    cardContent
                }
                .buttonStyle(.plain)
            } else {
                cardContent
                    .onTapGesture { dismiss() }
            }
        }
        // Full fill, same accent as the download/install
        // phases (Ann 2026-12-14): the fill runs the whole
        // job and closes at 100% instead of vanishing into
        // a plain card. A batch with failures stays plain —
        // a full fill reads as "all done", and that card
        // still needs a tap and attention.
        .downloadCapsuleChrome(fillProgress: completion.hasFailures ? nil : 1)
    }

    private var cardContent: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: 30))
                .foregroundStyle(iconColor)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(completion.title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                if !completion.subtitle.isEmpty {
                    Text(completion.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let bundleID = completion.bundleID {
                Button {
                    NotificationCenter.default.post(name: NSNotification.OpenInstalledAppNotification, object: bundleID)
                    dismiss()
                } label: {
                    Text("lc.sources.action.open".loc)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
                }
                .buttonStyle(.plain)
            }
            if completion.hasFailures {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var iconName: String {
        if completion.hasFailures {
            return "exclamationmark.circle.fill"
        }
        switch completion.kind {
        case .installed, .batch:
            return "checkmark.circle.fill"
        case .updated:
            return "arrow.up.circle.fill"
        }
    }

    private var iconColor: Color {
        if completion.hasFailures {
            return .orange
        }
        switch completion.kind {
        case .installed, .batch:
            return .green
        case .updated:
            return .blue
        }
    }

    private func openSummary() {
        NotificationCenter.default.post(name: NSNotification.ShowInstallSummaryNotification, object: nil)
        dismiss()
    }

    private func dismiss() {
        withAnimation(.easeInOut(duration: 0.25)) {
            helper.installCompletion = nil
        }
    }
}


/// Shows the session capsule over the 软件源 screen while a
/// download/install session runs, then the success card.
struct ZCSourceCapsuleModifier: ViewModifier {
    @ObservedObject var helper: DownloadHelper
    @State private var show = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if show {
                    Group {
                        if let completion = helper.installCompletion, !helper.isInstallSessionActive {
                            CompletionCapsule(helper: helper, completion: completion)
                        } else {
                            DownloadCapsule(helper: helper)
                        }
                    }
                    .padding(.horizontal, 12)
                    // Above the Home button bar zContainer
                    // puts under presented screens.
                    .padding(.bottom, 76)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onAppear { refreshShow() }
            .onChange(of: helper.isDownloading) { _ in refreshShow() }
            .onChange(of: helper.isInstallSessionActive) { _ in refreshShow() }
            .onChange(of: helper.installCompletion) { _, completion in
                refreshShow()
                guard let completion else { return }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                guard !completion.persistent else { return }
                let cardID = completion.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    if helper.installCompletion?.id == cardID {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            helper.installCompletion = nil
                        }
                    }
                }
            }
    }

    private func refreshShow() {
        let resultCard = helper.installCompletion != nil && !helper.isInstallSessionActive
        let progress = helper.isDownloading || helper.isInstallSessionActive
        withAnimation(.easeInOut(duration: 0.25)) {
            show = resultCard || progress
        }
    }
}

extension View {
    func zcSourceCapsule(helper: DownloadHelper) -> some View {
        modifier(ZCSourceCapsuleModifier(helper: helper))
    }

    @ViewBuilder
    func numericTextTransition() -> some View {
        if #available(iOS 16.0, *) {
            self.contentTransition(.numericText())
        } else {
            self
        }
    }

    /// The shared material-card look of the progress capsule and
    /// its success card.
    func downloadCapsuleChrome(fillProgress: Double? = nil, indeterminate: Bool = false) -> some View {
        self
            .padding(12)
            .background {
                CapsuleFillBackground(progress: fillProgress, indeterminate: indeterminate)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(Color(UIColor.separator), lineWidth: 0.5)
            }
    }
}
