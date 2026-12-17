//
//  LCAppBannerView.swift
//  LiveContainerSwiftUI
//

import Foundation
import UIKit

final class LCAppBannerRootView: UIView {
    // Named colors are dynamic proxies that resolve
    // per trait collection at draw time, so hoisting
    // them out of update() changes nothing visually
    // and skips five catalog lookups per update.
    private static let fontColor = UIColor(named: "FontColor") ?? .systemBlue
    private static let badgeColor = UIColor(named: "BadgeColor") ?? .systemOrange
    private static let jitBadgeColor = UIColor(named: "JITBadgeColor") ?? .systemPurple
    private static let bit32BadgeColor = UIColor(named: "32BitBadgeColor") ?? .systemBlue
    private static let bannerBackground = UIColor(named: "AppBannerBG") ?? .secondarySystemBackground

    /// VoiceOver activation (double-tap with VoiceOver
    /// on): launches the app, as a tap does.
    var onActivate: (() -> Void)?

    private(set) var layout: LCAppBannerLayout = .grid

    /// The model most recently passed to update(), so
    /// an asynchronously computed bundle size can
    /// re-render the card's version/size line with the
    /// current signing state when it lands.
    private weak var currentModel: LCAppModel?
    /// Cache key (bundle path + bundle modification
    /// date) of the app currently on display; a size
    /// result is applied only while it still matches,
    /// so a reused cell never shows another app's size.
    private var displayedSizeCacheKey: String?
    /// The model `displayedSizeCacheKey` was taken
    /// for, so the stat behind it runs once per model.
    private var sizeKeyModelID: ObjectIdentifier?

    private let visualBackgroundView = UIView()
    private let iconImageView = UIImageView()
    private let nameLabel = UILabel()
    private let versionLabel = UILabel()
    private let remarkLabel = UILabel()
    private let containerLabel = UILabel()
    private let sharedBadge = LCAppBannerBadgeView(symbolName: "arrowshape.turn.up.left.fill")
    private let jitBadge = LCAppBannerBadgeView(symbolName: "bolt.fill")
    private let lockBadge = LCAppBannerBadgeView(symbolName: "lock.fill")
    private let bit32Badge = LCAppBannerBadgeView(text: "32")
    private let nameSpacer = UIView()
    private let nameStack = UIStackView()
    private let detailStack = UIStackView()

    // Grid layout's own name and badges: the banner's
    // detail stack is a left-aligned column and can't
    // double as the centered grid caption.
    private let gridNameLabel = UILabel()
    private let gridVersionLabel = UILabel()
    private let gridSharedBadge = LCAppBannerBadgeView(symbolName: "arrowshape.turn.up.left.fill")
    private let gridJitBadge = LCAppBannerBadgeView(symbolName: "bolt.fill")
    private let gridLockBadge = LCAppBannerBadgeView(symbolName: "lock.fill")
    private let gridBit32Badge = LCAppBannerBadgeView(text: "32")
    private let gridBadgeStack = UIStackView()

    /// Signing state in the grid layout: a dimmed
    /// icon with a spinner and the progress percentage.
    private let signingOverlayView = UIView()
    private let signingIndicator = UIActivityIndicatorView(style: .medium)
    private let signingPercentLabel = UILabel()

    /// Signing progress in the card layout: a bar
    /// along the card's bottom edge, with the
    /// percentage in the version/size line.
    private let signingProgressView = UIProgressView(progressViewStyle: .default)

    /// 软件更新提醒 badge: the iOS home-screen
    /// badge, pixel-measured 1:1 (shared with
    /// LCDesktop 1.0.41): 25.5pt tall at the 中
    /// icon, 16pt medium white 「1」, red
    /// #FF383D, straddling the icon's top-right
    /// corner with 10.8pt right / 11.2pt top
    /// overhang. Anchored to the icon image
    /// view, so both layouts carry it with no
    /// per-layout placement; its size scales
    /// with the icon.
    private let updateBadgeView = UILabel()

