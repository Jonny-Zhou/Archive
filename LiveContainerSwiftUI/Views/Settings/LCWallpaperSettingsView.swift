//
//  LCWallpaperSettingsView.swift
//  LiveContainerSwiftUI
//
//  Settings > Wallpaper: the app list's wallpaper, with a
//  way to choose a photo, a Live Photo, or a video for
//  it, dim it in Dark Mode, or go back to the default
//  look. Ported from zContainer's WallpaperSettingsView /
//  WallpaperPreview / WallpaperPicker (Settings/Wallpaper,
//  Home/Wallpaper), in LC's Form style.
//

import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct LCWallpaperSettingsView: View {
    @ObservedObject private var wallpaper = LCWallpaperStore.shared
    @State private var isChoosing = false

    var body: some View {
        let hasWallpaper = wallpaper.isCustom

        Form {
            Section {
                LCWallpaperPreview()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }

            Section {
                Button("lc.settings.wallpaper.choose".loc) {
                    isChoosing = true
                }
                .disabled(wallpaper.isPreparing)
                if hasWallpaper {
                    Toggle("lc.settings.wallpaper.dim".loc, isOn: $wallpaper.dimsInDarkMode)
                }
            } footer: {
                if hasWallpaper {
                    Text("lc.settings.wallpaper.dimDesc".loc)
                } else {
                    Text("lc.settings.wallpaper.mediaDesc".loc)
                }
            }

            if hasWallpaper, wallpaper.mediaType == .video, !wallpaper.sourceIsLivePhoto {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("lc.settings.wallpaper.videoResolution".loc)
                        Picker(selection: videoResolution) {
                            Text(verbatim: "480P").tag(480)
                            Text(verbatim: "720P").tag(720)
                            Text(verbatim: "1080P").tag(1080)
                        } label: {
                            Text("lc.settings.wallpaper.videoResolution".loc)
                        }
                        .pickerStyle(.segmented)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("lc.settings.wallpaper.videoFPS".loc)
                        // Caps above the source rate would
                        // change nothing (transcoding never
                        // duplicates frames), so they grey
                        // out instead of pretending to work.
                        HStack(spacing: 2) {
                            ForEach([30, 60, 120], id: \.self) { fps in
                                let allowed = fps <= wallpaper.maxSelectableVideoFPS
                                Button {
                                    wallpaper.setVideoFPS(fps)
                                } label: {
                                    Text(verbatim: "\(fps)Hz")
                                        .font(.subheadline)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7)
                                                .fill(wallpaper.videoFPS == fps
                                                      ? Color(UIColor.systemBackground)
                                                      : Color.clear)
                                                .shadow(color: wallpaper.videoFPS == fps ? Color.black.opacity(0.12) : .clear, radius: 2, y: 1)
                                        )
                                        .foregroundStyle(allowed ? Color.primary : Color.secondary.opacity(0.5))
                                }
                                .buttonStyle(.plain)
                                .disabled(!allowed)
                            }
                        }
                        .padding(2)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color(UIColor.tertiarySystemFill)))
                    }
                } footer: {
                    if wallpaper.videoRetranscodeFailed {
                        Text("lc.settings.wallpaper.videoRetranscodeFailed".loc)
                    } else if let effective = wallpaper.effectiveVideoFPS,
                              let source = wallpaper.videoSourceFPS,
                              effective != wallpaper.videoFPS {
                        // The source is slower than the
                        // chosen cap: transcoding keeps its
                        // rate rather than duplicating frames.
                        Text(String(format: "lc.settings.wallpaper.videoEffectiveFPS".loc, source, effective))
                    } else if wallpaper.hasVideoOriginal {
                        Text("lc.settings.wallpaper.videoOptionsDesc".loc)
                    } else {
                        Text("lc.settings.wallpaper.videoOptionsNoOriginalDesc".loc)
                    }
                }
                .disabled(wallpaper.isPreparing)
            }

            if hasWallpaper {
                Section {
                    Button("lc.settings.wallpaper.useDefault".loc) {
                        wallpaper.useDefault()
                    }
                }
            }
        }
        .navigationTitle("lc.settings.wallpaper".loc)
        .navigationBarTitleDisplayMode(.inline)
        .animation(.default, value: hasWallpaper)
        .onAppear {
            wallpaper.reloadIfChanged()
        }
        .lcWallpaperPicker(isPresented: $isChoosing)
    }

    /// The resolution choice, saved and re-transcoded
    /// from the kept original as soon as it changes.
    private var videoResolution: Binding<Int> {
        Binding(
            get: { wallpaper.videoResolution },
            set: { wallpaper.setVideoResolution($0) }
        )
    }

}

