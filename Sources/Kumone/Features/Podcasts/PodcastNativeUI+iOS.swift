#if os(iOS)
// UIKit pieces the ported podcast pages need: the native shelf/card/state
// views the upstream app draws with, reduced to what the 播客 pages use.
// All of it is adapted from the upstream project, not redesigned.
import Combine
import SwiftUI
import UIKit

// MARK: - Theme tokens (UIKit twins of DesignSystem/Theme.swift)

enum NativeTheme {
    static let accent = UIColor(red: 0.925, green: 0.286, blue: 0.286, alpha: 1) // #EC4949
    static let accentDeep = UIColor(red: 0.788, green: 0.161, blue: 0.161, alpha: 1) // #C92929
    static let accentGradientStart = UIColor(red: 0.973, green: 0.357, blue: 0.357, alpha: 1)
}

// MARK: - Observation helpers

typealias CancellableBag = Set<AnyCancellable>

extension Publisher where Failure == Never {
    /// Delivers synchronously when already on the main thread (the common
    /// case for `@Published` on `@MainActor` services), otherwise hops to it.
    func sinkOnMain(_ handler: @escaping @MainActor (Output) -> Void) -> AnyCancellable {
        sink { value in
            if Thread.isMainThread {
                MainActor.assumeIsolated { handler(value) }
            } else {
                DispatchQueue.main.async { handler(value) }
            }
        }
    }
}

/// Observes several models as one: many `objectWillChange` events in a frame
/// render once, on the next run loop.
func coalescedChanges<each O: ObservableObject>(
    of objects: repeat each O,
    handler: @escaping @MainActor () -> Void
) -> AnyCancellable {
    var publishers: [AnyPublisher<Void, Never>] = []
    for object in repeat each objects {
        publishers.append(object.objectWillChange.map { _ in () }.eraseToAnyPublisher())
    }
    var scheduled = false
    return Publishers.MergeMany(publishers).sink { _ in
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async {
            scheduled = false
            MainActor.assumeIsolated { handler() }
        }
    }
}

// MARK: - Layout helpers

extension UIView {
    /// Adds `subview` and pins its edges to this view with Auto Layout.
    @discardableResult
    func addPinnedSubview(_ subview: UIView, insets: UIEdgeInsets = .zero) -> [NSLayoutConstraint] {
        subview.translatesAutoresizingMaskIntoConstraints = false
        addSubview(subview)
        let constraints = [
            subview.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            subview.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
            subview.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            subview.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
        ]
        NSLayoutConstraint.activate(constraints)
        return constraints
    }
}

extension UIViewController {
    /// Tells the navigation and tab bars which scroll view runs under them,
    /// for pages whose main scroll view is a subview rather than `view`.
    func adoptContentScrollView(_ scrollView: UIScrollView) {
        setContentScrollView(scrollView, for: .top)
        setContentScrollView(scrollView, for: .bottom)
    }

    /// The controller currently on top of this one's presentation chain.
    var topmostPresented: UIViewController {
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// Shares `url` from `source` (a popover anchor on iPad).
    func presentShare(_ url: URL?, from source: UIView?) {
        guard let url else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController,
           let anchor = source ?? view {
            popover.sourceView = anchor
            popover.sourceRect = anchor.bounds
        }
        topmostPresented.present(activity, animated: true)
    }

    /// The app's own sign-in sheet, hosted over this controller.
    func presentLoginSheet() {
        let sheet = LoginSheet()
            .environmentObject(AccountStore.shared)
            .environmentObject(ToastCenter.shared)
        let controller = UIHostingController(rootView: sheet)
        controller.view.backgroundColor = .clear
        if let presentation = controller.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        topmostPresented.present(controller, animated: true)
    }
}

extension UILabel {
    /// A label in a fixed font.
    static func make(_ text: String = "", font: UIFont, color: UIColor = .label, lines: Int = 1,
                     alignment: NSTextAlignment = .natural) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.textColor = color
        label.numberOfLines = lines
        label.textAlignment = alignment
        return label
    }

    /// A label in a Dynamic Type text style that follows the content size.
    static func make(_ text: String = "", style: UIFont.TextStyle, color: UIColor = .label, lines: Int = 1,
                     alignment: NSTextAlignment = .natural) -> UILabel {
        let label = make(text, font: .preferredFont(forTextStyle: style), color: color, lines: lines,
                         alignment: alignment)
        label.adjustsFontForContentSizeCategory = true
        return label
    }
}

// MARK: - Layout building blocks

enum BrowseLayout {
    static let headerKind = UICollectionView.elementKindSectionHeader
    static let footerKind = UICollectionView.elementKindSectionFooter

    static func isCompact(_ traits: UITraitCollection) -> Bool {
        func sizeClass(_ value: UIUserInterfaceSizeClass) -> UserInterfaceSizeClass? {
            switch value {
            case .compact: return .compact
            case .regular: return .regular
            default: return nil
            }
        }
        return LayoutSizeClass.isCompact(horizontal: sizeClass(traits.horizontalSizeClass),
                                         vertical: sizeClass(traits.verticalSizeClass),
                                         fallback: UIDevice.current.userInterfaceIdiom == .phone)
    }

