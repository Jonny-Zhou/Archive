//
//  LCSourceAppDetailView.swift
//  LiveContainerSwiftUI
//
//  Detail page for one app from an AltStore-style source, pushed from
//  both the grouped and the flat sources list.
//

import SwiftUI
import UIKit

struct LCSourceAppDetailView: View {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    /// The source's URL, for display-name aliases.
    var sourceURL: URL? = nil
    /// Every listing of this app when the flat
    /// categories merged duplicates across sources;
    /// empty (or a single listing) from grouped mode.
    /// With more than one, a 来源版本 section lists
    /// each source's version for its own install.
    var variants: [LCSourceAppVariant] = []
    /// Installs through the same flow the sources list row button
    /// uses, carrying the app's name/icon/bundle id so the
    /// home-screen placeholder can show them while downloading.
    let installState: LCSourceInstallState
    var queuedInstall: PendingInstall? = nil
    let onInstall: (PendingInstall) -> Void
    let onOpen: (LCAppModel) -> Void
    var onShowQueued: () -> Void = {}
    /// This app's update is ignored (see
    /// LCIgnoredUpdatesStore): the header button
    /// reads 已忽略， muted and inert, and the
    /// secondary button offers 取消忽略.
    var isUpdateIgnored: Bool = false
    /// Toggles the ignored record for this app's
    /// update; nil (non-update states) hides the
    /// secondary button.
    var onToggleIgnore: (() -> Void)? = nil

    private var isIgnoredUpdate: Bool {
        if case .update = installState { return isUpdateIgnored }
        return false
    }

    private func install(version: AltStoreSourceAppVersion) {
        var pending = PendingInstall(
            name: app.name,
            iconURL: app.iconURL,
            bundleId: app.hasSynthesizedBundleIdentifier ? nil : app.bundleIdentifier,
            phase: .downloading,
            downloadURL: version.downloadURL
        )
        pending.downloadChain = downloadChain(primaryVersion: version, primaryVariant: nil)
        onInstall(pending)
    }

    /// The fallback chain behind a detail install:
    /// the chosen version first, then the same
    /// version from other listings, then their
    /// latest versions. Built from the listings
    /// already on screen — the tap resolves nothing
    /// beyond this page's own data.
    private func downloadChain(primaryVersion: AltStoreSourceAppVersion, primaryVariant: LCSourceAppVariant?) -> [PendingInstall.DownloadLink] {
        let primary = primaryVariant ?? LCSourceAppVariant(
            app: app,
            source: source,
            sourceURL: sourceURL,
            sourceDisplayName: sourceDisplayName
        )
        let all = variants.isEmpty ? [primary] : variants
        return LCSourceAppVariant.downloadChain(primary: primary, primaryVersion: primaryVersion, variants: all)
    }

    /// The merged entry's install target — the
    /// highest-version installable listing, latest
    /// date breaking ties — when this page was opened
    /// from a merged entry. The header button
    /// installs it (not whichever listing happens to
    /// be newest by date), and the 来源版本 section
    /// marks it 最新. Nil from grouped mode, where
    /// the page's own listing is the only candidate.
    private var mergedTargetVariant: LCSourceAppVariant? {
        guard variants.count > 1 else {
            return nil
        }
        return LCSourceAppVariant.installTarget(in: variants)
    }

    /// Merged listings in install-target order
    /// (highest version first), so the section reads
    /// in the same order the list representative was
    /// chosen by.
    private var orderedVariants: [LCSourceAppVariant] {
        LCSourceAppVariant.mergedOrder(variants)
    }

    /// Installs one merged listing's latest version
    /// under that listing's own name/icon/bundle ID.
    private func install(variant: LCSourceAppVariant) {
        guard let version = variant.app.latestVersion else {
            // Locked listing: route to its source's
            // unlock page, like the list row does.
            if let unlockURL = variant.source.unlockURL {
                openURL(unlockURL)
            }
            return
        }
        var pending = PendingInstall(
            name: variant.app.name,
            iconURL: variant.app.iconURL,
            bundleId: variant.app.hasSynthesizedBundleIdentifier ? nil : variant.app.bundleIdentifier,
            phase: .downloading,
            downloadURL: version.downloadURL
        )
        pending.downloadChain = downloadChain(primaryVersion: version, primaryVariant: variant)
        onInstall(pending)
    }

    /// The queued install when it is this variant's
    /// latest version's (matched by download URL).
    private func queuedInstall(for variant: LCSourceAppVariant) -> PendingInstall? {
        guard let version = variant.app.latestVersion else { return nil }
        return queuedInstall(for: version)
    }