/// The wallpaper as the app list shows it, small and in
/// the screen's shape, with a spinner while a new one is
/// being made. A video wallpaper shows its poster frame
/// here (playing it in the preview would cost a second
/// player for a thumbnail), marked with a play badge.
/// With no wallpaper set it shows the default look: a
/// plain grouped background.
struct LCWallpaperPreview: View {
    @ObservedObject private var wallpaper = LCWallpaperStore.shared
    @Environment(\.colorScheme) private var colorScheme

    /// Whether the preview is playing the wallpaper
    /// video. Starts paused on the poster; the play
    /// badge toggles it, and leaving the page pauses.
    @State private var isPlayingPreview = false

    var body: some View {
        let height = Self.height
        let screen = UIScreen.main.bounds.size
        let width = screen.height > 0 ? height * screen.width / screen.height : height / 2
        let isDimmed = wallpaper.isCustom && wallpaper.dimsInDarkMode && colorScheme == .dark

        Group {
            if let image = wallpaper.image {
                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()

                    if let videoURL = wallpaper.videoURL {
                        LCWallpaperPreviewPlayer(url: videoURL, isPlaying: isPlayingPreview)
                    }

                    Color.black
                        .opacity(isDimmed ? LCWallpaperStore.dimming : 0)
                }
            } else {
                Color(UIColor.secondarySystemGroupedBackground)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.title)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: width, height: height)
        .overlay(alignment: .topLeading) {
            // The stored media's pixel size, for every
            // wallpaper kind: photo, Live Photo, video.
            if wallpaper.isCustom, let size = wallpaper.wallpaperPixelSize {
                Text(verbatim: "\(Int(size.width))×\(Int(size.height))")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .padding(8)
            }
        }
        .overlay(alignment: .topTrailing) {
            // Plain video only: a Live Photo badges its
            // resolution alone. The badge shows the
            // source frame rate (what the user picked
            // from), not the transcoded playback rate.
            if wallpaper.mediaType == .video, wallpaper.isCustom,
               !wallpaper.sourceIsLivePhoto,
               let fps = wallpaper.videoSourceFPS {
                Text(verbatim: "\(fps)fps")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .padding(8)
            }
        }
        .overlay(alignment: .bottomLeading) {
            // Selected transcode resolution (plain
            // video only): bottom corners show the
            // chosen档位 against the originals above.
            if wallpaper.mediaType == .video, wallpaper.isCustom,
               !wallpaper.sourceIsLivePhoto {
                Text(verbatim: "\(wallpaper.videoResolution)P")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .padding(8)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if wallpaper.mediaType == .video, wallpaper.isCustom,
               !wallpaper.sourceIsLivePhoto {
                Text(verbatim: "\(wallpaper.videoFPS)Hz")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .padding(8)
            }
        }
        .overlay {
            if wallpaper.mediaType == .video, wallpaper.isCustom {
                Button {
                    isPlayingPreview.toggle()
                } label: {
                    Image(systemName: isPlayingPreview ? "pause.fill" : "play.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                }
            }
        }
        .onDisappear {
            isPlayingPreview = false
        }
        .onChange(of: wallpaper.videoURL) { _ in
            isPlayingPreview = false
        }
        .overlay {
            if wallpaper.isPreparing {
                if let progress = wallpaper.prepareProgress {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                } else {
                    ProgressView()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: height * Self.cornerFraction))
        .overlay {
            RoundedRectangle(cornerRadius: height * Self.cornerFraction)
                .strokeBorder(Color(UIColor.separator), lineWidth: 1)
        }
        .padding(.vertical, 8)
        .animation(LCWallpaperStore.modeChange, value: isDimmed)
        .accessibilityElement()
        .accessibilityLabel("lc.settings.wallpaper.preview".loc)
    }

    /// The preview's height. It's a picture, so it keeps
    /// its size whatever the text size.
    private static let height = 300.0

    /// The preview's corner radius as a fraction of its
    /// height, about the screen's own: an iPhone's rounder
    /// corners, or an iPad's tighter ones, a little rounder
    /// than the real ones so the preview still reads as a
    /// screen at this size.
    private static let cornerFraction = SharedModel.isPhone ? 0.058 : 0.025
}

/// The preview's video: muted and looping while the
/// play badge says so, paused (poster showing through
/// from under it) otherwise. The layer stays invisible
/// until its first frame is ready, so the poster never
/// flashes black.
struct LCWallpaperPreviewPlayer: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool

    func makeUIView(context: Context) -> LCWallpaperPlayerView {
        let view = LCWallpaperPlayerView()
        context.coordinator.attach(to: view, url: url, isPlaying: isPlaying)
        return view
    }

    func updateUIView(_ view: LCWallpaperPlayerView, context: Context) {
        context.coordinator.update(url: url, isPlaying: isPlaying)
    }

    static func dismantleUIView(_ view: LCWallpaperPlayerView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        private weak var view: LCWallpaperPlayerView?
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var url: URL?
        private var isPlaying = false
        private var layerReadyObservation: NSKeyValueObservation?

        func attach(to view: LCWallpaperPlayerView, url: URL, isPlaying: Bool) {
            self.view = view
            update(url: url, isPlaying: isPlaying)
        }

        func update(url: URL, isPlaying: Bool) {
            self.isPlaying = isPlaying
            if url != self.url {
                self.url = url
                load(url)
            }
            applyPlayback()
        }

        func detach() {
            layerReadyObservation?.invalidate()
            layerReadyObservation = nil
            looper = nil
            player?.pause()
            player?.removeAllItems()
            view?.playerLayer.player = nil
            player = nil
            url = nil
        }

        private func load(_ url: URL) {
            guard let view else {
                return
            }
            layerReadyObservation?.invalidate()
            let item = AVPlayerItem(url: url)
            item.preferredMaximumResolution = UIScreen.main.nativeBounds.size
            let player = AVQueuePlayer()
            player.isMuted = true
            player.actionAtItemEnd = .none
            player.automaticallyWaitsToMinimizeStalling = false
            looper = AVPlayerLooper(player: player, templateItem: item)
            self.player = player
            let layer = view.playerLayer
            layer.player = player
            layer.videoGravity = .resizeAspectFill
            layer.isOpaque = true
            layer.opacity = 0
            layerReadyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { observedLayer, _ in
                guard observedLayer.isReadyForDisplay else {
                    return
                }
                DispatchQueue.main.async {
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(0.3)
                    observedLayer.opacity = 1
                    CATransaction.commit()
                }
            }
            applyPlayback()
        }

        private func applyPlayback() {
            if isPlaying {
                player?.play()
            } else {
                player?.pause()
            }
        }
    }
}

/// What a pick from the photo library turned into: a
/// photo's data, or a video file (the picker's temporary
/// copy, for the store to consume and delete) with a
/// Live Photo's still picture when there is one.
enum LCWallpaperPick {
    case image(Data)
    case video(URL, stillData: Data?, isLivePhoto: Bool = false)
}

/// Lets media from the library become the wallpaper, and
/// says so when it can't. The wallpaper is made after the
/// picker closes, in a task of its own, so it's set even
/// if the view that asked goes away. The SwiftUI
/// PhotosPicker on iOS 16 and later; PHPickerViewController
/// before that.
struct LCWallpaperPicker: ViewModifier {
    /// Whether the photo picker shows.
    @Binding var isPresented: Bool

    @ObservedObject private var wallpaper = LCWallpaperStore.shared
    /// Why the last pick couldn't become the wallpaper.
    @State private var failure: String?
    @State private var isShowingFailure = false

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 16.0, *) {
                content.modifier(LCWallpaperPhotosPicker(isPresented: $isPresented, onPick: setWallpaper))
            } else {
                content.sheet(isPresented: $isPresented) {
                    LCWallpaperPHPicker(onPick: setWallpaper)
                }
            }
        }
        .alert("lc.settings.wallpaper.failedTitle".loc, isPresented: $isShowingFailure, presenting: failure) { _ in
            Button("lc.common.ok".loc) { }
        } message: { failure in
            Text(failure)
        }
    }

    private func setWallpaper(_ pick: LCWallpaperPick?) {
        Task { @MainActor in
            do {
                guard let pick else {
                    throw LCWallpaperError.unreadableMedia
                }
                switch pick {
                case .image(let data):
                    try await wallpaper.set(data)
                case .video(let url, let stillData, let isLivePhoto):
                    try await wallpaper.setVideo(from: url, stillData: stillData, isLivePhoto: isLivePhoto)
                }
            } catch {
                failure = error.localizedDescription
                isShowingFailure = true
            }
        }
    }
}