    static func header(height: CGFloat = 30, pinned: Bool = false) -> NSCollectionLayoutBoundarySupplementaryItem {
        let item = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(height)),
            elementKind: headerKind, alignment: .top)
        item.pinToVisibleBounds = pinned
        return item
    }

    /// The blank space under a shelf's last line of card text plus the next
    /// header's space above its glyphs.
    static let opticalTextTrim: CGFloat = 8

    /// `interSectionSpacing` for pages of shelves sized to their text (no
    /// bottom padding): the section spacing less the optical trim, so the
    /// visible gap from a shelf's last text line to the next title is
    /// `Theme.Layout.sectionSpacing`.
    static var textShelfSectionSpacing: CGFloat { Theme.Layout.sectionSpacing - opticalTextTrim }

    static func shelf(itemWidth: CGFloat, height: CGFloat, spacing: CGFloat = 16,
                      inset: CGFloat = Theme.Layout.contentInset, verticalPadding: CGFloat = 6,
                      hasHeader: Bool = true, headerSpacing: CGFloat = Theme.Layout.sectionHeaderSpacing)
        -> NSCollectionLayoutSection {
        let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(itemWidth), heightDimension: .absolute(height)),
            subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .continuous
        section.interGroupSpacing = spacing
        section.contentInsets = NSDirectionalEdgeInsets(
            top: (hasHeader ? headerSpacing : 0) + verticalPadding, leading: inset,
            bottom: verticalPadding, trailing: inset)
        if hasHeader { section.boundarySupplementaryItems = [header()] }
        return section
    }

    /// A card grid; `itemHeight` gets the column width.
    static func grid(environment: NSCollectionLayoutEnvironment, minColumn: CGFloat = Theme.Layout.cardSize,
                     maxColumn: CGFloat = Theme.Layout.cardSize + 40,
                     inset: CGFloat = Theme.Layout.contentInset,
                     compactSpacing: (column: CGFloat, row: CGFloat) = (16, 20),
                     regularSpacing: (column: CGFloat, row: CGFloat) = (20, 24),
                     forceAdaptive: Bool = false,
                     itemHeight: (_ columnWidth: CGFloat, _ compact: Bool) -> CGFloat) -> NSCollectionLayoutSection {
        let compact = !forceAdaptive && isCompact(environment.traitCollection)
        let width = environment.container.effectiveContentSize.width - 2 * inset
        let spacing = compact ? compactSpacing : regularSpacing
        let count: Int
        let column: CGFloat
        if compact {
            count = 2
            column = floor((width - spacing.column) / 2)
        } else {
            count = max(1, Int((width + spacing.column) / (minColumn + spacing.column)))
            column = floor(min(maxColumn, (width - CGFloat(count - 1) * spacing.column) / CGFloat(count)))
        }
        let height = itemHeight(column, compact)
        let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
            widthDimension: .absolute(column), heightDimension: .absolute(height)))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)),
            subitem: item, count: count)
        group.interItemSpacing = .fixed(spacing.column)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = spacing.row
        section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset)
        return section
    }

    /// One full-width item of `height` (headers, chips, states).
    static func single(height: NSCollectionLayoutDimension, insets: NSDirectionalEdgeInsets = .zero)
        -> NSCollectionLayoutSection {
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: height)
        let item = NSCollectionLayoutItem(layoutSize: size)
        let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.contentInsets = insets
        return section
    }
}

// MARK: - Page metrics

/// Shared page metrics for the browse pages.
@MainActor
enum IOSPageMetrics {
    /// The clearance the shells already inset for the tab bar and mini player.
    static var playerClearance: CGFloat {
        if #available(iOS 26.0, *) { return Theme.Layout.scrollBreathingMargin }
        return Theme.Layout.FloatingChrome.extraPadding
    }

    /// Fills `view` vertically and its safe area horizontally, so sideways
    /// shelves clip at the content edge in landscape / on iPhone Duo.
    static func pinHorizontallyToSafeArea(_ scrollView: UIScrollView, in view: UIView) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}

// MARK: - Section header

