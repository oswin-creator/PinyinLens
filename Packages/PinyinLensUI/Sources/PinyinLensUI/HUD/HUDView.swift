import AppKit
import PinyinLensCore
import SwiftUI

private struct HUDMaterialBlendingModeKey: EnvironmentKey {
    static let defaultValue: NSVisualEffectView.BlendingMode = .behindWindow
}

extension EnvironmentValues {
    var hudMaterialBlendingMode: NSVisualEffectView.BlendingMode {
        get { self[HUDMaterialBlendingModeKey.self] }
        set { self[HUDMaterialBlendingModeKey.self] = newValue }
    }
}

public struct HUDItem: Identifiable, Equatable, Sendable {
    public let id: Int
    public let number: Int?
    public let text: String
    public let partsOfSpeech: [PartOfSpeech]
    public let isSelected: Bool

    public init(
        id: Int,
        number: Int? = nil,
        text: String,
        partsOfSpeech: [PartOfSpeech] = [],
        isSelected: Bool = false
    ) {
        self.id = id
        self.number = number
        self.text = text
        self.partsOfSpeech = PartOfSpeech.normalized(partsOfSpeech)
        self.isSelected = isSelected
    }

    var partsOfSpeechText: String {
        partsOfSpeech.map(\.abbreviation).joined(separator: "/")
    }

    var accessibilityText: String {
        var values: [String] = []
        if let number {
            values.append(String(number))
        }
        values.append(text)
        values.append(
            contentsOf: partsOfSpeech.map(\.accessibilityName)
        )
        return values.joined(separator: ", ")
    }

    func removingPartsOfSpeech() -> Self {
        Self(
            id: id,
            number: number,
            text: text,
            partsOfSpeech: [],
            isSelected: isSelected
        )
    }
}

struct HUDView: View {
    private let items: [HUDItem]
    private let layoutStyle: HUDLayoutStyle
    private let appearance: HUDAppearance
    private let backgroundOpacity: Double
    private let anchoredSourceText: String?

    init(
        text: String,
        appearance: HUDAppearance = .default,
        backgroundOpacity: Double = 0.8,
        anchoredSourceText: String? = nil
    ) {
        self.items = [
            HUDItem(id: 0, text: text)
        ]
        self.layoutStyle = .selectedTranslations
        self.appearance = appearance
        self.backgroundOpacity = backgroundOpacity
        self.anchoredSourceText = anchoredSourceText
    }

    init(
        items: [HUDItem],
        layoutStyle: HUDLayoutStyle = .candidateRow,
        appearance: HUDAppearance = .default,
        backgroundOpacity: Double = 0.8,
        anchoredSourceText: String? = nil
    ) {
        self.items = items
        self.layoutStyle = layoutStyle
        self.appearance = appearance
        self.backgroundOpacity = backgroundOpacity
        self.anchoredSourceText = anchoredSourceText
    }

    var body: some View {
        HUDItemRow(
            items: items,
            layoutStyle: layoutStyle,
            appearance: appearance,
            backgroundOpacity: backgroundOpacity,
            animatesBackground: false,
            textOpacity: 1,
            anchoredSourceText: anchoredSourceText
        )
        .frame(
            maxWidth: .infinity,
            alignment: .leading
        )
    }
}

struct HUDItemRow: View {
    let items: [HUDItem]
    let layoutStyle: HUDLayoutStyle
    let appearance: HUDAppearance
    let backgroundOpacity: Double
    let animatesBackground: Bool
    let textOpacity: Double
    var anchoredSourceText: String? = nil
    /// Committed-word cards queued beside the live candidates. Each card
    /// renders as its own independent HUD window and fades out on its own
    /// countdown, driven by `HUDController`.
    var committedCards: [HUDCommittedCard] = []

    private var hasAnchoredSource: Bool {
        guard let anchoredSourceText else { return false }
        return !anchoredSourceText.isEmpty
    }