    private var sourceDisplayName: String {
        LCSourceDisplayAlias.displayName(sourceName: source.name, url: sourceURL)
    }

    /// The bundle ID row's value: the source-provided
    /// ID, or a note that the source provided none
    /// (synthesized IDs are internal and never shown).
    /// The row itself always shows, for every source.
    private func bundleIdentifierText(for app: AltStoreSourceApp) -> String {
        app.hasSynthesizedBundleIdentifier ? "lc.sources.detail.bundleIdentifierNotProvided".loc : app.bundleIdentifier
    }

    @Environment(\.openURL) private var openURL
    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true
    @State private var selectedScreenshotIndex = 0
    @State private var isScreenshotPreviewPresented = false
    @State private var copiedVersionID: UUID?

    /// Version history from the source entry's versions
    /// list. Entries that only carry the legacy
    /// single-version fields show that one version, so
    /// the history (and its install button) is never
    /// empty for an installable app.
    private var historyVersions: [AltStoreSourceAppVersion] {
        if !app.versions.isEmpty {
            return app.versions
        }
        return latestVersion.map { [$0] } ?? []
    }

    /// The queued install when it is this version's:
    /// matched by download URL, so only that version's
    /// button shows progress.
    private func queuedInstall(for version: AltStoreSourceAppVersion) -> PendingInstall? {
        guard let queuedInstall else { return nil }
        if queuedInstall.downloadURL == version.downloadURL {
            return queuedInstall
        }
        if let jobId = queuedInstall.downloadJobId,
           LCDownloadEngine.jobId(for: version.downloadURL) == jobId {
            return queuedInstall
        }
        return nil
    }

    /// Tint only while dynamic colors are on: the declared
    /// app/source tintColor — same priority as the list
    /// card, so the detail page matches the card it was
    /// opened from. Nil when off: buttons then use native
    /// iOS colors.
    private var primaryColor: Color? {
        guard dynamicColors else { return nil }
        return app.tintColor ?? source.tintColor
    }

    /// Button label while this app's install is queued.
    private var queuedTitle: String? {
        guard let queuedInstall else { return nil }
        if queuedInstall.isFailed {
            return "lc.download.failedRetry".loc
        }
        switch queuedInstall.phase {
        case .downloading:
            return queuedInstall.downloadProgress >= 0
                ? "lc.progress.downloading %lld".localizeWithFormat(Int(queuedInstall.downloadProgress * 100))
                : "lc.download.downloading".loc
        case .installing:
            return queuedInstall.installStage == .signing
                ? "lc.progress.signing %lld".localizeWithFormat(Int(queuedInstall.installProgress * 100))
                : "lc.progress.installing %lld".localizeWithFormat(Int(queuedInstall.installProgress * 100))
        case .awaitingChoice:
            return "lc.appList.waitingChoice".loc
        }
    }

    private var latestVersion: AltStoreSourceAppVersion? {
        app.latestVersion
    }