final class SectionHeaderView: UICollectionReusableView {
    static let reuseIdentifier = "SectionHeaderView"
    static var titleFont: UIFont {
        let base = UIFont.preferredFont(forTextStyle: .title2)
        return UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .systemFont(ofSize: base.pointSize, weight: .semibold))
    }

    private let titleButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let chevron = UIImageView()
    private var action: (() -> Void)?
    /// Horizontal inset of the title (the section's own inset when the header
    /// spans the full width).
    var horizontalInset: CGFloat = 0 { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        chevron.image = UIImage(systemName: "chevron.right",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        chevron.tintColor = .tertiaryLabel
        addSubview(titleLabel)
        addSubview(chevron)
        titleButton.addAction(UIAction { [weak self] _ in self?.action?() }, for: .primaryActionTriggered)
        addSubview(titleButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, action: (() -> Void)? = nil) {
        titleLabel.text = title
        titleLabel.font = Self.titleFont
        self.action = action
        chevron.isHidden = action == nil
        titleButton.isHidden = action == nil
        titleButton.accessibilityLabel = title
        titleLabel.accessibilityTraits = .header
        setNeedsLayout()
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                          verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
        CGSize(width: targetSize.width, height: ceil(titleLabel.font?.lineHeight ?? 28) + 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let maxTitle = bounds.width - 2 * horizontalInset - (chevron.isHidden ? 0 : 20)
        let titleSize = titleLabel.sizeThatFits(CGSize(width: maxTitle, height: bounds.height))
        titleLabel.frame = CGRect(x: horizontalInset, y: (bounds.height - titleSize.height) / 2,
                                  width: min(titleSize.width, maxTitle), height: titleSize.height)
        let chevronSize = chevron.intrinsicContentSize
        chevron.frame = CGRect(x: titleLabel.frame.maxX + 4, y: titleLabel.frame.midY - chevronSize.height / 2 + 1,
                               width: chevronSize.width, height: chevronSize.height)
        titleButton.frame = CGRect(x: horizontalInset, y: 0, width: chevron.frame.maxX - horizontalInset,
                                   height: bounds.height)
    }
}

// MARK: - Shimmer

final class ShimmerView: UIView {
    private let band = CAGradientLayer()

    init(cornerRadius: CGFloat = Theme.Radius.standard) {
        super.init(frame: .zero)
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        clipsToBounds = true
        backgroundColor = UIColor { traits in
            let fill = UIColor.quaternaryLabel.resolvedColor(with: traits)
            return fill.withAlphaComponent(fill.cgColor.alpha * 0.5)
        }
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(band)
        updateBand()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateBand()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        band.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.6, height: bounds.height)
        CATransaction.commit()
    }

    private func updateBand() {
        let shine = UIColor.label.withAlphaComponent(0.08).resolvedColor(with: traitCollection).cgColor
        band.colors = [UIColor.clear.cgColor, shine, UIColor.clear.cgColor]
    }
}

// MARK: - States

final class StateMessageView: UIView {
    enum Kind {
        case error(message: String, retry: () -> Void)
        case empty(symbol: String, title: String, subtitle: String?)
        case prompt(symbol: String, symbolSize: CGFloat, title: String, subtitle: String?, button: String, action: () -> Void)
        case loading
    }

    init(_ kind: Kind) {
        super.init(frame: .zero)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        func icon(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular) -> UIImageView {
            let view = UIImageView(image: UIImage(systemName: name, withConfiguration:
                UIImage.SymbolConfiguration(pointSize: size, weight: weight)))
            view.tintColor = .tertiaryLabel
            return view
        }
        func label(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
            UILabel.make(text, style: style, color: color, lines: 0, alignment: .center)
        }
        func button(_ title: String, action: @escaping () -> Void) -> UIButton {
            var configuration = UIButton.Configuration.borderedProminent()
            configuration.title = title
            configuration.baseBackgroundColor = NativeTheme.accent
            configuration.cornerStyle = .medium
            return UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        }
        switch kind {
        case .loading:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            stack.addArrangedSubview(spinner)
        case .error(let message, let retry):
            stack.addArrangedSubview(icon("wifi.exclamationmark", size: 40))
            stack.addArrangedSubview(label(String(localized: "加载失败"), style: .headline, color: .label))
            stack.addArrangedSubview(label(message, style: .subheadline, color: .secondaryLabel))
            stack.addArrangedSubview(button(String(localized: "重试"), action: retry))
        case .empty(let symbol, let title, let subtitle):
            stack.addArrangedSubview(icon(symbol, size: 40))
            stack.addArrangedSubview(label(title, style: .headline, color: .label))
            if let subtitle { stack.addArrangedSubview(label(subtitle, style: .subheadline, color: .secondaryLabel)) }
        case .prompt(let symbol, let symbolSize, let title, let subtitle, let buttonTitle, let action):
            stack.spacing = 16
            stack.addArrangedSubview(icon(symbol, size: symbolSize, weight: .light))
            stack.addArrangedSubview(label(title, style: .headline, color: .label))
            if let subtitle { stack.addArrangedSubview(label(subtitle, style: .subheadline, color: .secondaryLabel)) }
            stack.addArrangedSubview(button(buttonTitle, action: action))
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 40),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// A collection cell showing a `StateMessageView`.
final class StateMessageCell: UICollectionViewCell {
    static let reuseIdentifier = "StateMessageCell"
    private var state: StateMessageView?

    func show(_ kind: StateMessageView.Kind) {
        state?.removeFromSuperview()
        let view = StateMessageView(kind)
        contentView.addPinnedSubview(view)
        state = view
    }
}

// MARK: - Capsule buttons

/// The accent-gradient capsule with a white symbol and semibold title, with
/// the 0.9-scale press feedback.
final class GradientCapsuleButton: UIControl {
    private let gradient = CAGradientLayer()
    private let icon = UIImageView()
    private let label = UILabel()
    private let padding: UIEdgeInsets
    private let iconGap: CGFloat
    var fillsWidth = false

    init(title: String, symbol: String?, fontSize: CGFloat = 13, horizontalPadding: CGFloat = 18,
         verticalPadding: CGFloat = 8, shadowRadius: CGFloat = 6, shadowY: CGFloat = 2, shadowOpacity: Float = 0.3) {
        padding = UIEdgeInsets(top: verticalPadding, left: horizontalPadding, bottom: verticalPadding, right: horizontalPadding)
        iconGap = symbol == nil ? 0 : 6
        super.init(frame: .zero)
        gradient.colors = [NativeTheme.accentGradientStart.cgColor, NativeTheme.accentDeep.cgColor]
        gradient.startPoint = .zero
        gradient.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(gradient)
        layer.shadowColor = NativeTheme.accent.cgColor
        layer.shadowOpacity = shadowOpacity
        layer.shadowRadius = shadowRadius
        layer.shadowOffset = CGSize(width: 0, height: shadowY)
        if let symbol {
            icon.image = UIImage(systemName: symbol, withConfiguration:
                UIImage.SymbolConfiguration(pointSize: fontSize, weight: .semibold))
            icon.tintColor = .white
            addSubview(icon)
        }
        label.text = title
        label.font = .systemFont(ofSize: fontSize, weight: .semibold)
        label.textColor = .white
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        let text = label.intrinsicContentSize
        let iconWidth = icon.image?.size.width ?? 0
        return CGSize(width: padding.left + iconWidth + iconGap + ceil(text.width) + padding.right,
                      height: padding.top + ceil(text.height) + padding.bottom)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        gradient.cornerRadius = bounds.height / 2
        layer.cornerRadius = bounds.height / 2
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2).cgPath
        CATransaction.commit()
        let text = label.intrinsicContentSize
        let iconSize = icon.image?.size ?? .zero
        let content = iconSize.width + iconGap + ceil(text.width)
        var x = ((bounds.width - content) / 2).rounded()
        icon.frame = CGRect(x: x, y: (bounds.height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
        x += iconSize.width + iconGap
        let labelWidth = min(ceil(text.width), bounds.width - padding.left - padding.right)
        label.frame = CGRect(x: max(x, padding.left), y: (bounds.height - text.height) / 2, width: labelWidth,
                             height: ceil(text.height))
    }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { animatePress(isHighlighted) } }
    }

    override var isEnabled: Bool {
        didSet { alpha = isEnabled ? 1 : 0.5 }
    }

    /// `PressableButtonStyle`: 0.9 scale, 70% opacity.
    private func animatePress(_ pressed: Bool) {
        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.transform = pressed ? CGAffineTransform(scaleX: 0.9, y: 0.9) : .identity
            self.alpha = pressed ? 0.7 : (self.isEnabled ? 1 : 0.5)
        }
    }
}

/// A capsule (title + symbol) or circle (symbol) on `.primary.opacity(0.06)`.
final class SoftCapsuleButton: UIControl {
    private let icon = UIImageView()
    private let label = UILabel()
    private let side: CGFloat?
    private var symbolSize: CGFloat

    init(symbol: String, side: CGFloat = 38, symbolSize: CGFloat = 14, label accessibility: String? = nil) {
        self.side = side
        self.symbolSize = symbolSize
        super.init(frame: .zero)
        setup()
        set(symbol: symbol)
        accessibilityLabel = accessibility
    }

    init(title: String, symbol: String) {
        side = nil
        symbolSize = 13
        super.init(frame: .zero)
        setup()
        set(title: title, symbol: symbol)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        backgroundColor = UIColor.label.withAlphaComponent(0.06)
        icon.contentMode = .center
        icon.tintColor = .label
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .label
        addSubview(icon)
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    var tint: UIColor = .label {
        didSet {
            icon.tintColor = tint
            label.textColor = tint
        }
    }

    func set(symbol: String, size: CGFloat? = nil) {
        if let size { symbolSize = size }
        icon.image = UIImage(systemName: symbol, withConfiguration:
            UIImage.SymbolConfiguration(pointSize: symbolSize, weight: side == nil ? .medium : .semibold))
        setNeedsLayout()
    }

    func set(title: String, symbol: String) {
        label.text = title
        accessibilityLabel = title
        set(symbol: symbol)
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: CGSize {
        if let side { return CGSize(width: side, height: side) }
        let text = label.intrinsicContentSize
        return CGSize(width: 14 + (icon.image?.size.width ?? 0) + 6 + ceil(text.width) + 14, height: 8 + ceil(text.height) + 8)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        if side != nil {
            icon.frame = bounds
            label.isHidden = true
            return
        }
        let text = label.intrinsicContentSize
        let iconWidth = icon.image?.size.width ?? 0
        let content = iconWidth + 6 + ceil(text.width)
        let x = ((bounds.width - content) / 2).rounded()
        icon.frame = CGRect(x: x, y: 0, width: iconWidth, height: bounds.height)
        label.frame = CGRect(x: x + iconWidth + 6, y: (bounds.height - text.height) / 2, width: ceil(text.width),
                             height: ceil(text.height))
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.9, y: 0.9) : .identity
                self.alpha = self.isHighlighted ? 0.7 : 1
            }
        }
    }
}