    private var hasCommittedCards: Bool {
        !committedCards.isEmpty
    }

    private var hasLiveCandidates: Bool {
        hasAnchoredSource || !items.isEmpty
    }

    private var primaryTextColor: Color {
        if usesSystemMaterialTextColors {
            return .primary
        }
        return appearance.resolvedTextColor
    }

    private var secondaryTextColor: Color {
        if usesSystemMaterialTextColors {
            return .secondary
        }
        return appearance.resolvedSecondaryTextColor
    }

    private var usesSystemMaterialTextColors: Bool {
        guard
            !appearance.usesCustomTextColor,
            appearance.backgroundStyle != .solid
        else {
            return false
        }
        return true
    }

    var body: some View {
        let plan = HUDLayoutPlan(
            itemCount: items.count,
            layoutStyle: layoutStyle,
            appearance: appearance
        )
        if hasCommittedCards {
            // Split presentation: the outer panel stays completely
            // transparent. Every committed card becomes its own independent
            // glass window and, when live candidates remain, they ride in
            // one more independent window on the right.
            independentWindowsRow(plan: plan)
        } else {
            // No committed queue: keep the legacy single-window appearance
            // exactly.
            singleWindowRow(plan: plan)
        }
    }

    /// The legacy single floating window: one capsule around the anchored
    /// source (if any) and the live candidates.
    private func singleWindowRow(
        plan: HUDLayoutPlan
    ) -> some View {
        HStack(spacing: plan.interItemSpacing) {
            if hasAnchoredSource {
                anchoredSourceView(plan: plan)
            }
            ForEach(items) { item in
                itemView(item, plan: plan)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(
                        minWidth: items.count > 1
                            ? plan.minimumItemWidth
                            : nil,
                        alignment: .leading
                    )
            }
        }
        .padding(
            .leading,
            plan.leadingHorizontalPadding
        )
        .padding(
            .trailing,
            plan.trailingHorizontalPadding
        )
        .padding(.vertical, plan.verticalPadding)
        // Keep the visible capsule on the same exact geometry as NSPanel.
        // Otherwise intrinsic SwiftUI height can leave a transparent strip on
        // the side facing the candidate row when HUD placement flips above it.
        .frame(height: plan.panelHeight)
        .modifier(surfaceStyleModifier)
    }

    /// Independent windows: each committed card is a full HUD surface and
    /// the live candidates (when present) form one more window to the
    /// right. The row itself paints no background at all.
    private func independentWindowsRow(
        plan: HUDLayoutPlan
    ) -> some View {
        HStack(
            spacing: plan.metrics.committedCardWindowSpacing
        ) {
            ForEach(committedCards) { card in
                committedCardWindow(card, plan: plan)
            }
            if hasLiveCandidates {
                liveCandidatesWindow(plan: plan)
            }
        }
        .frame(height: plan.panelHeight)
    }