    private var cardConstraints: [NSLayoutConstraint] = []
    private var gridConstraints: [NSLayoutConstraint] = []
    private var badgeConstraints: [NSLayoutConstraint] = []
    /// Icon size the current constraints were built
    /// for, so an 图标大小 change re-lays the cell
    /// even though the layout case is unchanged.
    private var appliedIconSize: CGFloat = 0

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: layout.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Squircle shadow path for the icon: the shadow
        // follows the system corner shape instead of the
        // image alpha, so scrolling never re-renders it.
        let iconFrame = iconImageView.frame
        if !iconFrame.isEmpty {
            iconImageView.layer.shadowPath = UIBezierPath(
                roundedRect: iconImageView.bounds,
                cornerRadius: iconFrame.width * 0.2237
            ).cgPath
        }
    }

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        isOpaque = false
        backgroundColor = .clear
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        clipsToBounds = true

        visualBackgroundView.translatesAutoresizingMaskIntoConstraints = false
        visualBackgroundView.isOpaque = false
        visualBackgroundView.isUserInteractionEnabled = false

        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.contentMode = .scaleAspectFit
        // The guest's own bundle artwork with only the
        // system squircle corner (applied at generation):
        // no crop, no rim, nothing baked in. The soft
        // shadow is the layer's, shaped by the squircle
        // path set in layoutSubviews — the same lift the
        // home screen gives its icons.
        iconImageView.layer.shadowColor = UIColor.black.cgColor
        iconImageView.layer.shadowOpacity = 0.22
        iconImageView.layer.shadowRadius = 2.5
        iconImageView.layer.shadowOffset = CGSize(width: 0, height: 1)
        iconImageView.isAccessibilityElement = false

        configureLabel(nameLabel, font: .systemFont(ofSize: 16, weight: .bold))
        configureLabel(versionLabel, font: .systemFont(ofSize: 12))
        configureLabel(remarkLabel, font: .systemFont(ofSize: 10))
        configureLabel(containerLabel, font: .systemFont(ofSize: 8))

        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)
        nameSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nameSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameStack.translatesAutoresizingMaskIntoConstraints = false
        nameStack.axis = .horizontal
        nameStack.alignment = .center
        nameStack.spacing = 8
        nameStack.addArrangedSubview(nameLabel)
        nameStack.addArrangedSubview(sharedBadge)
        nameStack.addArrangedSubview(jitBadge)
        nameStack.addArrangedSubview(bit32Badge)
        nameStack.addArrangedSubview(lockBadge)
        nameStack.addArrangedSubview(nameSpacer)

        detailStack.translatesAutoresizingMaskIntoConstraints = false
        detailStack.axis = .vertical
        detailStack.alignment = .fill
        detailStack.distribution = .fill
        detailStack.spacing = 1
        detailStack.addArrangedSubview(nameStack)
        detailStack.addArrangedSubview(versionLabel)
        detailStack.addArrangedSubview(remarkLabel)
        detailStack.addArrangedSubview(containerLabel)
        detailStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailStack.isAccessibilityElement = true

        gridNameLabel.translatesAutoresizingMaskIntoConstraints = false
        gridNameLabel.font = .systemFont(ofSize: 12)
        gridNameLabel.textColor = .label
        gridNameLabel.textAlignment = .center
        gridNameLabel.numberOfLines = 2
        gridNameLabel.lineBreakMode = .byTruncatingTail
        gridNameLabel.isAccessibilityElement = false

        // The guest's version under its name, in a
        // smaller secondary line (the card layout
        // already carries version · size there).
        gridVersionLabel.translatesAutoresizingMaskIntoConstraints = false
        gridVersionLabel.font = .systemFont(ofSize: 10)
        gridVersionLabel.textColor = .secondaryLabel
        gridVersionLabel.textAlignment = .center
        gridVersionLabel.numberOfLines = 1
        gridVersionLabel.lineBreakMode = .byTruncatingTail
        gridVersionLabel.isAccessibilityElement = false

        gridBadgeStack.translatesAutoresizingMaskIntoConstraints = false
        gridBadgeStack.axis = .horizontal
        gridBadgeStack.alignment = .center
        gridBadgeStack.spacing = 4
        gridBadgeStack.addArrangedSubview(gridSharedBadge)
        gridBadgeStack.addArrangedSubview(gridJitBadge)
        gridBadgeStack.addArrangedSubview(gridBit32Badge)
        gridBadgeStack.addArrangedSubview(gridLockBadge)
        gridBadgeStack.isAccessibilityElement = false

        signingOverlayView.translatesAutoresizingMaskIntoConstraints = false
        signingOverlayView.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        signingOverlayView.layer.cornerCurve = .continuous
        signingOverlayView.isUserInteractionEnabled = false
        signingOverlayView.isHidden = true
        signingIndicator.translatesAutoresizingMaskIntoConstraints = false
        signingIndicator.color = .white
        signingIndicator.hidesWhenStopped = true
        signingPercentLabel.translatesAutoresizingMaskIntoConstraints = false
        signingPercentLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        signingPercentLabel.textColor = .white
        signingPercentLabel.textAlignment = .center
        signingPercentLabel.isAccessibilityElement = false
        signingOverlayView.addSubview(signingIndicator)
        signingOverlayView.addSubview(signingPercentLabel)

        signingProgressView.translatesAutoresizingMaskIntoConstraints = false
        signingProgressView.trackTintColor = UIColor.label.withAlphaComponent(0.12)
        signingProgressView.isUserInteractionEnabled = false
        signingProgressView.isHidden = true
        signingProgressView.isAccessibilityElement = false

        updateBadgeView.translatesAutoresizingMaskIntoConstraints = false
        updateBadgeView.text = "1"
        updateBadgeView.textAlignment = .center
        updateBadgeView.textColor = .white
        updateBadgeView.backgroundColor = LCAppIconSizeSetting.badgeColor
        updateBadgeView.layer.cornerCurve = .continuous
        updateBadgeView.clipsToBounds = true
        updateBadgeView.isUserInteractionEnabled = false
        updateBadgeView.isHidden = true
        updateBadgeView.isAccessibilityElement = false

        addSubview(visualBackgroundView)
        addSubview(iconImageView)
        addSubview(detailStack)
        addSubview(gridNameLabel)
        addSubview(gridVersionLabel)
        addSubview(gridBadgeStack)
        addSubview(signingOverlayView)
        addSubview(signingProgressView)
        addSubview(updateBadgeView)

        // Always-on: the background fills the cell, the
        // signing overlay hugs the icon with the spinner
        // centered in it and the percentage under it,
        // and the card's progress bar runs along the
        // bottom edge (clipped by the card's corners).
        NSLayoutConstraint.activate([
            visualBackgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            visualBackgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            visualBackgroundView.topAnchor.constraint(equalTo: topAnchor),
            visualBackgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),

            signingOverlayView.leadingAnchor.constraint(equalTo: iconImageView.leadingAnchor),
            signingOverlayView.trailingAnchor.constraint(equalTo: iconImageView.trailingAnchor),
            signingOverlayView.topAnchor.constraint(equalTo: iconImageView.topAnchor),
            signingOverlayView.bottomAnchor.constraint(equalTo: iconImageView.bottomAnchor),
            signingIndicator.centerXAnchor.constraint(equalTo: signingOverlayView.centerXAnchor),
            signingIndicator.centerYAnchor.constraint(equalTo: signingOverlayView.centerYAnchor, constant: -7),
            signingPercentLabel.centerXAnchor.constraint(equalTo: signingOverlayView.centerXAnchor),
            signingPercentLabel.topAnchor.constraint(equalTo: signingIndicator.bottomAnchor, constant: 2),

            signingProgressView.leadingAnchor.constraint(equalTo: leadingAnchor),
            signingProgressView.trailingAnchor.constraint(equalTo: trailingAnchor),
            signingProgressView.bottomAnchor.constraint(equalTo: bottomAnchor),
            signingProgressView.heightAnchor.constraint(equalToConstant: 3)
        ])

        cardConstraints = [
            iconImageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 46),
            iconImageView.heightAnchor.constraint(equalToConstant: 46),

            detailStack.leadingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: 8),
            detailStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            detailStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ]

        applyLayout(.grid)
    }

    /// Switches the cell's arrangement. Constraint
    /// sets are swapped whole. An icon-size change
    /// re-applies the same layout with new metrics.
    func setLayout(_ newLayout: LCAppBannerLayout) {
        guard newLayout != layout || newLayout.iconSize != appliedIconSize else { return }
        applyLayout(newLayout)
    }

    /// Badge metrics for the current layout, from
    /// the pixel-measured iOS spec (shared with
    /// LCDesktop 1.0.41): 26.4pt tall at the 中
    /// icon, scaled with the icon; anchored by
    /// edges — the badge's right edge overhangs
    /// the icon's right edge by 11.3pt (scaled)
    /// and its top edge overhangs the icon's top
    /// by 11.6pt (scaled), so the badge straddles
    /// the corner exactly like the home screen.
    private var badgeHeight: CGFloat {
        LCAppIconSizeSetting.badgeHeight(forIconSize: layout.iconSize)
    }

    private func applyBadgeMetrics() {
        let height = badgeHeight
        let overhangRight = LCAppIconSizeSetting.badgeOverhangRight(forIconSize: layout.iconSize)
        let overhangTop = LCAppIconSizeSetting.badgeOverhangTop(forIconSize: layout.iconSize)
        updateBadgeView.font = .systemFont(
            ofSize: LCAppIconSizeSetting.badgeFontSize(forIconSize: layout.iconSize),
            weight: .regular
        )
        updateBadgeView.layer.cornerRadius = height / 2
        // Capsule width: text plus the measured
        // horizontal padding, never narrower than
        // the height (single digit stays a circle).
        let scale = LCAppIconSizeSetting.scale(forIconSize: layout.iconSize)
        let textWidth = (updateBadgeView.text ?? "1").size(
            withAttributes: [.font: updateBadgeView.font as Any]
        ).width
        let width = max(height, ceil(textWidth) + LCAppIconSizeSetting.badgeHPaddingAtMedium * scale * 2)
        NSLayoutConstraint.deactivate(badgeConstraints)
        badgeConstraints = [
            updateBadgeView.heightAnchor.constraint(equalToConstant: height),
            updateBadgeView.widthAnchor.constraint(equalToConstant: width),
            updateBadgeView.trailingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: overhangRight),
            updateBadgeView.topAnchor.constraint(equalTo: iconImageView.topAnchor, constant: -overhangTop)
        ]
        NSLayoutConstraint.activate(badgeConstraints)
    }

    /// The context-menu preview's visible path:
    /// only the shapes that carry pixels — the
    /// icon, the update badge, the label and the
    /// mini-badge row (the whole card in card
    /// layout). A plain expanded rectangle made
    /// the system fill the content-free padding
    /// with black; shaped paths leave the
    /// wallpaper showing through everywhere else.
    var previewVisiblePath: UIBezierPath {
        layoutIfNeeded()
        let path = UIBezierPath()
        switch layout {
        case .card:
            path.append(UIBezierPath(roundedRect: bounds, cornerRadius: 18))
        case .grid:
            path.append(UIBezierPath(roundedRect: iconImageView.frame, cornerRadius: iconCornerRadius))
            if !gridNameLabel.isHidden {
                path.append(UIBezierPath(rect: gridNameLabel.frame))
            }
            if !gridVersionLabel.isHidden {
                path.append(UIBezierPath(rect: gridVersionLabel.frame))
            }
            if !gridBadgeStack.isHidden {
                path.append(UIBezierPath(rect: gridBadgeStack.frame))
            }
        }
        if !updateBadgeView.isHidden {
            path.append(UIBezierPath(
                roundedRect: updateBadgeView.frame,
                cornerRadius: updateBadgeView.bounds.height / 2
            ))
        }
        return path
    }

    private func applyLayout(_ newLayout: LCAppBannerLayout) {
        layout = newLayout
        appliedIconSize = newLayout.iconSize
        NSLayoutConstraint.deactivate(cardConstraints + gridConstraints)
        gridConstraints = []

        switch newLayout {
        case .card:
            NSLayoutConstraint.activate(cardConstraints)
            layer.cornerRadius = 18
            clipsToBounds = true
            visualBackgroundView.isHidden = false
            detailStack.isHidden = false
            gridNameLabel.isHidden = true
            gridVersionLabel.isHidden = true
            gridBadgeStack.isHidden = true
            isAccessibilityElement = true
            accessibilityTraits = .button
        case .grid:
            let iconSize = newLayout.iconSize
            let scale = LCAppIconSizeSetting.scale(forIconSize: iconSize)
            gridNameLabel.font = .systemFont(ofSize: 12 * scale)
            gridVersionLabel.font = .systemFont(ofSize: 10 * scale)
            gridConstraints = [
                // Headroom = the badge's top
                // overhang: the update badge
                // overhangs the icon's top edge and
                // must never be clipped by the cell
                // (or the row above).
                iconImageView.topAnchor.constraint(equalTo: topAnchor, constant: newLayout.gridHeadroom),
                iconImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
                iconImageView.widthAnchor.constraint(equalToConstant: iconSize),
                iconImageView.heightAnchor.constraint(equalToConstant: iconSize),

                gridNameLabel.topAnchor.constraint(equalTo: iconImageView.bottomAnchor, constant: 5 * scale),
                gridNameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                gridNameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),

                gridVersionLabel.topAnchor.constraint(equalTo: gridNameLabel.bottomAnchor, constant: 1),
                gridVersionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                gridVersionLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),

                gridBadgeStack.topAnchor.constraint(equalTo: gridVersionLabel.bottomAnchor, constant: 3),
                gridBadgeStack.centerXAnchor.constraint(equalTo: centerXAnchor)
            ]
            NSLayoutConstraint.activate(gridConstraints)
            layer.cornerRadius = 0
            clipsToBounds = false
            visualBackgroundView.isHidden = true
            detailStack.isHidden = true
            gridNameLabel.isHidden = false
            gridVersionLabel.isHidden = false
            gridBadgeStack.isHidden = false
            isAccessibilityElement = true
            accessibilityTraits = .button
        }
        signingOverlayView.layer.cornerRadius = iconCornerRadius
        signingOverlayView.clipsToBounds = true
        applyBadgeMetrics()
        // The prepared icon is layout-sized;
        // re-prepare for the new layout.
        preparedIconKey = nil
        applyPreparedIcon()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    /// The system squircle corner radius (0.2237 of
    /// the side), used to shape the signing overlay
    /// and the context-menu preview path to the
    /// icon's corner.
    private var iconCornerRadius: CGFloat {
        layout.iconSize * 0.2237
    }

    /// The icon most recently passed to update(), kept
    /// so a layout switch can re-prepare it at the new
    /// size without another update pass.
    private var currentIcon: UIImage?
    /// Cache key of the prepared icon on display:
    /// source identity, layout size, and scale.
    private var preparedIconKey: String?

    /// Shows `currentIcon` decoded at display size.
    /// Icons arrive larger than they display (and
    /// lazily decoded); preparing once per
    /// icon/layout/scale — the renderer draw decodes
    /// and scales in one pass — leaves the scroll
    /// path with a plain texture. The art is the
    /// guest's own bundle icon with only the system
    /// squircle corner, drawn as-is: no content
    /// crop, no rim, nothing baked in.
    private func applyPreparedIcon() {
        guard let icon = currentIcon else {
            iconImageView.image = nil
            return
        }
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : UIScreen.main.scale
        let key = "v5|\(ObjectIdentifier(icon))|\(layout.iconSize)|\(scale)"
        guard key != preparedIconKey else {
            return
        }
        preparedIconKey = key
        guard icon.cgImage != nil else {
            // Vector/CIImage-backed art (no imageRef)
            // throws in UIKit drawing; normalize to a
            // bitmap, placeholder when unrenderable.
            iconImageView.image = LCIconBitmapImage(icon) ?? LCIconPlaceholderImage()
            return
        }
        let side = layout.iconSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        iconImageView.image = renderer.image { ctx in
            ctx.cgContext.interpolationQuality = .high
            icon.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    private func configureLabel(_ label: UILabel, font: UIFont) {
        label.font = font
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.isAccessibilityElement = false
    }

    func update(
        model: LCAppModel,
        appInfo: LCAppInfo,
        dynamicColors: Bool,
        darkModeIcon: Bool,
        traitCollection: UITraitCollection,
        hasUpdate: Bool = false
    ) {
        // Never an empty UIImage(): it has no imageRef
        // and UIKit/SwiftUI throw when drawing it.
        let icon = appInfo.iconIsDarkIcon(darkModeIcon) ?? LCIconPlaceholderImage()

        currentModel = model
        // The size key costs a stat; take it once per
        // model instead of once per update pass.
        if layout == .card {
            if sizeKeyModelID != ObjectIdentifier(model) {
                sizeKeyModelID = ObjectIdentifier(model)
                displayedSizeCacheKey = Self.sizeCacheKey(for: appInfo)
            }
        } else {
            displayedSizeCacheKey = nil
            sizeKeyModelID = nil
        }

        currentIcon = icon
        applyPreparedIcon()
        // Average color from the prepared (display-size)
        // icon: the 1x1 draw then scales a small image
        // instead of the full-size original. Cached per
        // app after the first extraction either way.
        // A placeholder icon (real one still generating
        // in the background) must not seed the cached
        // banner color with its gray; the icon-ready
        // re-render extracts from the real art.
        let isPlaceholderIcon = icon === LCIconPlaceholderImage()
        let mainColor = isPlaceholderIcon ? Self.fontColor : Self.extractMainHueColor(appInfo: appInfo, icon: iconImageView.image ?? icon, darkModeIcon: darkModeIcon)
        let accentColor = dynamicColors ? mainColor : Self.fontColor
        let textColor = Self.readableTextColor(for: accentColor, traitCollection: traitCollection)
        nameLabel.text = model.displayName
        nameLabel.textColor = .label
        versionLabel.textColor = textColor
        // The card shows name and version/size only;
        // remark and container stay in the
        // accessibility label and the app's settings.
        remarkLabel.text = model.uiRemark
        remarkLabel.textColor = textColor.withAlphaComponent(0.8)
        remarkLabel.isHidden = true
        containerLabel.text = model.uiSelectedContainer?.name ?? "lc.appBanner.noDataFolder".loc
        containerLabel.textColor = textColor
        containerLabel.isHidden = true
        gridNameLabel.text = model.displayName
        gridVersionLabel.text = model.version

        sharedBadge.isHidden = !model.uiIsShared
        sharedBadge.backgroundColor = Self.badgeColor
        jitBadge.isHidden = !model.uiIsJITNeeded || model.uiIs32bit
        jitBadge.backgroundColor = Self.jitBadgeColor
        lockBadge.isHidden = !model.uiIsLocked || model.uiIsHidden
        lockBadge.backgroundColor = Self.badgeColor
        bit32Badge.isHidden = !model.uiIs32bit
        bit32Badge.backgroundColor = Self.bit32BadgeColor
        gridSharedBadge.isHidden = sharedBadge.isHidden
        gridSharedBadge.backgroundColor = Self.badgeColor
        gridJitBadge.isHidden = jitBadge.isHidden
        gridJitBadge.backgroundColor = Self.jitBadgeColor
        gridLockBadge.isHidden = lockBadge.isHidden
        gridLockBadge.backgroundColor = Self.badgeColor
        gridBit32Badge.isHidden = bit32Badge.isHidden
        gridBit32Badge.backgroundColor = Self.bit32BadgeColor
        if case .grid = layout {
            gridBadgeStack.isHidden = gridSharedBadge.isHidden && gridJitBadge.isHidden
                && gridLockBadge.isHidden && gridBit32Badge.isHidden
        }

        visualBackgroundView.backgroundColor = dynamicColors
            ? mainColor.withAlphaComponent(0.5)
            : Self.bannerBackground

        // Signing progress reads at a glance in both
        // layouts: the card gets a progress bar along
        // its bottom edge (percentage in the version
        // line, set by refreshVersionLabel), the grid a
        // dimmed icon with spinner and percentage.
        let isSigning = model.isSigningInProgress
        signingProgressView.isHidden = layout != .card || !isSigning
        signingProgressView.progressTintColor = accentColor
        signingProgressView.setProgress(Float(min(max(model.signProgress, 0), 1)), animated: false)
        signingOverlayView.isHidden = layout != .grid || !isSigning
        signingPercentLabel.text = Self.percentText(model.signProgress)
        if isSigning && layout == .grid {
            signingIndicator.startAnimating()
        } else {
            signingIndicator.stopAnimating()
        }
        accessibilityValue = isSigning ? Self.percentText(model.signProgress) : nil
        updateBadgeView.isHidden = !hasUpdate
        refreshVersionLabel()

        var accessibilityParts = [model.displayName, "\(model.version) - \(model.bundleIdentifier)"]
        if hasUpdate {
            accessibilityParts.append("lc.appBanner.updateAvailable".loc)
        }
        if !model.uiRemark.isEmpty {
            accessibilityParts.append(model.uiRemark)
        }
        accessibilityParts.append(model.uiSelectedContainer?.name ?? "lc.appBanner.noDataFolder".loc)
        detailStack.accessibilityLabel = accessibilityParts.joined(separator: ", ")
        accessibilityLabel = accessibilityParts.joined(separator: ", ")
    }

    /// The card's second line: version · size, or the
    /// signing percentage while signing. The size is
    /// computed off the main thread and cached (see
    /// requestBundleSizeText), so the line shows the
    /// version alone until the size lands.
    private func refreshVersionLabel() {
        guard let model = currentModel else { return }
        if model.isSigningInProgress {
            versionLabel.text = "\("lc.appBanner.signing".loc) \(Self.percentText(model.signProgress))"
            return
        }
        var text = model.version
        if layout == .card,
           let key = displayedSizeCacheKey,
           let bundlePath = model.appInfo.bundlePath() {
            if let sizeText = Self.bundleSizeTextCache[key] {
                text += " · \(sizeText)"
            } else {
                Self.requestBundleSizeText(key: key, bundlePath: bundlePath) { [weak self] _ in
                    guard let self, self.displayedSizeCacheKey == key else { return }
                    self.refreshVersionLabel()
                }
            }
        }
        versionLabel.text = text
    }

    private static func percentText(_ progress: Double) -> String {
        NumberFormatter.localizedString(
            from: NSNumber(value: min(max(progress, 0), 1)),
            number: .percent
        )
    }

    // MARK: - Bundle size (card layout)

    /// Formatted bundle sizes by cache key. Only ever
    /// touched on the main thread: requests come from
    /// update(), results are stored in a main-queue
    /// completion, so no locking is needed.
    private static var bundleSizeTextCache: [String: String] = [:]
    private static var pendingBundleSizeCompletions: [String: [(String) -> Void]] = [:]

    /// Bundle path plus the bundle directory's
    /// modification date: reinstalling or updating an
    /// app replaces the folder, which changes the key
    /// and recomputes the size. One stat per update —
    /// the expensive enumeration happens off-main in
    /// requestBundleSizeText.
    private static func sizeCacheKey(for appInfo: LCAppInfo) -> String? {
        guard let bundlePath = appInfo.bundlePath() else { return nil }
        var modifiedInterval: TimeInterval = 0
        if let attributes = try? FileManager.default.attributesOfItem(atPath: bundlePath),
           let modified = attributes[.modificationDate] as? Date {
            modifiedInterval = modified.timeIntervalSince1970
        }
        return "\(bundlePath)|\(modifiedInterval)"
    }

    private static func requestBundleSizeText(
        key: String,
        bundlePath: String,
        completion: @escaping (String) -> Void
    ) {
        if let cached = bundleSizeTextCache[key] {
            completion(cached)
            return
        }
        if pendingBundleSizeCompletions[key] != nil {
            pendingBundleSizeCompletions[key]?.append(completion)
            return
        }
        pendingBundleSizeCompletions[key] = [completion]
        DispatchQueue.global(qos: .utility).async {
            let sizeText = computeBundleSizeText(atPath: bundlePath)
            DispatchQueue.main.async {
                bundleSizeTextCache[key] = sizeText
                let completions = pendingBundleSizeCompletions.removeValue(forKey: key) ?? []
                completions.forEach { $0(sizeText) }
            }
        }
    }

    private static func computeBundleSizeText(atPath bundlePath: String) -> String {
        var totalSize: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: bundlePath),
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) {
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(
                    forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
                ), values.isRegularFile == true else {
                    continue
                }
                totalSize += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            }
        }
        return ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
    }

    private static func extractMainHueColor(appInfo: LCAppInfo, icon: UIImage, darkModeIcon: Bool) -> UIColor {
        if darkModeIcon, let cachedColor = appInfo.cachedColorDark {
            return cachedColor
        }
        if !darkModeIcon, let cachedColor = appInfo.cachedColor {
            return cachedColor
        }

        guard let cgImage = icon.cgImage else {
            return .clear
        }

        var pixelData = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixelData,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .clear
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        let averageColor = UIColor(
            red: CGFloat(pixelData[0]) / 255,
            green: CGFloat(pixelData[1]) / 255,
            blue: CGFloat(pixelData[2]) / 255,
            alpha: 1
        )
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        averageColor.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)

        let color: UIColor
        if brightness < 0.1 && saturation < 0.1 {
            color = .systemRed
        } else {
            color = UIColor(hue: hue, saturation: saturation, brightness: max(brightness, 0.3), alpha: 1)
        }

        if darkModeIcon {
            appInfo.cachedColorDark = color
        } else {
            appInfo.cachedColor = color
        }
        return color
    }

    private static func readableTextColor(for color: UIColor, traitCollection: UITraitCollection) -> UIColor {
        let resolvedColor = color.resolvedColor(with: traitCollection)
        let systemBackground = UIColor.systemBackground.resolvedColor(with: traitCollection)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        var backgroundRed: CGFloat = 0
        var backgroundGreen: CGFloat = 0
        var backgroundBlue: CGFloat = 0
        var backgroundAlpha: CGFloat = 0
        resolvedColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        systemBackground.getRed(
            &backgroundRed,
            green: &backgroundGreen,
            blue: &backgroundBlue,
            alpha: &backgroundAlpha
        )

        red = 0.5 * red + 0.5 * backgroundRed
        green = 0.5 * green + 0.5 * backgroundGreen
        blue = 0.5 * blue + 0.5 * backgroundBlue
        let brightness = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let offset: CGFloat = brightness < 0.5 ? 0.4 : -0.4
        return UIColor(
            red: min(max(red + offset, 0), 1),
            green: min(max(green + offset, 0), 1),
            blue: min(max(blue + offset, 0), 1),
            alpha: 1
        )
    }
}

private final class LCAppBannerBadgeView: UIView {
    private let contentView: UIView

    convenience init(symbolName: String) {
        let imageView = UIImageView(image: UIImage(
            systemName: symbolName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 8)
        ))
        imageView.tintColor = .white
        imageView.contentMode = .center
        self.init(contentView: imageView)
    }

    convenience init(text: String) {
        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.font = .systemFont(ofSize: 8)
        label.textAlignment = .center
        self.init(contentView: label)
    }

    private init(contentView: UIView) {
        self.contentView = contentView
        super.init(frame: .zero)
        setupView()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private func setupView() {
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 8
        clipsToBounds = true
        isAccessibilityElement = false

        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 16),
            heightAnchor.constraint(equalToConstant: 16),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}