/// The collection view for pages with orthogonal (sideways) sections: UIKit
/// gives each such section its own embedded scroll view with a horizontal
/// indicator; shelves never show one.
final class ShelfCollectionView: UICollectionView {
    override init(frame: CGRect, collectionViewLayout layout: UICollectionViewLayout) {
        super.init(frame: frame, collectionViewLayout: layout)
        showsHorizontalScrollIndicator = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        Self.hideIndicators(in: subview)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for subview in subviews { Self.hideIndicators(in: subview) }
    }

    private static func hideIndicators(in view: UIView) {
        guard let scroll = view as? UIScrollView, !(scroll is UICollectionView) else { return }
        if scroll.showsHorizontalScrollIndicator { scroll.showsHorizontalScrollIndicator = false }
        if scroll.showsVerticalScrollIndicator { scroll.showsVerticalScrollIndicator = false }
    }
}

// MARK: - Paging footer

/// The next page's spinner, or a retry when it failed; reports when it
/// comes on screen (the list's end).
final class PagingFooterView: UIView {
    var onRetry: (() -> Void)?
    var onVisible: (() -> Void)?
    private let spinner = UIActivityIndicatorView(style: .medium)
    private lazy var retry = UIButton(configuration: .bordered(), primaryAction: UIAction(title: String(localized: "重试")) {
        [weak self] _ in self?.onRetry?()
    })