    /// One committed word rendered as a fully independent floating window:
    /// the pure translation (or a light `…` while completion is pending) in
    /// the same material, corner radius and height as any regular HUD
    /// window — no gray fill, no separators, no Chinese source word.
    private func committedCardWindow(
        _ card: HUDCommittedCard,
        plan: HUDLayoutPlan
    ) -> some View {
        Text(card.translation ?? "…")
            .font(
                .system(
                    size: plan.metrics.textFontSize,
                    weight: .medium
                )
            )
            .foregroundStyle(primaryTextColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(
                .horizontal,
                plan.metrics.committedCardWindowHorizontalPadding
            )
            .frame(height: plan.panelHeight)
            .modifier(surfaceStyleModifier)
            .fixedSize(horizontal: true, vertical: false)
            .transition(.opacity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(committedCardAccessibilityLabel(card))
    }

    /// The live candidates as one independent floating window, carrying the
    /// exact content (and padding) the legacy single window used to wrap.
    private func liveCandidatesWindow(
        plan: HUDLayoutPlan
    ) -> some View {
        HStack(spacing: plan.interItemSpacing) {
            if hasAnchoredSource {
                anchoredSourceView(plan: plan)
            }
            ForEach(items) { item in
                itemView(item, plan: plan)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(
                        minWidth: items.count > 1
                            ? plan.minimumItemWidth
                            : nil,
                        alignment: .leading
                    )
            }
        }
        .padding(
            .leading,
            plan.leadingHorizontalPadding
        )
        .padding(
            .trailing,
            plan.trailingHorizontalPadding
        )
        .padding(.vertical, plan.verticalPadding)
        .frame(height: plan.panelHeight)
        .modifier(surfaceStyleModifier)
    }

    private var surfaceStyleModifier: some ViewModifier {
        HUDSurfaceStyle(
            appearance: appearance,
            backgroundOpacity: backgroundOpacity,
            animatesBackground: animatesBackground
        )
    }

    private func committedCardAccessibilityLabel(
        _ card: HUDCommittedCard
    ) -> String {
        if let translation = card.translation {
            return translation
        }
        return "正在翻译"
    }

    private func anchoredSourceView(plan: HUDLayoutPlan) -> some View {
        Text(anchoredSourceText ?? "")
            .font(
                .system(
                    size: plan.metrics.anchoredSourceFontSize,
                    weight: .medium
                )
            )
            .foregroundStyle(secondaryTextColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .opacity(textOpacity)
            .padding(.horizontal, plan.metrics.anchoredSourceHorizontalPadding)
            .padding(.vertical, 2)
            .background {
                Capsule().fill(Color.primary.opacity(0.07))
            }
            .overlay {
                Capsule().strokeBorder(
                    Color.primary.opacity(0.10),
                    lineWidth: 0.5
                )
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityHidden(true)
    }

    private func itemView(
        _ item: HUDItem,
        plan: HUDLayoutPlan
    ) -> some View {
        HStack(spacing: plan.metrics.numberSpacing) {
            if let number = item.number {
                Text("\(number)")
                    .font(
                        .system(
                            size: plan.metrics.numberFontSize,
                            weight: .medium
                        )
                    )
                    .monospacedDigit()
                    .foregroundStyle(
                        item.isSelected && items.count > 1
                            ? Color.white.opacity(0.9)
                            : secondaryTextColor
                    )
            }
            let primary = Text(item.text)
                .font(
                    .system(
                        size: plan.metrics.textFontSize,
                        weight: .medium
                    )
                )
                .foregroundColor(
                    item.isSelected && items.count > 1
                        ? Color.white
                        : primaryTextColor
                )
            let label =
                item.partsOfSpeechText.isEmpty
                ? primary
                : primary
                    + Text(" ")
                    .font(
                        .system(
                            size: plan.metrics.partOfSpeechFontSize,
                            weight: .medium
                        )
                    )
                    + Text(item.partsOfSpeechText)
                    .font(
                        .system(
                            size: plan.metrics.partOfSpeechFontSize,
                            weight: .medium
                        )
                    )
                    .foregroundColor(
                        secondaryTextColor
                    )
            label.lineLimit(1)
        }
        .opacity(textOpacity)
        .padding(
            .horizontal,
            items.count > 1 ? plan.itemHorizontalPadding : 0
        )
        .padding(
            .vertical,
            items.count > 1 ? plan.metrics.itemVerticalPadding : 0
        )
        .background {
            if item.isSelected, items.count > 1 {
                Capsule().fill(Color.accentColor)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityText)
    }
}

private struct HUDSurfaceStyle: ViewModifier {
    @Environment(\.hudMaterialBlendingMode) private var materialBlendingMode
    @Environment(\.colorScheme) private var colorScheme

    let appearance: HUDAppearance
    let backgroundOpacity: Double
    let animatesBackground: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if appearance.backgroundStyle == .solid {
            content
                .background {
                    Capsule()
                        .fill(
                            appearance.backgroundColor.color
                                .opacity(backgroundOpacity)
                        )
                        .animation(
                            animatesBackground
                                ? .easeOut(duration: 0.1)
                                : nil,
                            value: appearance
                        )
                        .animation(
                            animatesBackground
                                ? .easeOut(duration: 0.1)
                                : nil,
                            value: backgroundOpacity
                        )
                }
                .overlay {
                    Capsule().strokeBorder(.separator, lineWidth: 1)
                }
        } else if appearance.backgroundStyle == .frostedGlass {
            content
                .background {
                    HUDNativeMaterialBackground(
                        material: .popover,
                        blendingMode: materialBlendingMode,
                        appearance: NSAppearance(
                            named: colorScheme == .dark ? .darkAqua : .aqua
                        )
                    )
                    .clipShape(Capsule())
                }
                .overlay {
                    Capsule()
                        .strokeBorder(
                            Color.primary.opacity(0.09),
                            lineWidth: 0.5
                        )
                }
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(
                            Color.primary.opacity(0.09),
                            lineWidth: 0.5
                        )
                }
        } else {
            content
                .background {
                    HUDNativeMaterialBackground(
                        blendingMode: materialBlendingMode
                    )
                    .clipShape(Capsule())
                }
        }
    }
}

struct HUDNativeMaterialBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let appearance: NSAppearance?
    let state: NSVisualEffectView.State

    init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        appearance: NSAppearance? = nil,
        state: NSVisualEffectView.State = .active
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.appearance = appearance
        self.state = state
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = false
        view.appearance = appearance
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.appearance = appearance
        nsView.state = state
    }
}

#Preview("HUD · 选中") {
    HUDView(
        items: [
            HUDItem(
                id: 0,
                number: 1,
                text: "design",
                partsOfSpeech: [.noun, .verb]
            ),
            HUDItem(
                id: 1,
                number: 2,
                text: "about",
                partsOfSpeech: [.preposition]
            ),
            HUDItem(
                id: 2,
                number: 3,
                text: "devise",
                partsOfSpeech: [.verb]
            ),
        ], layoutStyle: .selectedTranslations
    )
    .padding(32)
    .background(Color.black.opacity(0.85))
    .preferredColorScheme(.dark)
}

