import SwiftUI

struct ExtensionsPage: View {
    let model: MainWindowModel
    @Binding var pluginTab: PluginTab
    @State private var section: ExtensionsSection = .models

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                PinyinLensSegmentedTabs(
                    selection: $section,
                    values: ExtensionsSection.allCases,
                    accessibilityTitle: "扩展类型",
                    title: \.title
                )
                Spacer()
            }
            .padding(.horizontal, 30)
            .padding(.top, 16)

            switch section {
            case .models:
                PluginsPage(
                    model: model,
                    selectedTab: $pluginTab
                )
            case .inputMethods:
                InputMethodsPage(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

enum ExtensionsSection: String, CaseIterable {
    case models
    case inputMethods

    var title: String {
        switch self {
        case .models: return "离线模型与词典"
        case .inputMethods: return "输入法集成（Rime）"
        }
    }
}