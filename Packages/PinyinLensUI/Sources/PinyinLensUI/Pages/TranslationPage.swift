import PinyinLensCore
import PinyinLensPlugins
import SwiftUI

struct TranslationPage: View {
    let model: MainWindowModel
    let onManageModels: () -> Void
    @State private var onlineStore: OnlineTranslationSettingsStore

    init(
        model: MainWindowModel,
        onManageModels: @escaping () -> Void = {}
    ) {
        self.model = model
        self.onManageModels = onManageModels
        _onlineStore = State(
            initialValue: OnlineTranslationSettingsStore(
                onSaved: {
                    await model.retryTranslationConfiguration()
                }
            )
        )
    }

    var body: some View {
        PageContainer {
            TranslationStatusCard(model: model)

            TranslationEngineSection(
                model: model,
                onlineStore: onlineStore,
                onManageModels: onManageModels
            )

            TranslationStrategyAndSpeechCard(model: model)
        }
    }
}

// MARK: - Status banner

private struct TranslationStatusCard: View {
    let model: MainWindowModel

    private enum RuntimeState {
        case permissions(String)
        case preparing
        case running
        case paused

        var title: String {
            switch self {
            case .permissions: return "需要授权"
            case .preparing: return "正在准备"
            case .running: return "已就绪"
            case .paused: return "未开启"
            }
        }

        var statusColor: Color {
            switch self {
            case .permissions: return .orange
            case .preparing: return .secondary
            case .running: return .green
            case .paused: return .secondary
            }
        }
    }

    private var state: RuntimeState {
        if !model.accessibilityGranted {
            return .permissions(permissionAction.guidance)
        }
        if model.isPreparingMonitoring {
            return .preparing
        }
        return model.isMonitoring ? .running : .paused
    }