    override init(frame: CGRect) {
        super.init(frame: frame)
        spinner.hidesWhenStopped = true
        addSubview(spinner)
        addSubview(retry)
        retry.isHidden = true
        heightAnchor.constraint(equalToConstant: 56).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var isOnScreen: Bool {
        guard let window else { return false }
        return convert(bounds, to: window).intersects(window.bounds)
    }

    func update(isLoading: Bool, failed: Bool) {
        if isLoading { spinner.startAnimating() } else { spinner.stopAnimating() }
        retry.isHidden = !failed || isLoading
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in self?.onVisible?() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        retry.sizeToFit()
        retry.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

// MARK: - Artwork

/// Cover/avatar view backed by `ImageCache.shared`: memory hits show at once,
/// cached previews before the network, a crossfade on reveal, and the load is
/// cancelled when the URL changes (cell reuse).
final class ArtworkImageView: UIView {
    enum Shape: Equatable {
        case rect
        case rounded(CGFloat)
        case circle
    }

    var shape: Shape = .rounded(Theme.Radius.small) {
        didSet { setNeedsLayout() }
    }

    /// Fade the image in when it arrives asynchronously.
    var animatesReveal = true

    /// Placeholder glyph size; the SwiftUI placeholder used 20pt.
    var placeholderSymbolPointSize: CGFloat = 20 {
        didSet { updatePlaceholderSymbol() }
    }

    var image: UIImage? { imageView.image }

    private let placeholderView = UIView()
    private let placeholderIcon = UIImageView()
    private let imageView = UIImageView()
    private var url: URL?
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerCurve = .continuous

        placeholderView.backgroundColor = Self.placeholderFill
        placeholderIcon.tintColor = .quaternaryLabel
        placeholderIcon.contentMode = .center
        updatePlaceholderSymbol()

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true

        for view in [placeholderView, placeholderIcon, imageView] {
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { loadTask?.cancel() }

    private static let placeholderFill = UIColor { traits in
        UIColor.quaternaryLabel.resolvedColor(with: traits).withAlphaComponent(
            UIColor.quaternaryLabel.resolvedColor(with: traits).cgColor.alpha * 0.5
        )
    }

    private func updatePlaceholderSymbol() {
        placeholderIcon.image = UIImage(
            systemName: "music.note",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: placeholderSymbolPointSize, weight: .medium)
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        switch shape {
        case .rect: layer.cornerRadius = 0
        case .rounded(let radius): layer.cornerRadius = radius
        case .circle: layer.cornerRadius = min(bounds.width, bounds.height) / 2
        }
    }

    /// Shows the artwork at `url`; nil clears to the placeholder.
    func setURL(_ url: URL?) {
        guard url != self.url else { return }
        loadTask?.cancel()
        loadTask = nil
        self.url = url

        guard let url else {
            show(nil, animated: false)
            return
        }
        // Synchronous memory hit first — no actor hop, no placeholder frame.
        if let cached = ImageCache.shared.cachedImage(for: url) {
            show(cached, animated: false)
            return
        }
        show(nil, animated: false)
        loadTask = Task { [weak self] in
            let image = await ImageCache.shared.image(for: url) { preview in
                self?.finish(preview, for: url)
            }
            guard !Task.isCancelled, let image else { return }
            self?.finish(image, for: url)
        }
    }

    private func finish(_ image: UIImage, for url: URL) {
        guard self.url == url, imageView.image !== image else { return }
        show(image, animated: animatesReveal && imageView.image == nil && window != nil)
    }

    private func show(_ image: UIImage?, animated: Bool) {
        imageView.image = image
        placeholderIcon.isHidden = image != nil
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            imageView.alpha = 1
            return
        }
        imageView.alpha = 0
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseIn, .allowUserInteraction]) {
            self.imageView.alpha = 1
        }
    }
}

// MARK: - Cover cards

/// A square cover with a title (and optional subtitle) under it.
struct CoverCardModel: Hashable {
    var id: String
    var coverURL: URL?
    var title: String
    var subtitle: String?
    /// > 0 shows the ▶︎ count badge in the top-trailing corner.
    var playCount = 0
    var titleLines = 2
    /// The podcast the card opens.
    var radioID: Int
}

extension CoverCardModel {
    /// A podcast: the host or the pitch under the name; opens its page.
    static func radio(_ radio: PodcastRadio, subtitle: String? = nil, titleLines: Int = 2,
                      idPrefix: String = "radio") -> CoverCardModel {
        CoverCardModel(id: "\(idPrefix)-\(radio.id)",
                       coverURL: radio.picUrl?.resizedImageURL(384),
                       title: radio.name,
                       subtitle: subtitle ?? radio.dj?.nickname,
                       titleLines: titleLines,
                       radioID: radio.id)
    }
}

/// ▶︎ 1.2万 on a dark translucent capsule.
final class PlayCountBadgeView: UIView {
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            label.text = Formatters.playCount(count)
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let shade = UIView()
    private let icon = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        blur.alpha = 0.6
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        icon.image = UIImage(systemName: "play.fill",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold))
        icon.tintColor = .white
        icon.contentMode = .center
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.textColor = .white
        for view in [blur, shade, icon, label] { addSubview(view) }
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        let text = label.intrinsicContentSize
        return CGSize(width: 7 + 8 + 3 + ceil(text.width) + 7, height: ceil(text.height) + 7)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        blur.frame = bounds
        shade.frame = bounds
        icon.frame = CGRect(x: 7, y: 0, width: 8, height: bounds.height)
        let text = label.intrinsicContentSize
        label.frame = CGRect(x: 7 + 8 + 3, y: (bounds.height - text.height) / 2, width: ceil(text.width),
                             height: ceil(text.height))
    }
}

final class CoverCardView: UIView {
    static let titleFont = UIFont.systemFont(ofSize: 13, weight: .medium)
    static let subtitleFont = UIFont.systemFont(ofSize: 11)
    static let titleLineHeight: CGFloat = ceil(titleFont.lineHeight)
    static let subtitleLineHeight: CGFloat = ceil(subtitleFont.lineHeight)
    static let spacing: CGFloat = 8

    static func height(width: CGFloat = Theme.Layout.cardSize, titleLines: Int, hasSubtitle: Bool) -> CGFloat {
        width + spacing + titleLineHeight * CGFloat(titleLines)
            + (hasSubtitle ? spacing + subtitleLineHeight : 0)
    }

