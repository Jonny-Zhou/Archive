//
//  HomeIconCropViewController.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

/// Crops a picked photo to an app icon: a square with the icon's
/// corners, pinched and dragged under it, as LiveContainer's icon
/// crop does. Done hands back the square at 512 points.
final class HomeIconCropViewController: UIViewController, UIScrollViewDelegate {
    private let image: UIImage
    private let onDone: (UIImage) -> Void
    private let onCancel: () -> Void
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private var cropSide: CGFloat = 0

    init(image: UIImage, onDone: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
        self.image = image
        self.onDone = onDone
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "zc.home.cropIcon".loc
        view.backgroundColor = .black
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "lc.common.done".loc, style: .done, target: self, action: #selector(done))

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
        scrollView.layer.cornerRadius = cropSide * CGFloat(HomeDesign.iconCornerFraction)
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
        hint.text = "zc.home.cropIconHint".loc
        hint.textColor = .white
        hint.font = .systemFont(ofSize: 14)
        hint.textAlignment = .center
        hint.frame = CGRect(x: 0, y: scrollView.frame.maxY + 20, width: view.bounds.width, height: 20)
        view.addSubview(hint)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    @objc private func cancel() {
        onCancel()
    }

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
        onDone(resized)
    }
}

/// The crop over the Home Screen, for the photo picked as an app's
/// icon. Done gives the app the cropped icon and closes; Cancel
/// closes and leaves the app's icon as it was.
struct HomeIconCropView: UIViewControllerRepresentable {
    /// The photo to crop.
    let image: UIImage
    /// Called with the cropped icon when Done is tapped.
    let onDone: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let crop = HomeIconCropViewController(image: image) { cropped in
            onDone(cropped)
            dismiss()
        } onCancel: {
            dismiss()
        }
        let navigation = UINavigationController(rootViewController: crop)
        navigation.modalPresentationStyle = .fullScreen
        return navigation
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
    }
}
