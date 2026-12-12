//
//  LCSourceInstallButton.swift
//  LiveContainerSwiftUI
//
//  Split out of LCAltStoreSourcesView.swift (2026-11-26 refactor,
//  stage 1: pure move, no code changes).
//

import Foundation
import SwiftUI
import UIKit

/// Status line for a source row whose app is in the install
/// pipeline (Ann 2026-11-25): replaces the version line while a
/// progress ring is showing. Byte counts come from the helper
/// and only belong to the one active download.
func lcSourceInstallStatusText(phase: LCSourceInstallPhase, bundleID: String, helper: DownloadHelper) -> String {
    switch phase {
    case .queued:
        return "lc.sources.status.queued".loc
    case .installing:
        return "lc.sources.status.installing".loc
    case .downloading:
        let isActive = helper.activeSourceBundleID == bundleID
        let base = (isActive && helper.isPaused) ? "lc.sources.status.paused".loc : "lc.sources.status.downloading".loc
        if isActive, helper.totalSize > 0 {
            let formatter = ByteCountFormatter()
            formatter.allowedUnits = [.useKB, .useMB, .useGB]
            formatter.countStyle = .file
            return base + " · \(formatter.string(fromByteCount: helper.downloadedSize)) / \(formatter.string(fromByteCount: helper.totalSize))"
        }
        return base
    }
}

/// The action control of a source app row / detail header (Ann
/// 2026-11-25, App Store model). Three forms:
/// - a job for this app is in the pipeline: a progress ring —
///   the arc is the download progress and the centre pauses /
///   resumes the active download; a dimmed ring while queued; a
///   full ring with a spinner while installing;
/// - the exact version already sits completed in the downloads
///   library while the app is not installed (or outdated): the
///   cloud button, which installs the kept package directly;
/// - otherwise the classic GET / UPDATE / OPEN capsule.
struct LCSourceInstallButton: View {
    let app: AltStoreSourceApp
    let buttonState: LCSourceAppButtonState
    let tint: Color
    var wide: Bool = false
    /// Compact pill for the list card (Jonny
    /// 2026-12-13): sized for the longest title —
    /// three characters （已跳过） — at a fixed
    /// width × 32 so every state （获取/打开/更新/
    /// 已跳过/锁定， plus cloud and ring) occupies
    /// the same footprint on every card and
    /// nothing truncates (#58 follow-up). The
    /// type went up a size to 14pt (#64
    /// follow-up: the 12pt pill read small next
    /// to the card's other type). Ignored when
    /// wide is true.
    var compact: Bool = false
    /// The compact pill's fixed width. 72 is the
    /// list card's three-character size at the
    /// 14pt pill font; narrower grid columns
    /// pass a smaller width so the card's
    /// fixed-size row still fits its cell (Jonny
    /// 2026-12-13, #60 follow-up: an oversized
    /// row minimum beat the column and
    /// neighbouring cards overlapped). Three
    /// characters at 14pt need ~46pt, so even
    /// the narrowest tier (56) keeps 已跳过 whole.
    var compactWidth: CGFloat = 72
    let action: () -> Void

    private var pillHeight: CGFloat { wide ? 36 : (compact ? 32 : 32) }
    private var pillWidth: CGFloat? { compact && !wide ? compactWidth : nil }
    private var pillHPadding: CGFloat { wide ? 0 : (compact ? 4 : 18) }
    private var pillFont: Font { compact ? .system(size: 14, weight: .bold) : .body.weight(.bold) }

    @EnvironmentObject private var downloadHelper: DownloadHelper
    @ObservedObject private var store = LCDownloadStore.shared

    private var phase: LCSourceInstallPhase? {
        downloadHelper.sourceInstallStates[app.bundleIdentifier]
    }

    private var isActiveHere: Bool {
        phase == .downloading && downloadHelper.activeSourceBundleID == app.bundleIdentifier
    }