    /// The height a shelf row of these cards needs: the tallest title as it
    /// actually wraps (up to its `titleLines`), plus the subtitle line only
    /// if some card has one — no blank lines under the cards.
    static func rowHeight(for models: [CoverCardModel], width: CGFloat = Theme.Layout.cardSize) -> CGFloat? {
        guard !models.isEmpty else { return nil }
        let hasSubtitle = models.contains { !($0.subtitle ?? "").isEmpty }
        let title = models.map { model -> CGFloat in
            let fitted = (model.title as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: titleFont], context: nil).height
            return max(titleLineHeight, min(ceil(fitted), titleLineHeight * CGFloat(model.titleLines)))
        }.max() ?? titleLineHeight
        return width + spacing + title + (hasSubtitle ? spacing + subtitleLineHeight : 0)
    }

    private(set) var model: CoverCardModel?
    private let artwork = ArtworkImageView()
    private let border = CAShapeLayer()
    private let badge = PlayCountBadgeView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        artwork.shape = .rounded(Theme.Radius.standard)
        addSubview(artwork)
        border.fillColor = nil
        border.lineWidth = 0.5
        layer.addSublayer(border)
        titleLabel.font = Self.titleFont
        titleLabel.textColor = .label
        subtitleLabel.font = Self.subtitleFont
        subtitleLabel.textColor = .secondaryLabel
        for view in [badge, titleLabel, subtitleLabel] { addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .button
        updateBorder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(with model: CoverCardModel) {
        self.model = model
        artwork.setURL(model.coverURL)
        titleLabel.text = model.title
        titleLabel.numberOfLines = model.titleLines
        subtitleLabel.text = model.subtitle
        subtitleLabel.isHidden = (model.subtitle ?? "").isEmpty
        badge.count = model.playCount
        badge.isHidden = model.playCount <= 0
        accessibilityLabel = [model.title, model.subtitle].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: ", ")
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = bounds.width
        artwork.frame = CGRect(x: 0, y: 0, width: side, height: side)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.frame = artwork.frame
        border.path = UIBezierPath(roundedRect: artwork.bounds.insetBy(dx: 0.25, dy: 0.25),
                                   cornerRadius: Theme.Radius.standard).cgPath
        CATransaction.commit()
        let badgeSize = badge.intrinsicContentSize
        badge.frame = CGRect(x: side - 6 - badgeSize.width, y: 6, width: badgeSize.width, height: badgeSize.height)

        var y = side + Self.spacing
        let lines = model?.titleLines ?? 2
        let fitted = titleLabel.sizeThatFits(CGSize(width: side, height: .greatestFiniteMagnitude)).height
        let titleHeight = min(ceil(fitted), Self.titleLineHeight * CGFloat(lines))
        titleLabel.frame = CGRect(x: 0, y: y, width: side, height: max(Self.titleLineHeight, titleHeight))
        y += titleLabel.frame.height + Self.spacing
        subtitleLabel.frame = CGRect(x: 0, y: y, width: side, height: Self.subtitleLineHeight)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateBorder()
    }

    private func updateBorder() {
        border.strokeColor = UIColor.label.withAlphaComponent(0.08).resolvedColor(with: traitCollection).cgColor
    }
}

/// Dims while pressed, like the SwiftUI plain button style.
class CardCell: UICollectionViewCell {
    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.contentView.alpha = self.isHighlighted ? 0.8 : 1
            }
        }
    }
}