    /// The app's GitHub repository, when it can be determined without
    /// guessing: an app-level `website` pointing at a GitHub repo wins,
    /// otherwise the repo is derived from a GitHub download URL
    /// (latest version first, then older versions). Nil hides the
    /// button rather than risk linking somewhere wrong. The source's
    /// own `website` is deliberately not used: it describes the
    /// source, which may host many unrelated apps.
    private var githubURL: URL? {
        if let website = app.website,
           let repoURL = Self.githubRepositoryURL(from: website) {
            return repoURL
        }
        let downloadURLs = [latestVersion?.downloadURL].compactMap { $0 }
            + app.versions.map { $0.downloadURL }
        for downloadURL in downloadURLs {
            if let repoURL = Self.githubRepositoryURL(from: downloadURL) {
                return repoURL
            }
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                Divider()
                informationSection
                if variants.count > 1 {
                    Divider()
                    variantsSection
                }
                if !app.screenshots.isEmpty {
                    Divider()
                    screenshotsSection
                }
                if let whatsNew = whatsNewText {
                    Divider()
                    textSection(title: "lc.sources.detail.whatsNew".loc, text: whatsNew)
                }
                if let description = app.description,
                   !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Divider()
                    textSection(title: "lc.sources.detail.description".loc, text: description)
                }
                if !historyVersions.isEmpty {
                    Divider()
                    versionHistorySection
                }
            }
            .padding()
        }
        .navigationTitle(app.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $isScreenshotPreviewPresented) {
            screenshotPreview
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            SourceIconView(url: app.iconURL, targetPointSize: 100)
                .frame(width: 100, height: 100)
                .clipShape(RoundedRectangle(cornerRadius: 22))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(app.displayName)
                        .font(.title2).bold()
                        .lineLimit(2)
                    if app.isBeta {
                        Text("lc.sources.badge.beta".loc.uppercased())
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange))
                    }
                }
                if let developer = app.developerName, !developer.isEmpty {
                    Text(developer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let subtitle = app.subtitle, !subtitle.isEmpty,
                   subtitle != app.developerName {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    installButton
                    if let githubURL {
                        githubButton(url: githubURL)
                    }
                }
                if case .update = installState, onToggleIgnore != nil {
                    ignoreVersionButton
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 100)
    }

    /// 忽略此版本 / 已忽略此版本 · 取消忽略：
    /// records (or drops) the ignored target
    /// version in the shared store; a newer
    /// version later re-prompts on its own.
    private var ignoreVersionButton: some View {
        Button {
            onToggleIgnore?()
        } label: {
            Label(
                isIgnoredUpdate
                    ? "\("lc.sources.detail.ignoredVersion".loc) · \("lc.sources.unignoreUpdate".loc)"
                    : "lc.sources.detail.ignoreVersion".loc,
                systemImage: isIgnoredUpdate ? "bell" : "bell.slash"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color(uiColor: .quaternarySystemFill)))
        }
        .buttonStyle(BasicButtonStyle())
    }

    private var actionTitle: String {
        switch installState {
        case .install:
            return "lc.common.install".loc
        case .update:
            return "lc.common.update".loc
        case .open:
            return "lc.common.open".loc
        }
    }

    @ViewBuilder
    private var installButton: some View {
        if let latestVersion {
            LCInstallCapsule(
                queued: queuedInstall,
                title: isIgnoredUpdate ? "lc.sources.ignored".loc : actionTitle,
                fillColor: isIgnoredUpdate && queuedInstall == nil ? Color.gray : (primaryColor ?? Color(uiColor: .tertiarySystemFill)),
                textColor: isIgnoredUpdate && queuedInstall == nil ? .white : (primaryColor == nil ? .accentColor : .white),
                height: 34,
                font: .headline.bold(),
                onTap: {
                    if queuedInstall != nil {
                        onShowQueued()
                    } else if isIgnoredUpdate {
                        // Ignored update: inert until
                        // 取消忽略 below re-enables it.
                    } else if case .open(let model) = installState {
                        onOpen(model)
                    } else if let mergedTargetVariant, mergedTargetVariant.app.latestVersion != nil {
                        // Merged entry: the header installs
                        // the install target (highest
                        // version), matching the list row
                        // and the update judgement, which
                        // was computed against that target.
                        install(variant: mergedTargetVariant)
                    } else {
                        install(version: latestVersion)
                    }
                },
                onRetry: {
                    if let queuedInstall {
                        DataManager.shared.model.retryInstall(id: queuedInstall.id)
                    }
                }
            )
            .frame(width: 150)
        } else {
            Text("lc.common.install".loc)
                .font(.headline).bold()
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 20)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.gray))
        }
    }

    private func githubButton(url: URL) -> some View {
        Button {
            openURL(url)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                Text(verbatim: "GitHub")
                    .lineLimit(1)
            }
            .font(.headline.bold())
            .foregroundStyle(primaryColor ?? .accentColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color(uiColor: .quaternarySystemFill)))
        }
        .buttonStyle(BasicButtonStyle())
        .fixedSize()
    }

    // MARK: - Information

    private var informationRows: [(title: String, value: String)] {
        var rows: [(title: String, value: String)] = []
        if let developer = app.developerName, !developer.isEmpty {
            rows.append(("lc.sources.detail.developer".loc, developer))
        }
        if let latestVersion {
            var versionText = latestVersion.version
            if let build = latestVersion.buildVersion, !build.isEmpty {
                versionText += " (\(build))"
            }
            rows.append(("lc.sources.detail.version".loc, versionText))
        }
        if let size = latestVersion?.size ?? app.size {
            rows.append((
                "lc.sources.detail.size".loc,
                ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            ))
        }
        if let releaseDate = latestVersion?.releaseDate {
            rows.append((
                "lc.sources.detail.updated".loc,
                DateFormatter.localizedString(from: releaseDate, dateStyle: .medium, timeStyle: .none)
            ))
        }
        rows.append(("lc.sources.detail.source".loc, sourceDisplayName))
        rows.append(("lc.sources.detail.bundleIdentifier".loc, bundleIdentifierText(for: app)))
        return rows
    }

    private var informationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("lc.sources.detail.information".loc)
            ForEach(informationRows.indices, id: \.self) { index in
                let row = informationRows[index]
                HStack(alignment: .top, spacing: 12) {
                    Text(row.title)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(row.value)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .font(.subheadline)
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = row.value
                    } label: {
                        Label("lc.common.copy".loc, systemImage: "doc.on.doc")
                    }
                }
                if index < informationRows.count - 1 {
                    Divider()
                }
            }
        }
    }

    // MARK: - Source variants

    /// One row per merged listing, highest version
    /// first: its source (aliased name), version ·
    /// size · date, bundle ID, and an install button
    /// for that listing's latest version. The install
    /// target carries the 最新 badge. The row text
    /// opens the version's own page, like the version
    /// history rows.
    private var variantsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("lc.sources.detail.sourceVersions".loc)
            ForEach(orderedVariants.indices, id: \.self) { index in
                let variant = orderedVariants[index]
                HStack(alignment: .top, spacing: 12) {
                    variantRowText(variant)
                    variantInstallButton(variant)
                }
                if index < orderedVariants.count - 1 {
                    Divider()
                }
            }
        }
    }

    @ViewBuilder
    private func variantRowText(_ variant: LCSourceAppVariant) -> some View {
        let content = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(variant.sourceDisplayName)
                    .font(.subheadline).bold()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if variant.id == (mergedTargetVariant?.id ?? app.id) {
                    Text("lc.sources.detail.latest".loc)
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.green))
                }
            }
            if let metadata = variantMetadata(variant) {
                Text(metadata)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("\("lc.sources.detail.bundleIdentifier".loc): \(bundleIdentifierText(for: variant.app))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())

        if let version = variant.app.latestVersion {
            NavigationLink {
                LCSourceAppVersionDetailView(
                    app: variant.app,
                    source: variant.source,
                    sourceURL: variant.sourceURL,
                    version: version,
                    isLatest: true,
                    queuedInstall: queuedInstall(for: version),
                    onInstall: { install(variant: variant) },
                    onShowQueued: onShowQueued
                )
            } label: {
                content
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }

    private func variantMetadata(_ variant: LCSourceAppVariant) -> String? {
        var parts: [String] = []
        if let version = variant.app.displayVersion, !version.isEmpty {
            // Build number included so two listings of
            // one version read as the distinct builds
            // the merged ordering ranked.
            if let build = variant.app.latestVersion?.buildVersion, !build.isEmpty {
                parts.append("\(version) (\(build))")
            } else {
                parts.append(version)
            }
        }
        if let size = variant.app.displaySize {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if let date = variant.latestReleaseDate {
            parts.append(DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .none))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    private func variantInstallButton(_ variant: LCSourceAppVariant) -> some View {
        let queued = queuedInstall(for: variant)
        return LCInstallCapsule(
            queued: queued,
            title: variant.app.isInstallable ? "lc.common.install".loc : "lc.sources.action.locked".loc,
            fillColor: variant.app.isInstallable ? (primaryColor ?? Color(uiColor: .tertiarySystemFill)) : Color.gray,
            textColor: primaryColor == nil ? .accentColor : .white,
            height: 30,
            font: .system(size: 13, weight: .semibold),
            onTap: {
                if queued != nil {
                    onShowQueued()
                } else {
                    install(variant: variant)
                }
            },
            onRetry: {
                if let queued {
                    DataManager.shared.model.retryInstall(id: queued.id)
                }
            }
        )
        .frame(width: 110)
    }

    // MARK: - Screenshots

    private var screenshotsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("lc.sources.detail.screenshots".loc)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(app.screenshots.indices, id: \.self) { index in
                        screenshotThumbnail(url: app.screenshots[index])
                            .onTapGesture {
                                selectedScreenshotIndex = index
                                isScreenshotPreviewPresented = true
                            }
                    }
                }
                .padding(.horizontal)
            }
            .padding(.horizontal, -16)
        }
    }

    private func screenshotThumbnail(url: URL) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: UIScreen.main.bounds.width - 64, maxHeight: 380)
            case .empty:
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(uiColor: .secondarySystemBackground))
                    .frame(width: 214, height: 380)
                    .overlay(ProgressView())
            case .failure:
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(uiColor: .secondarySystemBackground))
                    .frame(width: 214, height: 380)
                    .overlay(
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    )
            @unknown default:
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(uiColor: .secondarySystemBackground))
                    .frame(width: 214, height: 380)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.gray.opacity(0.3), lineWidth: 1)
        )
    }

    private var screenshotPreview: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            TabView(selection: $selectedScreenshotIndex) {
                ForEach(app.screenshots.indices, id: \.self) { index in
                    AsyncImage(url: app.screenshots[index]) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFit()
                        case .empty:
                            ProgressView()
                        default:
                            Image(systemName: "photo")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding()
                    .tag(index)
                }
            }
            .tabViewStyle(.page)
            Button {
                isScreenshotPreviewPresented = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(.secondary)
                    .padding()
            }
            .accessibilityLabel(Text("lc.common.close".loc))
        }
    }

    // MARK: - Text sections

    /// Latest version notes, unless they just repeat the description
    /// (the loader falls back to the version description when a source
    /// has no separate app description).
    private var whatsNewText: String? {
        guard let notes = latestVersion?.localizedDescription,
              !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              notes != app.description else {
            return nil
        }
        return notes
    }

    private func textSection(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(title)
            Text(text)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    // MARK: - Version history

    private var versionHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("lc.sources.detail.versionHistory".loc)
            ForEach(historyVersions.indices, id: \.self) { index in
                let version = historyVersions[index]
                HStack(alignment: .top, spacing: 12) {
                    // The text area opens the version's own
                    // page (full notes, date, size); the
                    // buttons beside it act in place.
                    NavigationLink {
                        LCSourceAppVersionDetailView(
                            app: app,
                            source: source,
                            sourceURL: sourceURL,
                            version: version,
                            isLatest: version.id == latestVersion?.id,
                            queuedInstall: queuedInstall(for: version),
                            onInstall: { install(version: version) },
                            onShowQueued: onShowQueued
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(versionTitle(version))
                                    .font(.subheadline).bold()
                                    .foregroundStyle(.primary)
                                if version.id == latestVersion?.id {
                                    Text("lc.sources.detail.latest".loc)
                                        .font(.system(size: 9, weight: .heavy))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color.green))
                                }
                            }
                            if let metadata = versionMetadata(version) {
                                Text(metadata)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let notes = version.localizedDescription,
                               !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(notes)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button {
                        UIPasteboard.general.string = version.downloadURL.absoluteString
                        copiedVersionID = version.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            if copiedVersionID == version.id {
                                copiedVersionID = nil
                            }
                        }
                    } label: {
                        Image(systemName: copiedVersionID == version.id ? "checkmark" : "doc.on.doc")
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(BasicButtonStyle())
                    .accessibilityLabel(Text("lc.sources.detail.copyDownloadURL".loc))
                    versionInstallButton(version)
                }
                if index < historyVersions.count - 1 {
                    Divider()
                }
            }
        }
    }

    /// Installs the row's version — including older
    /// ones — through the same queue as the header
    /// button. While that version is queued, the
    /// button shows its progress instead.
    private func versionInstallButton(_ version: AltStoreSourceAppVersion) -> some View {
        let queued = queuedInstall(for: version)
        return LCInstallCapsule(
            queued: queued,
            title: "lc.common.install".loc,
            fillColor: primaryColor ?? Color(uiColor: .tertiarySystemFill),
            textColor: primaryColor == nil ? .accentColor : .white,
            height: 30,
            font: .system(size: 13, weight: .semibold),
            onTap: {
                if queued != nil {
                    onShowQueued()
                } else {
                    install(version: version)
                }
            },
            onRetry: {
                if let queued {
                    DataManager.shared.model.retryInstall(id: queued.id)
                }
            }
        )
        .frame(width: 110)
    }

    private func versionTitle(_ version: AltStoreSourceAppVersion) -> String {
        if let build = version.buildVersion, !build.isEmpty {
            return "\(version.version) (\(build))"
        }
        return version.version
    }

    private func versionMetadata(_ version: AltStoreSourceAppVersion) -> String? {
        var parts: [String] = []
        if let releaseDate = version.releaseDate {
            parts.append(DateFormatter.localizedString(from: releaseDate, dateStyle: .medium, timeStyle: .none))
        }
        if let size = version.size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
    }

    // MARK: - GitHub repository derivation

    /// `github.com/owner/repo/...` (release downloads, archives, the
    /// repo page itself) and `raw.githubusercontent.com/owner/repo/...`
    /// map to `https://github.com/owner/repo`. Anything else — other
    /// hosts, signed asset URLs, GitHub's own top-level pages — returns
    /// nil so no button is shown.
    static func githubRepositoryURL(from url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              host == "github.com" || host == "www.github.com"
                || host == "raw.githubusercontent.com" else {
            return nil
        }
        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard components.count >= 2 else { return nil }
        let owner = components[0]
        var repo = components[1]
        if repo.hasSuffix(".git") {
            repo = String(repo.dropLast(4))
        }
        let reservedOwners: Set<String> = [
            "features", "topics", "marketplace", "sponsors", "settings",
            "login", "join", "explore", "notifications", "search",
            "orgs", "users", "apps", "collections", "events",
        ]
        guard !owner.isEmpty, !repo.isEmpty,
              !reservedOwners.contains(owner.lowercased()),
              !repo.lowercased().hasSuffix(".ipa"),
              !repo.lowercased().hasSuffix(".tipa") else {
            return nil
        }
        var repoComponents = URLComponents()
        repoComponents.scheme = "https"
        repoComponents.host = "github.com"
        repoComponents.path = "/\(owner)/\(repo)"
        return repoComponents.url
    }
}