    private var detailText: String? {
        switch state {
        case .permissions(let message):
            return message
        case .preparing:
            return "完成后会自动开始读取输入法候选。"
        case .running:
            return model.translationAttentionMessage
        case .paused:
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Circle()
                    .fill(state.statusColor)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if let detailText {
                        Text(detailText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                actionButton
            }

            Divider()

            HStack(spacing: 10) {
                directionBox(title: "原文语言") {
                    Text("简体中文")
                        .font(.headline)
                }
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                directionBox(title: "目标语言") {
                    Picker(
                        "目标语言",
                        selection: Binding(
                            get: { model.translationTarget },
                            set: { target in
                                guard target != model.translationTarget
                                else { return }
                                Task {
                                    await model.setTranslationTarget(
                                        target
                                    )
                                }
                            }
                        )
                    ) {
                        ForEach(
                            TranslationTarget.allCases,
                            id: \.self
                        ) { target in
                            Text(target.chineseDisplayName)
                                .tag(target)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }
                Spacer()
            }
        }
        .padding(16)
        .cardSurface()
    }

    @ViewBuilder
    private var actionButton: some View {
        switch state {
        case .permissions:
            Button(permissionAction.title) {
                permissionAction.perform()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .preparing:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("正在准备翻译模型")
        case .running:
            Button("停止") {
                model.stopMonitoring()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .paused:
            Button("开启") {
                model.startMonitoring()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }

    private func directionBox<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, minHeight: 54)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }

    private var permissionAction: AccessibilityPermissionAction {
        AccessibilityPermissionAction(model: model)
    }
}

// MARK: - Engine selection

private struct TranslationEngineSection: View {
    let model: MainWindowModel
    let onlineStore: OnlineTranslationSettingsStore
    let onManageModels: () -> Void

    var body: some View {
        SettingsCard("系统内置", systemImage: "cpu") {
            SystemEngineRow(model: model)
        }
        SettingsCard("在线服务", systemImage: "globe") {
            OnlineEngineRows(
                model: model,
                store: onlineStore
            )
        }
        SettingsCard("本地离线模型", systemImage: "square.stack.3d.up") {
            LocalModelRows(
                model: model,
                onManageModels: onManageModels
            )
        }
    }
}

private struct EngineOptionRow<Status: View>: View {
    let title: String
    let tag: String
    let isActive: Bool
    let isDisabled: Bool
    let onSelect: () -> Void
    let status: () -> Status

    init(
        title: String,
        tag: String,
        isActive: Bool,
        isDisabled: Bool,
        onSelect: @escaping () -> Void,
        @ViewBuilder status: @escaping () -> Status
    ) {
        self.title = title
        self.tag = tag
        self.isActive = isActive
        self.isDisabled = isDisabled
        self.onSelect = onSelect
        self.status = status
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    Image(
                        systemName: isActive
                            ? "largecircle.fill.circle"
                            : "circle"
                    )
                    .foregroundStyle(
                        isActive ? Color.accentColor : Color.secondary
                    )
                    Text(title)
                        .fontWeight(.medium)
                    Text(tag)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Color.primary.opacity(0.07),
                            in: Capsule()
                        )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            Spacer(minLength: 12)
            status()
        }
        .padding(.vertical, 4)
    }
}

private struct SystemEngineRow: View {
    let model: MainWindowModel

    var body: some View {
        EngineOptionRow(
            title: "Apple 翻译",
            tag: "系统本地",
            isActive: model.isActiveSystemTranslationModel,
            isDisabled: model.isChangingTranslationTarget,
            onSelect: selectApple
        ) {
            statusView
        }
    }

    private func selectApple() {
        guard !model.isActiveSystemTranslationModel else { return }
        Task {
            await model.setTranslationModel(
                SystemTranslationModel.appleTranslationID,
                for: model.translationTarget
            )
        }
    }

    @ViewBuilder
    private var statusView: some View {
        if model.isPreparingSystemTranslation {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在准备…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                downloadManagementButton
            }
        } else if let state = model.systemTranslationSetupState {
            setupStatusRow(state)
        } else if model.isActiveSystemTranslationReady {
            Label("已就绪", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
        } else if model.isActiveSystemTranslationModel {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在检查语言包…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func setupStatusRow(
        _ state: SystemTranslationSetupState
    ) -> some View {
        switch state {
        case .installationRequired:
            installRow(
                text: "需要安装语言包",
                actionTitle: "安装语言包"
            )
        case .installationIncomplete:
            installRow(
                text: "语言包尚未准备完成",
                actionTitle: "继续安装"
            )
        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在准备…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                downloadManagementButton
            }
        case .failed:
            installRow(
                text: "语言包安装未完成",
                actionTitle: "重试"
            )
        case .unsupported:
            Text("当前 Mac 不支持系统翻译")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func installRow(
        text: String,
        actionTitle: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.caption)
                .foregroundStyle(.orange)
            Button(actionTitle) {
                Task {
                    await model.prepareSystemTranslationSupport()
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            downloadManagementButton
        }
    }

    private var downloadManagementButton: some View {
        Button("下载管理") {
            model.openSystemTranslationSettings()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

private struct OnlineEngineRows: View {
    let model: MainWindowModel
    @Bindable var store: OnlineTranslationSettingsStore

    private var isCustomActive: Bool {
        model.activeModelID
            == OnlineTranslationProvider.custom.rawValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(
                [OnlineTranslationProvider.google, .index],
                id: \.self
            ) { provider in
                EngineOptionRow(
                    title: provider == .google
                        ? "Google 翻译"
                        : "哔哩哔哩 Index",
                    tag: "在线 · 免费",
                    isActive: model.activeModelID
                        == provider.rawValue,
                    isDisabled: model.isChangingTranslationTarget,
                    onSelect: { select(provider) }
                ) {
                    EmptyView()
                }
            }

            EngineOptionRow(
                title: "自定义 API",
                tag: "OpenAI 兼容",
                isActive: isCustomActive,
                isDisabled: model.isChangingTranslationTarget,
                onSelect: { select(.custom) }
            ) {
                if isCustomActive,
                    store.hasSavedSettings,
                    case .failed(_, let message) = model
                        .translationReadiness
                {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if isCustomActive {
                customAPIForm
                    .transition(
                        .opacity.combined(with: .move(edge: .top))
                    )
                    .padding(.top, 6)
            }
        }
        .animation(
            .easeOut(duration: 0.18),
            value: isCustomActive
        )
    }

    private func select(_ provider: OnlineTranslationProvider) {
        guard model.activeModelID != provider.rawValue else { return }
        Task {
            await model.setTranslationModel(
                provider.rawValue,
                for: model.translationTarget
            )
        }
    }

    private var customAPIForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(
                "API 地址，例如 https://example.com/v1",
                text: $store.endpointInput
            )
            .textFieldStyle(.roundedBorder)
            TextField(
                "模型名",
                text: $store.modelInput
            )
            .textFieldStyle(.roundedBorder)
            SecureField(
                "API Key（保存到本机钥匙串）",
                text: $store.apiKeyInput
            )
            .textFieldStyle(.roundedBorder)
            HStack(spacing: 10) {
                Button("保存并启用") {
                    Task {
                        await store.saveAndEnable()
                    }
                }
                .controlSize(.small)
                if let message = store.statusMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(
                            store.statusIsError ? Color.red : Color.secondary
                        )
                }
                Spacer()
            }
        }
    }
}

private struct LocalModelRows: View {
    let model: MainWindowModel
    let onManageModels: () -> Void

    private var localModels: [PluginManifest] {
        model.compatibleTranslationPlugins
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if localModels.isEmpty {
                Text("未安装离线模型")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(localModels, id: \.id) { plugin in
                    EngineOptionRow(
                        title: plugin.name,
                        tag: plugin.source == .local
                            ? "本地导入"
                            : "已安装",
                        isActive: model.isActiveTranslationModel(
                            plugin
                        ),
                        isDisabled:
                            model.isChangingTranslationTarget,
                        onSelect: {
                            guard !model.isActiveTranslationModel(
                                plugin
                            ) else { return }
                            Task {
                                await model.setTranslationModel(
                                    plugin.id,
                                    for: model.translationTarget
                                )
                            }
                        }
                    ) {
                        EmptyView()
                    }
                }
            }

            HStack {
                Spacer()
                Button("前往模型库管理") {
                    onManageModels()
                }
                .buttonStyle(.link)
                .controlSize(.small)
            }
        }
    }
}

// MARK: - Strategy and speech

private struct TranslationStrategyAndSpeechCard: View {
    let model: MainWindowModel

    var body: some View {
        SettingsCard("翻译策略与语音", systemImage: "slider.horizontal.3") {
            VStack(spacing: 0) {
                if model.translationTarget.supportsDictionaryRouting {
                    modeRow
                    Divider()
                }
                autoSpeechRow
                if model.generalPreferences.autoSpeechEnabled {
                    Divider()
                    voiceRow
                    Divider()
                    speechRateRow
                    Divider()
                    autoSpeechDelayRow
                }
            }
        }
    }

    private var modeRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 20) {
                Text("翻译模式")
                Spacer(minLength: 24)
                Picker(
                    "翻译模式",
                    selection: Binding(
                        get: { model.translationMode },
                        set: { model.setTranslationMode($0) }
                    )
                ) {
                    ForEach(TranslationMode.allCases, id: \.self) {
                        mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 300, alignment: .trailing)
            }
            Text(model.translationMode.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 10)
    }

    private var autoSpeechRow: some View {
        HStack(spacing: 20) {
            Text("自动朗读")
            Spacer()
            Toggle(
                "自动朗读",
                isOn: Binding(
                    get: {
                        model.generalPreferences.autoSpeechEnabled
                    },
                    set: {
                        model.generalPreferences.setAutoSpeechEnabled(
                            $0
                        )
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.vertical, 10)
    }

    private var voiceRow: some View {
        HStack(spacing: 20) {
            Text(model.translationTarget.supportsSpeechAccents
                ? "口音"
                : "音色")
            Spacer(minLength: 24)
            if model.translationTarget.supportsSpeechAccents {
                Picker(
                    "口音",
                    selection: Binding(
                        get: {
                            model.generalPreferences.speechAccent
                        },
                        set: { accent in
                            guard model.generalPreferences.speechAccent
                                != accent
                            else { return }
                            model.generalPreferences.setSpeechAccent(
                                accent
                            )
                            model.previewTranslationSpeech()
                        }
                    )
                ) {
                    ForEach(
                        TranslationSpeechAccent.allCases,
                        id: \.self
                    ) { accent in
                        Text(accent.title).tag(accent)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 300, alignment: .trailing)
            } else {
                Picker(
                    "音色",
                    selection: Binding(
                        get: {
                            model.generalPreferences
                                .speechVoiceIdentifier(
                                    for: model.translationTarget
                                )
                        },
                        set: { voiceIdentifier in
                            guard
                                model.generalPreferences
                                .speechVoiceIdentifier(
                                    for: model.translationTarget
                                ) != voiceIdentifier
                            else { return }
                            model.generalPreferences
                                .setSpeechVoiceIdentifier(
                                    voiceIdentifier,
                                    for: model.translationTarget
                                )
                            model.previewTranslationSpeech()
                        }
                    )
                ) {
                    Text("系统默认")
                        .tag(String?.none)
                    ForEach(speechVoices) { voice in
                        Text(voice.name)
                            .tag(Optional(voice.id))
                    }
                }
                .labelsHidden()
                .frame(width: 220, alignment: .trailing)
            }
        }
        .padding(.vertical, 10)
        .onChange(of: model.translationTarget, initial: true) {
            normalizeSpeechVoiceSelection()
        }
    }

    private var speechRateRow: some View {
        HStack(spacing: 20) {
            Text("语速")
            Spacer(minLength: 24)
            Picker(
                "朗读语速",
                selection: Binding(
                    get: { model.generalPreferences.speechRate },
                    set: {
                        model.generalPreferences.setSpeechRate($0)
                    }
                )
            ) {
                ForEach(
                    TranslationSpeechRate.allCases,
                    id: \.self
                ) { rate in
                    Text(rate.title).tag(rate)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 300, alignment: .trailing)
        }
        .padding(.vertical, 10)
    }

    private var autoSpeechDelayRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("停顿时间")
                Spacer()
                Text(
                    String(
                        format: "%.1f 秒",
                        model.generalPreferences.autoSpeechDelay
                    )
                )
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
            Slider(
                value: Binding(
                    get: {
                        model.generalPreferences.autoSpeechDelay
                    },
                    set: {
                        model.generalPreferences.setAutoSpeechDelay($0)
                    }
                ),
                in: GeneralPreferences.autoSpeechDelayRange,
                step: 0.1
            )
        }
        .padding(.vertical, 10)
    }

    private var speechVoices: [TranslationSpeechVoiceOption] {
        TranslationSpeechVoiceCatalog.voices(
            for: model.translationTarget
        )
    }

    private func normalizeSpeechVoiceSelection() {
        guard !model.translationTarget.supportsSpeechAccents else {
            return
        }
        let target = model.translationTarget
        guard
            let selected =
                model.generalPreferences.speechVoiceIdentifier(
                    for: target
                ),
            !speechVoices.contains(where: { $0.id == selected })
        else {
            return
        }
        model.generalPreferences.setSpeechVoiceIdentifier(
            nil,
            for: target
        )
    }
}