final class CoverCardCell: CardCell {
    static let reuseIdentifier = "CoverCardCell"
    let card = CoverCardView()
    /// A fixed card width centred in the cell; nil fills the cell.
    var cardWidth: CGFloat? { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(card)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var model: CoverCardModel? { card.model }

    func configure(with model: CoverCardModel, cardWidth: CGFloat? = nil) {
        self.cardWidth = cardWidth
        card.configure(with: model)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = min(cardWidth ?? contentView.bounds.width, contentView.bounds.width)
        card.frame = CGRect(x: ((contentView.bounds.width - width) / 2).rounded(), y: 0,
                            width: width, height: contentView.bounds.height)
    }
}

// MARK: - Card actions

/// What the podcast pages do with a card: open a page, play its newest
/// episodes, copy its link.
@MainActor
enum PodcastActions {
    /// A podcast's newest episodes, newest first.
    static func playRadio(_ id: Int) {
        Task {
            do {
                let tracks = try await MusicAPI.radioPrograms(radioID: id, limit: 30).programs.tracks
                guard !tracks.isEmpty else {
                    ToastCenter.shared.show(String(localized: "这个播客还没有节目"))
                    return
                }
                PlayerService.shared.play(tracks: tracks, source: .none)
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    /// The podcast's web page.
    static func url(radioID: Int) -> URL? { Upstream.webURL("/djradio?id=\(radioID)") }

    /// Copies the link and confirms with a toast.
    static func copy(url: URL?) {
        guard let url else { return }
        UIPasteboard.general.string = url.absoluteString
        ToastCenter.shared.show(String(localized: "链接已复制"))
    }
}

// MARK: - Episode list

/// The podcast page's episode list: the page's header as the first section,
/// the episodes as fixed-height rows, the paging footer last. Adapted from
/// the upstream `TrackListController` (`.episode` rows) to the types this
/// repository has.
@MainActor
final class TrackListController: UIViewController, UICollectionViewDelegate {
    enum Style { case episode }

    private enum Section: Int, Hashable { case header, tracks, footer }

    private enum RowID: Hashable {
        case header
        case track(id: Int, occurrence: Int)
        case footer
    }

    let style: Style
    /// Text per song id shown under the title (an episode's date and plays).
    var detailTexts: [Int: String] = [:]
    var isInteractionEnabled = true { didSet { collectionView?.isUserInteractionEnabled = isInteractionEnabled } }

    private(set) var tracks: [Track] = []
    private var rowTrackIndex: [RowID: Int] = [:]
    private(set) var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, RowID>!
    private var headerView: UIView?
    private var headerInsets = UIEdgeInsets.zero
    private var footerView: UIView?
    private var footerInsets = UIEdgeInsets.zero
    /// Measured chrome heights: absolute in the layout, so a header that
    /// shrinks (loading finished) never keeps a stale self-sized height.
    private var headerHeight: CGFloat = 1
    private var footerHeight: CGFloat = 1
    private var measuredWidth: CGFloat = 0
    private var currentTrackID: Int?
    private var bag = CancellableBag()

    private var player: PlayerService { .shared }

    init(style: Style = .episode) {
        self.style = style
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: makeLayout())
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.alwaysBounceVertical = true
        collectionView.isUserInteractionEnabled = isInteractionEnabled
        collectionView.accessibilityIdentifier = "trackList"
        view.addSubview(collectionView)
        adoptContentScrollView(collectionView)
        configureDataSource()
        observe()
        apply(animated: false)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard let previousTraitCollection else { return }
        if previousTraitCollection.horizontalSizeClass != traitCollection.horizontalSizeClass
            || previousTraitCollection.verticalSizeClass != traitCollection.verticalSizeClass
            || previousTraitCollection.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            collectionView.setCollectionViewLayout(makeLayout(), animated: false)
            reconfigureVisibleRows()
        }
    }

    // MARK: Public API

    func setTracks(_ tracks: [Track], animated: Bool = false) {
        self.tracks = tracks
        guard isViewLoaded else { return }
        apply(animated: animated)
    }

    func setHeader(_ header: UIView?, insets: UIEdgeInsets = .zero) {
        headerView = header
        headerInsets = insets
        headerDidChange()
    }

    func setFooter(_ footer: UIView?, insets: UIEdgeInsets = .zero) {
        footerView = footer
        footerInsets = insets
        footerDidChange()
    }

    /// Re-sizes the header after its content changed.
    func headerDidChange() {
        guard isViewLoaded else { return }
        reconfigure(.header)
        remeasure()
    }

    private func footerDidChange() {
        guard isViewLoaded else { return }
        reconfigure(.footer)
        remeasure()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if abs(collectionView.bounds.width - measuredWidth) > 0.5 { remeasure() }
    }

    private func remeasure() {
        let width = collectionView.bounds.width
        guard width > 0 else { return }
        measuredWidth = width
        let header = max(1, Self.measure(headerView, insets: headerInsets, width: width))
        let footer = max(1, Self.measure(footerView, insets: footerInsets, width: width) + Self.bottomClearance)
        guard header != headerHeight || footer != footerHeight else { return }
        headerHeight = header
        footerHeight = footer
        collectionView.collectionViewLayout.invalidateLayout()
    }

    private static func measure(_ view: UIView?, insets: UIEdgeInsets, width: CGFloat) -> CGFloat {
        guard let view else { return 0 }
        let size = view.systemLayoutSizeFitting(
            CGSize(width: max(1, width - insets.left - insets.right), height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        return ceil(size.height + insets.top + insets.bottom)
    }

    func scrollToTop(animated: Bool = true) {
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: animated)
    }

    var playableQueue: [Track] { tracks }

    var isCompact: Bool { BrowseLayout.isCompact(traitCollection) }

    // MARK: Layout

    private var rowHeight: CGFloat {
        guard isCompact else { return 52 }
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: 64)
    }

    private var rowInset: CGFloat { isCompact ? 6 : Theme.Layout.contentInset - 10 }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] index, _ in
            guard let self else { return nil }
            switch Section(rawValue: index) {
            case .tracks:
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1),
                                                                    heightDimension: .fractionalHeight(1)))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(self.rowHeight)),
                    subitems: [item])
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 1
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: self.rowInset,
                                                                bottom: 0, trailing: self.rowInset)
                return section
            default:
                let height = index == Section.header.rawValue ? self.headerHeight : self.footerHeight
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height))
                let item = NSCollectionLayoutItem(layoutSize: size)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
                return NSCollectionLayoutSection(group: group)
            }
        }
    }

    /// The shells inset the safe area for the tab bar / mini player / iPad
    /// bar; keep the breathing margin above them.
    private static var bottomClearance: CGFloat {
        if #available(iOS 26.0, *) { return Theme.Layout.scrollBreathingMargin }
        return Theme.Layout.FloatingChrome.extraPadding
    }

    // MARK: Data

    private func configureDataSource() {
        let rowRegistration = UICollectionView.CellRegistration<EpisodeRowCell, RowID> { [weak self] cell, _, item in
            self?.configure(cell, item: item)
        }
        let chromeRegistration = UICollectionView.CellRegistration<ChromeCell, RowID> { [weak self] cell, _, item in
            guard let self else { return }
            if item == .header {
                cell.setContent(self.headerView, insets: self.headerInsets, bottomExtra: 0)
            } else {
                cell.setContent(self.footerView, insets: self.footerInsets, bottomExtra: Self.bottomClearance)
            }
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, item in
            switch item {
            case .track:
                return collectionView.dequeueConfiguredReusableCell(using: rowRegistration, for: indexPath, item: item)
            case .header, .footer:
                return collectionView.dequeueConfiguredReusableCell(using: chromeRegistration, for: indexPath, item: item)
            }
        }
    }

    private func apply(animated: Bool) {
        var rows: [RowID] = []
        var seen: [Int: Int] = [:]
        rowTrackIndex.removeAll(keepingCapacity: true)
        rows.reserveCapacity(tracks.count)
        for (index, track) in tracks.enumerated() {
            let occurrence = seen[track.id, default: 0]
            seen[track.id] = occurrence + 1
            let id = RowID.track(id: track.id, occurrence: occurrence)
            rows.append(id)
            rowTrackIndex[id] = index
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, RowID>()
        snapshot.appendSections([.header, .tracks, .footer])
        snapshot.appendItems([.header], toSection: .header)
        snapshot.appendItems(rows, toSection: .tracks)
        snapshot.appendItems([.footer], toSection: .footer)
        let animate = animated && view.window != nil && !UIAccessibility.isReduceMotionEnabled && tracks.count < 300
        dataSource.apply(snapshot, animatingDifferences: animate)
        reconfigureVisibleRows()
    }

    private func reconfigure(_ item: RowID) {
        guard isViewLoaded, var snapshot = dataSource?.snapshot(), snapshot.indexOfItem(item) != nil else { return }
        snapshot.reconfigureItems([item])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func track(for item: RowID) -> (index: Int, track: Track)? {
        guard let index = rowTrackIndex[item], tracks.indices.contains(index) else { return nil }
        return (index, tracks[index])
    }

    private func track(at indexPath: IndexPath) -> Track? {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return track(for: item)?.track
    }

    private func configure(_ cell: EpisodeRowCell, item: RowID) {
        guard let (index, track) = track(for: item) else { return }
        let displayIndex = track.trackNo > 0 ? track.trackNo : index + 1
        cell.configure(track: track, index: displayIndex, detailText: detailTexts[track.id],
                       isCurrent: currentTrackID == track.id, isCompact: isCompact)
    }

    private func reconfigureVisibleRows() {
        guard isViewLoaded else { return }
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let item = dataSource.itemIdentifier(for: indexPath),
                  let cell = collectionView.cellForItem(at: indexPath) as? EpisodeRowCell else { continue }
            configure(cell, item: item)
        }
    }

    // MARK: Observation

    private func observe() {
        currentTrackID = player.currentTrack?.id
        player.$currentTrack
            .sinkOnMain { [weak self] track in self?.currentTrackChanged(track?.id) }
            .store(in: &bag)
    }

    private func currentTrackChanged(_ id: Int?) {
        let previous = currentTrackID
        currentTrackID = id
        guard isViewLoaded else { return }
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let item = dataSource.itemIdentifier(for: indexPath),
                  case .track(let trackID, _) = item, trackID == id || trackID == previous,
                  let cell = collectionView.cellForItem(at: indexPath) as? EpisodeRowCell else { continue }
            configure(cell, item: item)
        }
    }

    // MARK: Interaction

    private func play(_ track: Track) {
        player.play(tracks: playableQueue, source: .none, startAt: track)
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        isInteractionEnabled && track(at: indexPath) != nil
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        isInteractionEnabled && track(at: indexPath) != nil
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let track = track(at: indexPath) else { return }
        play(track)
    }
}

