//
//  LCWallpaperSettingsView.swift
//  LiveContainerSwiftUI
//
//  Settings > Wallpaper: the app list's wallpaper, with a
//  way to choose a photo for it, dim it in Dark Mode, or
//  go back to the default look. Ported from zContainer's
//  WallpaperSettingsView / WallpaperPreview /
//  WallpaperPicker (Settings/Wallpaper, Home/Wallpaper),
//  in LC's Form style.
//

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct LCWallpaperSettingsView: View {
    @ObservedObject private var wallpaper = LCWallpaperStore.shared
    @State private var isChoosing = false

    var body: some View {
        let hasPhoto = wallpaper.isCustom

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
                if hasPhoto {
                    Toggle("lc.settings.wallpaper.dim".loc, isOn: $wallpaper.dimsInDarkMode)
                }
            } footer: {
                if hasPhoto {
                    Text("lc.settings.wallpaper.dimDesc".loc)
                }
            }

            if hasPhoto {
                Section {
                    Button("lc.settings.wallpaper.useDefault".loc) {
                        wallpaper.useDefault()
                    }
                }
            }
        }
        .navigationTitle("lc.settings.wallpaper".loc)
        .navigationBarTitleDisplayMode(.inline)
        .animation(.default, value: hasPhoto)
        .lcWallpaperPicker(isPresented: $isChoosing)
    }
}

/// The wallpaper as the app list shows it, small and in
/// the screen's shape, with a spinner while a new one is
/// being made. With no photo set it shows the default
/// look: a plain grouped background.
struct LCWallpaperPreview: View {
    @ObservedObject private var wallpaper = LCWallpaperStore.shared
    @Environment(\.colorScheme) private var colorScheme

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
        .overlay {
            if wallpaper.isPreparing {
                ProgressView()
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

/// Lets a photo from the library become the wallpaper, and
/// says so when it can't. The wallpaper is made after the
/// picker closes, in a task of its own, so it's set even
/// if the view that asked goes away. The SwiftUI
/// PhotosPicker on iOS 16 and later; PHPickerViewController
/// before that.
struct LCWallpaperPicker: ViewModifier {
    /// Whether the photo picker shows.
    @Binding var isPresented: Bool

    @ObservedObject private var wallpaper = LCWallpaperStore.shared
    /// Why the last photo couldn't become the wallpaper.
    @State private var failure: String?
    @State private var isShowingFailure = false

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 16.0, *) {
                content.modifier(LCWallpaperPhotosPicker(isPresented: $isPresented, onData: setWallpaper))
            } else {
                content.sheet(isPresented: $isPresented) {
                    LCWallpaperPHPicker(onData: setWallpaper)
                }
            }
        }
        .alert("lc.settings.wallpaper.failedTitle".loc, isPresented: $isShowingFailure, presenting: failure) { _ in
            Button("lc.common.ok".loc) { }
        } message: { failure in
            Text(failure)
        }
    }

    private func setWallpaper(_ data: Data?) {
        Task { @MainActor in
            do {
                guard let data else {
                    throw LCWallpaperError.unreadable
                }
                try await wallpaper.set(data)
            } catch {
                failure = error.localizedDescription
                isShowingFailure = true
            }
        }
    }
}

extension View {
    /// Shows the photo picker while `isPresented` is true,
    /// and makes the photo picked the wallpaper.
    func lcWallpaperPicker(isPresented: Binding<Bool>) -> some View {
        modifier(LCWallpaperPicker(isPresented: isPresented))
    }
}

/// The iOS 16 and later picker: SwiftUI's PhotosPicker.
@available(iOS 16.0, *)
struct LCWallpaperPhotosPicker: ViewModifier {
    @Binding var isPresented: Bool
    let onData: (Data?) -> Void

    @State private var selection: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $isPresented, selection: $selection, matching: .images, preferredItemEncoding: .current)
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
            onData(try? await item.loadTransferable(type: Data.self))
        }
    }
}

/// The iOS 15 picker: PHPickerViewController in a sheet.
struct LCWallpaperPHPicker: UIViewControllerRepresentable {
    let onData: (Data?) -> Void

    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onData: onData, dismiss: { dismiss() })
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onData: (Data?) -> Void
        private let dismiss: () -> Void

        init(onData: @escaping (Data?) -> Void, dismiss: @escaping () -> Void) {
            self.onData = onData
            self.dismiss = dismiss
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            dismiss()
            guard let provider = results.first?.itemProvider else {
                return
            }
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [onData] data, _ in
                DispatchQueue.main.async {
                    onData(data)
                }
            }
        }
    }
}