extension View {
    /// Shows the photo picker while `isPresented` is true,
    /// and makes the media picked the wallpaper.
    func lcWallpaperPicker(isPresented: Binding<Bool>) -> some View {
        modifier(LCWallpaperPicker(isPresented: isPresented))
    }
}

/// The iOS 16 and later picker: SwiftUI's PhotosPicker.
@available(iOS 16.0, *)
struct LCWallpaperPhotosPicker: ViewModifier {
    @Binding var isPresented: Bool
    let onPick: (LCWallpaperPick?) -> Void

    @State private var selection: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .photosPicker(
                isPresented: $isPresented,
                selection: $selection,
                matching: .any(of: [.images, .livePhotos, .videos]),
                preferredItemEncoding: .current
            )
            .onChange(of: selection) { _ in
                selectionChanged()
            }
    }

    private func selectionChanged() {
        guard let item = selection else {
            return
        }
        selection = nil
        Task {
            let pick = await LCWallpaperPickLoader.load(item)
            await MainActor.run {
                onPick(pick)
            }
        }
    }
}

/// The iOS 15 picker: PHPickerViewController in a sheet.
struct LCWallpaperPHPicker: UIViewControllerRepresentable {
    let onPick: (LCWallpaperPick?) -> Void

    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .livePhotos, .videos])
        configuration.selectionLimit = 1
        // The original media, not a transcoded copy: the
        // store bounds videos itself.
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, dismiss: { dismiss() })
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onPick: (LCWallpaperPick?) -> Void
        private let dismiss: () -> Void

        init(onPick: @escaping (LCWallpaperPick?) -> Void, dismiss: @escaping () -> Void) {
            self.onPick = onPick
            self.dismiss = dismiss
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            dismiss()
            guard let provider = results.first?.itemProvider else {
                return
            }
            Task { [onPick] in
                let pick = await LCWallpaperPickLoader.load(provider)
                await MainActor.run {
                    onPick(pick)
                }
            }
        }
    }
}