// MARK: - Episode row

/// One episode row: the cover, the title and the episode's date and plays
/// under it, its duration at the trailing edge. The podcast episode style of
/// the upstream `TrackRowCell`, without the song-only columns.
private final class EpisodeRowCell: UICollectionViewCell {
    private var trackID: Int?
    private let artwork = ArtworkImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let durationLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        artwork.shape = .rounded(Theme.Radius.small)
        artwork.animatesReveal = false
        titleLabel.textColor = .label
        detailLabel.textColor = .secondaryLabel
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        durationLabel.textColor = .tertiaryLabel
        durationLabel.textAlignment = .right
        for view in [artwork, titleLabel, detailLabel, durationLabel] { contentView.addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(track: Track, index: Int, detailText: String?, isCurrent: Bool, isCompact: Bool) {
        titleLabel.font = isCompact
            ? UIFontMetrics(forTextStyle: .callout).scaledFont(for: .systemFont(ofSize: 16, weight: .medium))
            : .systemFont(ofSize: 13, weight: .medium)
        titleLabel.adjustsFontForContentSizeCategory = isCompact
        detailLabel.font = isCompact ? .preferredFont(forTextStyle: .footnote) : .systemFont(ofSize: 11.5)
        detailLabel.adjustsFontForContentSizeCategory = isCompact
        titleLabel.text = track.name
        titleLabel.textColor = isCurrent ? NativeTheme.accent : .label
        let detail = detailText ?? ""
        detailLabel.text = (isCompact && index > 0)
            ? (detail.isEmpty ? "#\(index)" : "#\(index) · \(detail)")
            : detail
        durationLabel.text = Formatters.duration(track.duration)
        if trackID != track.id {
            artwork.setURL(track.album.picUrl?.resizedImageURL(isCompact ? 160 : 96))
        }
        trackID = track.id
        accessibilityLabel = [track.name, detail].filter { !$0.isEmpty }.joined(separator: ", ")
        setNeedsLayout()
    }

    override var isHighlighted: Bool {
        didSet {
            contentView.alpha = isHighlighted ? 0.8 : 1
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        let midY = bounds.height / 2
        var x: CGFloat = 10
        var right = bounds.width - 10

        durationLabel.frame = CGRect(x: right - 40, y: midY - 9, width: 40, height: 18)
        right -= 40 + 8

        let side = UIFontMetrics(forTextStyle: .body).scaledValue(for: 48)
        artwork.frame = CGRect(x: x, y: midY - side / 2, width: side, height: side)
        x += side + 12

        let stackWidth = max(0, right - x)
        let titleHeight = ceil(titleLabel.font.lineHeight)
        let detailHeight = ceil(detailLabel.font.lineHeight)
        let top = (midY - (titleHeight + 2 + detailHeight) / 2).rounded()
        titleLabel.frame = CGRect(x: x, y: top, width: stackWidth, height: titleHeight)
        detailLabel.frame = CGRect(x: x, y: top + titleHeight + 2, width: stackWidth, height: detailHeight)
    }
}

/// Holds the page's header or footer view (self-sizing).
private final class ChromeCell: UICollectionViewCell {
    private weak var content: UIView?
    private var constraintsInUse: [NSLayoutConstraint] = []
    private let spacer = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        spacer.translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setContent(_ view: UIView?, insets: UIEdgeInsets, bottomExtra: CGFloat) {
        NSLayoutConstraint.deactivate(constraintsInUse)
        constraintsInUse = []
        if content !== view { content?.removeFromSuperview() }
        content = view
        spacer.removeFromSuperview()
        guard let view else {
            contentView.addSubview(spacer)
            constraintsInUse = [
                spacer.topAnchor.constraint(equalTo: contentView.topAnchor),
                spacer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                spacer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                spacer.heightAnchor.constraint(equalToConstant: 1),
            ]
            NSLayoutConstraint.activate(constraintsInUse)
            return
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        if view.superview !== contentView {
            view.removeFromSuperview()
            contentView.addSubview(view)
        }
        constraintsInUse = [
            view.topAnchor.constraint(equalTo: contentView.topAnchor, constant: insets.top),
            view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: insets.left),
            contentView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: insets.right),
            {
                // The list sizes the cell; content that measures a point
                // off must not fight it.
                let bottom = contentView.bottomAnchor.constraint(equalTo: view.bottomAnchor,
                                                                 constant: insets.bottom + bottomExtra)
                bottom.priority = .defaultHigh
                return bottom
            }(),
        ]
        NSLayoutConstraint.activate(constraintsInUse)
    }
}
#endif