/// One version's own page, pushed from the version
/// history: full release notes (the history row
/// truncates them), date and size, install for this
/// exact version, and copying its download link.
struct LCSourceAppVersionDetailView: View {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    var sourceURL: URL? = nil
    let version: AltStoreSourceAppVersion
    let isLatest: Bool
    var queuedInstall: PendingInstall? = nil
    let onInstall: () -> Void
    var onShowQueued: () -> Void = {}

    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true
    @State private var copied = false

    private var primaryColor: Color? {
        guard dynamicColors else { return nil }
        return app.tintColor ?? source.tintColor
    }

    private var versionTitle: String {
        if let build = version.buildVersion, !build.isEmpty {
            return "\(version.version) (\(build))"
        }
        return version.version
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 14) {
                    SourceIconView(url: app.iconURL, targetPointSize: 64)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.displayName)
                            .font(.headline)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Text(versionTitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if isLatest {
                                Text("lc.sources.detail.latest".loc)
                                    .font(.system(size: 9, weight: .heavy))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Color.green))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                informationSection
                if let notes = version.localizedDescription,
                   !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("lc.sources.detail.whatsNew".loc)
                            .font(.headline)
                        Text(notes)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                Divider()
                VStack(spacing: 12) {
                    LCInstallCapsule(
                        queued: queuedInstall,
                        title: "lc.sources.detail.installVersion".loc,
                        fillColor: primaryColor ?? Color(uiColor: .tertiarySystemFill),
                        textColor: primaryColor == nil ? .accentColor : .white,
                        height: 44,
                        font: .headline.bold(),
                        onTap: {
                            if queuedInstall != nil {
                                onShowQueued()
                            } else {
                                onInstall()
                            }
                        },
                        onRetry: {
                            if let queuedInstall {
                                DataManager.shared.model.retryInstall(id: queuedInstall.id)
                            }
                        }
                    )
                    Button {
                        UIPasteboard.general.string = version.downloadURL.absoluteString
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copied = false
                        }
                    } label: {
                        Label(
                            copied ? "lc.common.copied".loc : "lc.sources.detail.copyDownloadURL".loc,
                            systemImage: copied ? "checkmark" : "doc.on.doc"
                        )
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color(uiColor: .quaternarySystemFill)))
                    }
                    .buttonStyle(BasicButtonStyle())
                }
            }
            .padding()
        }
        .navigationTitle(versionTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var informationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("lc.sources.detail.information".loc)
                .font(.headline)
            if let releaseDate = version.releaseDate {
                informationRow(
                    title: "lc.sources.detail.releaseDate".loc,
                    value: DateFormatter.localizedString(from: releaseDate, dateStyle: .medium, timeStyle: .none)
                )
            }
            if let size = version.size {
                informationRow(
                    title: "lc.sources.detail.size".loc,
                    value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                )
            }
            informationRow(
                title: "lc.sources.detail.source".loc,
                value: LCSourceDisplayAlias.displayName(sourceName: source.name, url: sourceURL)
            )
            informationRow(
                title: "lc.sources.detail.bundleIdentifier".loc,
                value: app.hasSynthesizedBundleIdentifier ? "lc.sources.detail.bundleIdentifierNotProvided".loc : app.bundleIdentifier
            )
        }
    }

    private func informationRow(title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
    }
}
