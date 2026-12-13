import AppKit
import Foundation
import PinyinLensCore
import SwiftUI

struct GeneralPage: View {
    let model: MainWindowModel
    @State private var updateModel: AppUpdateModel
    private let onCheckForUpdates: @MainActor () -> Void
    @State private var insertionShortcutError: String?
    @State private var speechShortcutError: String?

    init(
        model: MainWindowModel,
        appUpdateModel: AppUpdateModel = AppUpdateModel(),
        onCheckForUpdates: @MainActor @escaping () -> Void = {}
    ) {
        self.model = model
        self.onCheckForUpdates = onCheckForUpdates
        _updateModel = State(initialValue: appUpdateModel)
    }

    var body: some View {
        PageContainer {
            SettingsCard("快捷键", systemImage: "keyboard") {
                VStack(alignment: .leading, spacing: 0) {
                    shortcutRow(
                        title: "插入译文",
                        shortcut: model.generalPreferences
                            .insertionShortcut,
                        caption: "按触发键加数字插入对应译文。",
                        error: insertionShortcutError,
                        setShortcut: { shortcut in
                            insertionShortcutError =
                                model.generalPreferences
                                .setInsertionShortcut(shortcut)
                        },
                        clearShortcut: {
                            insertionShortcutError =
                                model.generalPreferences
                                .setInsertionShortcut(nil)
                        }
                    )

                    Divider()

                    shortcutRow(
                        title: "朗读译文",
                        shortcut: model.generalPreferences
                            .speechShortcut,
                        caption: "按触发键加数字朗读对应译文。",
                        error: speechShortcutError,
                        setShortcut: { shortcut in
                            speechShortcutError =
                                model.generalPreferences
                                .setSpeechShortcut(shortcut)
                        },
                        clearShortcut: {
                            speechShortcutError =
                                model.generalPreferences
                                .setSpeechShortcut(nil)
                        }
                    )
                }
            }

            SettingsCard("基础", systemImage: "gearshape") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 20) {
                        Text("登录时启动")
                        Spacer()
                        Toggle(
                            "登录时启动",
                            isOn: Binding(
                                get: { model.isLaunchAtLoginEnabled },
                                set: { model.setLaunchAtLoginEnabled($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityHint("登录 Mac 时自动启动 PinyinLens")
                    }

                    Divider()

                    HStack(spacing: 20) {
                        Text("显示菜单栏图标")
                        Spacer()
                        Toggle(
                            "显示菜单栏图标",
                            isOn: Binding(
                                get: {
                                    !model.generalPreferences
                                        .isMenuBarIconHidden
                                },
                                set: {
                                    model.generalPreferences
                                        .setMenuBarIconHidden(!$0)
                                }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    Divider()

                    HStack(spacing: 20) {
                        Text("显示 Dock 图标")
                        Spacer()
                        Toggle(
                            "显示 Dock 图标",
                            isOn: Binding(
                                get: {
                                    !model.generalPreferences
                                        .isDockIconHidden
                                },
                                set: {
                                    model.generalPreferences
                                        .setDockIconHidden(!$0)
                                }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    if model.generalPreferences.isDockIconHidden,
                        model.generalPreferences.isMenuBarIconHidden
                    {
                        Text("菜单栏和 Dock 图标均已隐藏，可从“应用程序”重新打开 PinyinLens。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let launchAtLoginMessage {
                        Divider()

                        HStack(spacing: 12) {
                            Text(launchAtLoginMessage)
                                .font(.caption)
                                .foregroundStyle(
                                    launchAtLoginNeedsAttention
                                        ? Color.orange
                                        : Color.secondary
                                )
                            Spacer()
                            if model.launchAtLoginRequiresApproval
                                || model.launchAtLoginError != nil
                            {
                                Button("打开登录项设置…") {
                                    model.openLoginItemsSettings()
                                }
                            }
                        }
                    }
                }
            }

            SettingsCard("权限与隐私", systemImage: "lock.shield") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "accessibility")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        Text("辅助功能")
                        Spacer()
                        Label(
                            model.accessibilityGranted
                                ? "已授权"
                                : "需要授权",
                            systemImage: model.accessibilityGranted
                                ? "checkmark.circle.fill"
                                : "exclamationmark.circle.fill"
                        )
                        .foregroundStyle(
                            model.accessibilityGranted
                                ? Color.secondary
                                : Color.orange
                        )
                        .font(.callout)
                    }

                    if !model.accessibilityGranted {
                        HStack(spacing: 10) {
                            Button(permissionAction.title) {
                                permissionAction.perform()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            Button("打开系统设置…") {
                                model.openAccessibilitySettings()
                            }
                            .buttonStyle(.link)
                            .controlSize(.small)
                            Spacer()
                        }
                        Text(permissionAction.guidance)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    Text("本地与系统引擎的翻译不出设备；在线引擎仅发送当前候选词用于翻译。")
                        .font(.callout)
                    Text("PinyinLens 不保存候选文本、翻译结果或输入历史。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            AboutSection(
                updateModel: updateModel,
                onCheckForUpdates: onCheckForUpdates
            )
        }
        .onAppear {
            model.refreshLaunchAtLogin()
        }
    }

    private func shortcutRow(
        title: String,
        shortcut: TranslationInsertionShortcut?,
        caption: String,
        error: String?,
        setShortcut: @escaping (TranslationInsertionShortcut?) -> Void,
        clearShortcut: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("\(title)触发键")
                Spacer(minLength: 24)
                TranslationShortcutRecorder(
                    shortcut: shortcut,
                    accessibilityLabel: "\(title)触发键"
                ) { recorded in
                    setShortcut(recorded)
                }
                Button("清除") {
                    clearShortcut()
                }
                .buttonStyle(.link)
                .disabled(shortcut == nil)
                .opacity(shortcut == nil ? 0 : 1)
                .accessibilityHidden(shortcut == nil)
            }

            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 10)
    }

    private var permissionAction: AccessibilityPermissionAction {
        AccessibilityPermissionAction(model: model)
    }

    private var launchAtLoginMessage: String? {
        if let error = model.launchAtLoginError {
            return error
        }
        switch model.launchAtLoginStatus {
        case .disabled, .enabled:
            return nil
        case .requiresApproval:
            return "登录项已注册，但需要在系统设置中允许 PinyinLens。"
        case .unavailable:
            return "尚未添加登录项。打开开关即可添加。"
        }
    }

    private var launchAtLoginNeedsAttention: Bool {
        model.launchAtLoginRequiresApproval
            || model.launchAtLoginError != nil
    }
}

private struct AboutSection: View {
    @State private var updateModel: AppUpdateModel
    private let onCheckForUpdates: @MainActor () -> Void
    @Environment(\.openURL) private var openURL

    private let repositoryURL = URL(
        string: "https://github.com/oswin-creator/PinyinLens"
    )!
    private let issuesURL = URL(
        string: "https://github.com/oswin-creator/PinyinLens/issues"
    )!

    init(
        updateModel: AppUpdateModel,
        onCheckForUpdates: @MainActor @escaping () -> Void
    ) {
        self.onCheckForUpdates = onCheckForUpdates
        _updateModel = State(initialValue: updateModel)
    }

    private var version: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "未知"
    }

    var body: some View {
        SettingsCard("关于 PinyinLens", systemImage: "info.circle") {
            VStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)

                Text("PinyinLens")
                    .font(.title3.weight(.semibold))
                Text("输入中文时，在候选旁查看对应的译文。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("版本 \(version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Button(updatePresentation.title) {
                    if let destinationURL =
                        updatePresentation.destinationURL
                    {
                        openURL(destinationURL)
                    } else {
                        onCheckForUpdates()
                    }
                }
                .controlSize(.small)
                .disabled(
                    !updatePresentation.isEnabled
                        || updateModel.isChecking
                )

                HStack(spacing: 28) {
                    Link(destination: repositoryURL) {
                        Label {
                            Text("GitHub 项目")
                        } icon: {
                            Image("GitHubMark")
                                .resizable()
                                .renderingMode(.template)
                                .scaledToFit()
                                .frame(width: 14, height: 14)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }

                    Link(destination: issuesURL) {
                        Label("问题反馈", systemImage: "bubble.left")
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                }
                .font(.callout)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
    }

    private var updatePresentation: AppUpdateMenuPresentation {
        updateModel.status.menuPresentation
    }
}