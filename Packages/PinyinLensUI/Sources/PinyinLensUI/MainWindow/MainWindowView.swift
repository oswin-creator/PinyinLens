import SwiftUI

public struct MainWindowView: View {
    @State private var selection: SidebarItem? = .translation
    @State private var pluginTab: PluginTab = .dictionary
    private let model: MainWindowModel
    private let appUpdateModel: AppUpdateModel
    private let onCheckForUpdates: @MainActor () -> Void
    private let auxiliaryContent: AnyView?

    public init(
        model: MainWindowModel,
        appUpdateModel: AppUpdateModel,
        onCheckForUpdates: @MainActor @escaping () -> Void,
        auxiliaryContent: AnyView? = nil
    ) {
        self.model = model
        self.appUpdateModel = appUpdateModel
        self.onCheckForUpdates = onCheckForUpdates
        self.auxiliaryContent = auxiliaryContent
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            NavigationSplitView {
                List(SidebarItem.visibleItems, selection: $selection) {
                    item in
                    Label(item.title, systemImage: item.symbol)
                        .tag(item)
                }
                .listStyle(.sidebar)
                .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 230)
            } detail: {
                detailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    PageTitle(title: pageTitle)
                }
            }

            if let auxiliaryContent {
                auxiliaryContent
            }
        }
        .task {
            await model.refreshInstalledPlugins()
            await model.checkForCatalogUpdatesAfterLaunch()
            model.checkActiveTranslationModelUpdateAfterLaunch()
        }
    }

    private var pageTitle: String {
        (selection ?? .translation).title
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection ?? .translation {
        case .translation:
            TranslationPage(
                model: model,
                onManageModels: {
                    pluginTab = .translation
                    selection = .extensions
                }
            )
        case .display:
            DisplayPage(model: model)
        case .extensions:
            ExtensionsPage(
                model: model,
                pluginTab: $pluginTab
            )
        case .general:
            GeneralPage(
                model: model,
                appUpdateModel: appUpdateModel,
                onCheckForUpdates: onCheckForUpdates
            )
        }
    }
}

private struct PageTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.headline)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .accessibilityAddTraits(.isHeader)
    }
}

public enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case translation
    case display
    case extensions
    case general

    public var id: String { rawValue }

    public static var visibleItems: [SidebarItem] {
        allCases
    }

    public var title: String {
        switch self {
        case .translation: return "翻译"
        case .display: return "浮窗与节奏"
        case .extensions: return "模型与扩展"
        case .general: return "通用"
        }
    }

    public var symbol: String {
        switch self {
        case .translation: return "character.bubble"
        case .display: return "rectangle.on.rectangle"
        case .extensions: return "shippingbox"
        case .general: return "gearshape"
        }
    }
}