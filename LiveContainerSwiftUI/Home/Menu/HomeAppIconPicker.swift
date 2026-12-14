//
//  HomeAppIconPicker.swift
//  LiveContainerSwiftUI
//

import PhotosUI
import SwiftUI

/// Lets a photo from the library become an app's icon, from Change
/// Icon in its long-press menu: the photo is cropped to the icon's
/// square first, and the crop gives the app its new icon.
struct HomeAppIconPicker: ViewModifier {
    /// The app whose icon is being changed, while the picker shows.
    @Binding var app: LCAppModel?

    @State private var selection: PhotosPickerItem?
    /// The app the picked photo is for, kept while it is cropped,
    /// after the picker has closed.
    @State private var croppingApp: LCAppModel?
    @State private var cropImage: UIImage?

    func body(content: Content) -> some View {
        content
            .photosPicker(
                isPresented: Binding<Bool>.isPresented(for: $app),
                selection: $selection,
                matching: .images,
                preferredItemEncoding: .current
            )
            .onChange(of: app) {
                // The picker clears `app` as it closes, so the app
                // the photo is for is kept from when it opened.
                if let app {
                    croppingApp = app
                }
            }
            .onChange(of: selection, selectionChanged)
            .fullScreenCover(isPresented: Binding<Bool>.isPresented(for: $cropImage)) {
                if let cropImage {
                    HomeIconCropView(image: cropImage) { cropped in
                        if let croppingApp {
                            HomeAppCustomizationStore.shared.setIcon(cropped, for: croppingApp)
                        }
                        self.cropImage = nil
                        self.croppingApp = nil
                    }
                }
            }
    }

    private func selectionChanged() {
        guard let item = selection, croppingApp != nil else {
            return
        }
        selection = nil
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                return
            }
            cropImage = image
        }
    }
}

extension View {
    /// Shows the photo picker while `app` is set, and makes the photo
    /// picked that app's icon.
    func homeAppIconPicker(app: Binding<LCAppModel?>) -> some View {
        modifier(HomeAppIconPicker(app: app))
    }
}