    /// The kept package for the version this button would install.
    private var storedPackage: LCDownloadedPackage? {
        // The Ignored button is a toggle, not an install
        // path: it must not be pre-empted by the cloud
        // button (Ann 2026-11-27).
        guard buttonState == .get || buttonState == .update, let version = app.latestVersion?.version else { return nil }
        return store.packages.first { $0.isComplete && $0.bundleID == app.bundleIdentifier && $0.version == version }
    }

    var body: some View {
        if let phase {
            if wide {
                HStack(spacing: 10) {
                    ring(phase: phase, size: 32)
                    Text(lcSourceInstallStatusText(phase: phase, bundleID: app.bundleIdentifier, helper: downloadHelper))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(height: 36)
            } else {
                // Same fixed footprint as the capsule
                // states, ring centred inside it.
                ring(phase: phase, size: compact ? 26 : 30)
                    .frame(width: pillWidth, height: pillHeight)
            }
        } else if let storedPackage {
            cloudButton(package: storedPackage)
        } else if buttonState == .unavailable {
            unavailableCapsule
        } else {
            capsuleButton
        }
    }

    @ViewBuilder
    private func ring(phase: LCSourceInstallPhase, size: CGFloat) -> some View {
        Button {
            // Only the active download's ring is tappable:
            // pause / resume, App Store style.
            guard phase == .downloading, isActiveHere else { return }
            if downloadHelper.isPaused {
                downloadHelper.resumePausedDownload()
            } else {
                downloadHelper.pauseDownload()
            }
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 2.5)
                switch phase {
                case .queued:
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                case .downloading:
                    Circle()
                        .trim(from: 0, to: CGFloat(min(max(downloadHelper.downloadProgress, 0), 1)))
                        .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.3), value: downloadHelper.downloadProgress)
                    Image(systemName: (isActiveHere && downloadHelper.isPaused) ? "play.fill" : "pause.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(tint)
                case .installing:
                    Circle()
                        .stroke(tint, lineWidth: 2.5)
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(phase != .downloading)
    }

    private func cloudButton(package: LCDownloadedPackage) -> some View {
        Button {
            NotificationCenter.default.post(name: NSNotification.InstallLocalFileNotification, object: store.fileURL(for: package))
        } label: {
            Group {
                if wide {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.8))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                } else {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: compact ? 14 : 16, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.8))
                        .frame(width: pillWidth ?? 64, height: pillHeight)
                }
            }
            .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// The locked resting state: a grey capsule that
    /// does not take taps — there is no installable
    /// version behind it.
    private var unavailableCapsule: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.fill")
                .font(.system(size: compact ? 11 : 12, weight: .semibold))
            Text(buttonState.title)
                .font(pillFont)
                .lineLimit(1)
        }
        .foregroundColor(.secondary)
        .padding(.horizontal, pillHPadding)
        .frame(maxWidth: wide ? .infinity : nil)
        .frame(width: pillWidth, height: pillHeight)
        .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
        .clipShape(Capsule())
    }

    private var capsuleButton: some View {
        Button {
            action()
        } label: {
            // The Ignored state rests grey (Ann 2026-11-27):
            // it is a toggle waiting to be lifted, not a
            // call to action, so it does not wear the tint.
            // The tinted states take black or white by
            // WCAG contrast against the tint (Jonny
            // 2026-12-13, #57): the tint is the icon's
            // colour, and a near-white icon (Facet) wore
            // white text on a white capsule.
            Text(buttonState.title)
                .font(pillFont)
                .foregroundColor(buttonState == .ignored ? .secondary : lcContrastingTextColor(on: tint))
                .lineLimit(1)
                .padding(.horizontal, pillHPadding)
                .frame(maxWidth: wide ? .infinity : nil)
                .frame(width: pillWidth, height: pillHeight)
                .background(Capsule().fill(buttonState == .ignored ? Color(UIColor.tertiarySystemFill) : tint))
                .clipShape(Capsule())
        }
        .buttonStyle(BasicButtonStyle())
    }
}
