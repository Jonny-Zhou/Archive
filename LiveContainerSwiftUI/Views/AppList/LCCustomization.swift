//
//  LCCustomization.swift
//  LiveContainerSwiftUI
//
//  Custom app name / icon for the App tab. Stored in the app-group
//  defaults (names) and Documents/LCCustomIcons (icons), keyed by
//  the same app key folders use. Guest bundles are never touched.
//

import SwiftUI
import UIKit
import PhotosUI

final class LCCustomizationStore: ObservableObject {
    static let shared = LCCustomizationStore()

    @Published private(set) var names: [String: String] = [:]
    @Published private(set) var revision = 0
    private var iconCache: [String: UIImage] = [:]

    private static let defaultsKey = "LCAppCustomNamesV1"

    private init() {
        if let data = LCUtils.appGroupUserDefault.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            names = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(names) {
            LCUtils.appGroupUserDefault.set(data, forKey: Self.defaultsKey)
        }
        revision += 1
    }

    func customName(for app: LCAppModel) -> String? {
        guard let key = LCFolderStore.appKey(for: app) else { return nil }
        let name = names[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name?.isEmpty == false) ? name : nil
    }

    func setName(_ name: String?, for app: LCAppModel) {
        guard let key = LCFolderStore.appKey(for: app) else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        names[key] = (trimmed?.isEmpty == false) ? trimmed : nil
        save()
    }

    private func iconURL(forKey key: String) -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LCCustomIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = key.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return dir.appendingPathComponent(safe + ".png")
    }

    func customIcon(for app: LCAppModel) -> UIImage? {
        guard let key = LCFolderStore.appKey(for: app) else { return nil }
        if let cached = iconCache[key] { return cached }
        guard let image = UIImage(contentsOfFile: iconURL(forKey: key).path) else { return nil }
        iconCache[key] = image
        return image
    }

    func setIcon(_ image: UIImage?, for app: LCAppModel) {
        guard let key = LCFolderStore.appKey(for: app) else { return }
        let url = iconURL(forKey: key)
        if let image, let data = image.pngData() {
            try? data.write(to: url)
            iconCache[key] = image
        } else {
            try? FileManager.default.removeItem(at: url)
            iconCache[key] = nil
        }
        revision += 1
    }

    func hasCustomization(for app: LCAppModel) -> Bool {
        customName(for: app) != nil || customIcon(for: app) != nil
    }

    func reset(for app: LCAppModel) {
        setName(nil, for: app)
        setIcon(nil, for: app)
    }
}

extension LCAppModel {
    /// Custom icon if set, otherwise the bundle icon.
    func displayIcon(darkModeIcon: Bool) -> UIImage {
        LCCustomizationStore.shared.customIcon(for: self)
            ?? appInfo.iconIsDarkIcon(darkModeIcon) ?? UIImage()
    }
}

// MARK: - Menu + presentation

enum LCCustomizationUI {
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var vc = scenes.flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }

    static func menuActions(for app: LCAppModel) -> [UIMenuElement] {
        var actions: [UIMenuElement] = [
            UIAction(title: "修改名称", image: UIImage(systemName: "pencil")) { _ in
                rename(app)
            },
            UIAction(title: "更换图标", image: UIImage(systemName: "photo")) { _ in
                changeIcon(app)
            },
        ]
        if LCCustomizationStore.shared.hasCustomization(for: app) {
            actions.append(UIAction(title: "恢复默认名称和图标",
                                    image: UIImage(systemName: "arrow.uturn.backward")) { _ in
                LCCustomizationStore.shared.reset(for: app)
            })
        }
        return actions
    }

    private static func rename(_ app: LCAppModel) {
        guard let presenter = topViewController() else { return }
        let alert = UIAlertController(title: "修改名称", message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = app.displayName
            tf.placeholder = app.appInfo.displayName()
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            LCCustomizationStore.shared.setName(alert.textFields?.first?.text, for: app)
        })
        presenter.present(alert, animated: true)
    }

    private static func changeIcon(_ app: LCAppModel) {
        guard let presenter = topViewController() else { return }
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        let delegate = IconPickerDelegate(app: app)
        picker.delegate = delegate
        // Keep the delegate alive until picking finishes.
        objc_setAssociatedObject(picker, "lcIconDelegate", delegate, .OBJC_ASSOCIATION_RETAIN)
        presenter.present(picker, animated: true)
    }
}

private final class IconPickerDelegate: NSObject, PHPickerViewControllerDelegate {
    let app: LCAppModel
    init(app: LCAppModel) { self.app = app }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) { [app] in
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else { return }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                guard let image = object as? UIImage else { return }
                DispatchQueue.main.async {
                    guard let presenter = LCCustomizationUI.topViewController() else { return }
                    let crop = LCIconCropViewController(image: image) { cropped in
                        LCCustomizationStore.shared.setIcon(cropped, for: app)
                    }
                    let nav = UINavigationController(rootViewController: crop)
                    nav.modalPresentationStyle = .fullScreen
                    presenter.present(nav, animated: true)
                }
            }
        }
    }
}

/// Square crop with pinch zoom + drag pan, live rounded-icon preview.
final class LCIconCropViewController: UIViewController, UIScrollViewDelegate {
    private let image: UIImage
    private let onDone: (UIImage) -> Void
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private var cropSide: CGFloat = 0