#Preview("HUD · 选中 · 浅色") {
    HUDView(
        items: [
            HUDItem(
                id: 0,
                number: 1,
                text: "design",
                partsOfSpeech: [.noun, .verb]
            ),
            HUDItem(
                id: 1,
                number: 2,
                text: "about",
                partsOfSpeech: [.preposition]
            ),
        ],
        layoutStyle: .selectedTranslations
    )
    .padding(32)
    .background(Color.white.opacity(0.9))
    .preferredColorScheme(.light)
}

#Preview("HUD · 一栏") {
    HUDView(items: [
        HUDItem(id: 0, number: 1, text: "hello", isSelected: true),
        HUDItem(id: 1, number: 2, text: "how are you?"),
        HUDItem(id: 2, number: 3, text: "you"),
        HUDItem(id: 3, number: 4, text: "your account"),
    ])
    .padding(32)
    .background(Color.black.opacity(0.85))
    .preferredColorScheme(.dark)
}

#Preview("HUD · 一栏长译文") {
    HUDView(items: [
        HUDItem(id: 0, number: 1, text: "to eat; to consume", isSelected: true),
        HUDItem(id: 1, number: 2, text: "to hold; to grasp"),
        HUDItem(id: 2, number: 3, text: "late; delayed"),
        HUDItem(id: 3, number: 4, text: "pond; pool"),
        HUDItem(id: 4, number: 5, text: "infatuated; obsessed"),
        HUDItem(id: 5, number: 6, text: "red; bare"),
    ])
    .frame(width: 440)
    .padding(32)
    .background(Color.black.opacity(0.85))
    .preferredColorScheme(.dark)
}