/// Turning a picked item into a wallpaper pick. A Live
/// Photo becomes its paired video plus its still
/// picture; a video becomes its file; anything else is
/// loaded as a photo's data. Files are copied out of the
/// picker's temporary locations as part of loading, since
/// the picker deletes its own copies when loading ends.
/// Nil means the item can't be read.
enum LCWallpaperPickLoader {
    // MARK: - PhotosPicker (iOS 16 and later)

    @available(iOS 16.0, *)
    static func load(_ item: PhotosPickerItem) async -> LCWallpaperPick? {
        if item.supportedContentTypes.contains(.livePhoto) {
            if let livePhoto = try? await item.loadTransferable(type: PHLivePhoto.self),
               let pick = await extract(livePhoto) {
                return pick
            }
            // The paired video couldn't be read; the item
            // as a plain video or picture still can be.
        }
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            if let movie = try? await item.loadTransferable(type: LCWallpaperMovieFile.self) {
                return .video(movie.url, stillData: nil)
            }
            return nil
        }
        if let data = try? await item.loadTransferable(type: Data.self) {
            return .image(data)
        }
        return nil
    }

    // MARK: - PHPicker (iOS 15)

    static func load(_ provider: NSItemProvider) async -> LCWallpaperPick? {
        if provider.hasItemConformingToTypeIdentifier(UTType.livePhoto.identifier) {
            if let livePhoto = await loadLivePhoto(provider),
               let pick = await extract(livePhoto) {
                return pick
            }
            // The paired video couldn't be read; the item
            // as a plain video or picture still can be.
        }
        if let movie = typeIdentifier(in: provider, conformingTo: .movie) {
            return await loadVideo(provider, typeIdentifier: movie)
        }
        return await loadImage(provider)
    }

    private static func loadLivePhoto(_ provider: NSItemProvider) async -> PHLivePhoto? {
        await withCheckedContinuation { continuation in
            provider.loadObject(ofClass: PHLivePhoto.self) { object, _ in
                continuation.resume(returning: object as? PHLivePhoto)
            }
        }
    }

    private static func loadVideo(_ provider: NSItemProvider, typeIdentifier: String) async -> LCWallpaperPick? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                // The picker's file is deleted when this
                // handler returns, so copy it out first.
                let ext = url.pathExtension.lowercased()
                let copy = temporaryFile(extension: ext.isEmpty ? "mov" : ext)
                do {
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: .video(copy, stillData: nil))
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadImage(_ provider: NSItemProvider) async -> LCWallpaperPick? {
        let identifier = typeIdentifier(in: provider, conformingTo: .image) ?? UTType.image.identifier
        return await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in
                continuation.resume(returning: data.map(LCWallpaperPick.image))
            }
        }
    }

    /// The first of the provider's types that conforms to
    /// `type` (a movie's own type, say, rather than the
    /// abstract `UTType.movie`).
    private static func typeIdentifier(in provider: NSItemProvider, conformingTo type: UTType) -> String? {
        provider.registeredTypeIdentifiers.first { identifier in
            UTType(identifier)?.conforms(to: type) == true
        }
    }

    // MARK: - Live Photos

    /// A Live Photo as a wallpaper pick: its paired video
    /// written to a file, and its still picture's data
    /// beside it (nil when the still can't be read; the
    /// video's own frame becomes the poster instead). Nil
    /// when the paired video can't be read.
    private static func extract(_ livePhoto: PHLivePhoto) async -> LCWallpaperPick? {
        let resources = PHAssetResource.assetResources(for: livePhoto)
        guard let paired = resources.first(where: { $0.type == .pairedVideo }) else {
            return nil
        }
        let ext = (paired.originalFilename as NSString).pathExtension.lowercased()
        let destination = temporaryFile(extension: ext.isEmpty ? "mov" : ext)
        let written = await withCheckedContinuation { continuation in
            PHAssetResourceManager.default().writeData(for: paired, toFile: destination, options: nil) { error in
                continuation.resume(returning: error == nil)
            }
        }
        guard written else {
            try? FileManager.default.removeItem(at: destination)
            return nil
        }
        return .video(destination, stillData: await loadStill(resources: resources), isLivePhoto: true)
    }

    private static func loadStill(resources: [PHAssetResource]) async -> Data? {
        guard let photo = resources.first(where: { $0.type == .photo }) else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            var data = Data()
            PHAssetResourceManager.default().requestData(for: photo, options: nil, dataReceivedHandler: { chunk in
                data.append(chunk)
            }, completionHandler: { error in
                continuation.resume(returning: error == nil && !data.isEmpty ? data : nil)
            })
        }
    }

    private static func temporaryFile(extension ext: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("LCWallpaperPick-\(UUID().uuidString).\(ext)")
    }
}

/// A picked video's file, for PhotosPicker: copied out
/// of the picker's temporary location as it's received,
/// since that copy is deleted when loading ends.
@available(iOS 16.0, *)
struct LCWallpaperMovieFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { file in
            SentTransferredFile(file.url)
        } importing: { received in
            let ext = received.file.pathExtension.lowercased()
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("LCWallpaperPick-\(UUID().uuidString).\(ext.isEmpty ? "mov" : ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return Self(url: copy)
        }
    }
}