    init(image: UIImage, onDone: @escaping (UIImage) -> Void) {
        self.image = image
        self.onDone = onDone
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "裁剪图标"
        view.backgroundColor = .black
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "完成", style: .done, target: self, action: #selector(done))

        cropSide = min(view.bounds.width, view.bounds.height) - 48
        scrollView.frame = CGRect(x: (view.bounds.width - cropSide) / 2,
                                  y: (view.bounds.height - cropSide) / 2,
                                  width: cropSide, height: cropSide)
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 6
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.clipsToBounds = true
        scrollView.layer.cornerRadius = cropSide * 0.2237
        scrollView.layer.borderWidth = 1
        scrollView.layer.borderColor = UIColor.white.withAlphaComponent(0.6).cgColor
        view.addSubview(scrollView)

        // Aspect-fill the crop square at zoom 1.
        let scale = max(cropSide / image.size.width, cropSide / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        imageView.image = image
        imageView.frame = CGRect(origin: .zero, size: size)
        scrollView.addSubview(imageView)
        scrollView.contentSize = size
        scrollView.contentOffset = CGPoint(x: (size.width - cropSide) / 2,
                                           y: (size.height - cropSide) / 2)

        let hint = UILabel()
        hint.text = "双指缩放，拖动调整位置"
        hint.textColor = .white
        hint.font = .systemFont(ofSize: 14)
        hint.textAlignment = .center
        hint.frame = CGRect(x: 0, y: scrollView.frame.maxY + 20, width: view.bounds.width, height: 20)
        view.addSubview(hint)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func cancel() { dismiss(animated: true) }

    @objc private func done() {
        // Map the visible square back to image coordinates.
        let zoom = scrollView.zoomScale
        let scale = max(cropSide / image.size.width, cropSide / image.size.height) * zoom
        let rect = CGRect(x: scrollView.contentOffset.x / scale,
                          y: scrollView.contentOffset.y / scale,
                          width: cropSide / scale, height: cropSide / scale)
        var output = image
        if let cg = image.cgImage,
           let cropped = cg.cropping(to: CGRect(
               x: rect.origin.x * image.scale, y: rect.origin.y * image.scale,
               width: rect.width * image.scale, height: rect.height * image.scale)) {
            output = UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
        }
        // Normalize to 512x512.
        let target = CGSize(width: 512, height: 512)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in output.draw(in: CGRect(origin: .zero, size: target)) }
        dismiss(animated: true) { [onDone] in onDone(resized) }
    }
}


/// Tracks the in-flight drag so the source card can
/// fade while its preview follows the finger (Jonny
/// 2026-12-13: the system snapshot of a glass card
/// renders as a black block, and the original card
/// stayed put — both read as broken).
final class LCDragState: ObservableObject {
    static let shared = LCDragState()
    @Published var draggingID: String? = nil
}

/// Drag-to-reorder (iOS 16+); no-op on older systems.
///
/// The drag preview is a purpose-built opaque card
/// (icon tint composited over the system background,
/// the same treatment as the long-press snapshot),
/// never the glass snapshot that renders black.
/// While dragging, the source card fades to 25% and
/// hovering another card live-reorders: the dragged
/// item moves before the hovered one and the rest
/// shift with animation, so the result is visible
/// before the finger lifts. Folders highlight when
/// an app hovers them and take the app on drop.
struct ReorderDragModifier<Preview: View>: ViewModifier {
    let payload: String
    let preview: () -> Preview
    /// Live reorder on hover-enter (apps move before
    /// the hovered card; folders move before folders).
    var onHover: ((String) -> Void)? = nil
    /// Highlight while an app (not a folder) hovers:
    /// folder targets only.
    var highlightOnAppHover: Bool = false
    let onDrop: (String) -> Void

    @State private var targeted = false
    @ObservedObject private var dragState = LCDragState.shared

    private var isDragSource: Bool { dragState.draggingID == payload }
    private var showHighlight: Bool {
        guard highlightOnAppHover, targeted,
              let dragging = dragState.draggingID,
              dragging != payload,
              !dragging.hasPrefix("folder:") else { return false }
        return true
    }

    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .opacity(isDragSource ? 0.25 : 1)
                .overlay {
                    if showHighlight {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.accentColor, lineWidth: 2.5)
                    }
                }
                .draggable(payload) {
                    preview()
                        .onAppear { LCDragState.shared.draggingID = payload }
                        .onDisappear {
                            if LCDragState.shared.draggingID == payload {
                                LCDragState.shared.draggingID = nil
                            }
                        }
                }
                .dropDestination(for: String.self, action: { items, _ in
                    guard let dragged = items.first, !dragged.isEmpty else { return false }
                    onDrop(dragged)
                    return true
                }, isTargeted: { targeted = $0 })
                .onChange(of: targeted) { isTargeted in
                    guard isTargeted,
                          let dragging = LCDragState.shared.draggingID,
                          dragging != payload else { return }
                    onHover?(dragging)
                }
        } else {
            content
        }
    }
}

/// Opaque drag preview for an app card: icon, name
/// and version on the icon's tint composited over
/// the system background, so it reads as the card
/// itself following the finger.
struct LCAppDragPreview: View {
    let app: LCAppModel
    var darkModeIcon: Bool = false

    var body: some View {
        let icon = app.displayIcon(darkModeIcon: darkModeIcon)
        let tint = LCAppBannerRootView.extractMainHueColor(appInfo: app.appInfo, icon: icon, darkModeIcon: darkModeIcon)
        let background = Color(uiColor: tint.withAlphaComponent(0.35).lcCompositedOverSystemBackground(traitCollection: UITraitCollection.current))
        HStack(spacing: 10) {
            Image(uiImage: icon)
                .resizable()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(app.version)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(width: 190, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Opaque drag preview for a folder card.
struct LCFolderDragPreview: View {
    let folder: LCFolder
    let previewApps: [LCAppModel]
    let appCount: Int
    var darkModeIcon: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemBackground))
                if let first = previewApps.first {
                    Image(uiImage: first.displayIcon(darkModeIcon: darkModeIcon))
                        .resizable()
                        .frame(width: 30, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text("\(appCount)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 190, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
