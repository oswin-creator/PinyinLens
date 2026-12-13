# PinyinLens

<img src="App/PinyinLens/AppIcon.icon/Assets/pinyin-lens.png" width="120" alt="PinyinLens">

PinyinLens 1.0 是一款为中文母语者打造的 macOS 多语种学习工具。输入中文拼音时，
译文会出现在候选栏旁，不打断输入。它不替换输入法，也不会改变你的输入习惯。

## 核心特性

- **随手可见**：在拼音候选旁显示当前目标语言译文，不打断输入。
- **多语种目标**：默认英语，支持日语、西班牙语、法语、德语、俄语和韩语。
- **覆盖词句**：支持常用词语、短语和短句翻译，短句给出自然译文。
- **词性提示**：英语模式下选中单词时显示简洁的英文词性缩写。
- **离线可用**：系统翻译、内置词典（CC-CEDICT、ECDICT）和本地模型均可在本机运行。
- **按需增强**：可选安装 OPUS-MT 或 MLX 模型，灵活切换翻译来源。
- **插入与朗读**：可将译文插入当前位置，也可手动或自动朗读。
- **隐私友好**：仅读取当前候选，不读取正文，不保存输入历史；安全输入场景自动跳过。

## 系统要求

- Apple Silicon（仅支持 arm64）。
- macOS 15 或更新版本。

## 安装

从 [GitHub Releases](https://github.com/oswin-creator/PinyinLens/releases/latest)
下载 DMG 或 PKG，安装后把 PinyinLens 用于日常输入即可。

### 首次打开说明

发布包为无 Developer ID 签名、未公证的 ad-hoc 构建。macOS 可能在首次打开时
阻止运行。若出现“无法打开”提示，可执行：

```bash
xattr -cr /Applications/PinyinLens.app
```

然后重新打开 PinyinLens，或在系统提示中选择允许一次。

首次使用：

1. 打开 PinyinLens。
2. 在 **系统设置 → 隐私与安全性 → 辅助功能** 中打开 PinyinLens 的开关，然后重新打开应用。
3. 切换到中文拼音，输入“你好”；候选栏旁出现英语译文即表示安装成功。

## 从源码构建

需要 macOS 26、Apple Silicon、Xcode 26 和 XcodeGen：

```bash
git clone https://github.com/oswin-creator/PinyinLens.git
cd PinyinLens
./scripts/run.sh
```

`run.sh` 会安装开发插件、重新生成 Xcode 工程、执行 Debug 构建并启动唯一实例。
日常迭代可用 `./scripts/dev.sh`，完整回归用 `./scripts/test.sh`。

修改代码前，建议先阅读
[架构设计](docs/ARCHITECTURE.md) 和
[macOS 兼容性](docs/MACOS-COMPATIBILITY.md)。

## 隐私

- 默认使用 Apple 本地翻译；只读取输入法候选，不读取输入框正文或选中文字内容。
- 不截图，不安装键盘事件监听；在密码框、终端安全输入等场景中自动跳过。
- 不保存候选文本、翻译结果或输入历史。
- 本地模型推理不联网。

## 输入法支持

| 输入法 | 支持程度 | 说明 |
| --- | --- | --- |
| Apple 简体拼音 | ⭐⭐⭐⭐⭐ | 开箱即用 |
| 微信输入法 | ⭐⭐⭐⭐⭐ | 开箱即用 |
| 豆包输入法 | ⭐⭐⭐⭐⭐ | 开箱即用 |
| 讯飞输入法 | ⭐⭐⭐⭐⭐ | 开箱即用 |
| 搜狗输入法 | ⭐⭐⭐⭐ | 开箱即用 |
| Rime / 鼠须管 | ⭐⭐⭐⭐ | 需在软件内安装候选读取支持 |
| 其他输入法 | ⭐⭐⭐ | 视候选结构而定 |

## 许可证

PinyinLens 源代码采用 [MIT License](LICENSE)。内置词典、可选翻译模型和第三方
运行库继续遵循各自随附的许可证与署名要求。

## 致谢

本项目在开源项目 Glint（MIT License，Copyright (c) 2026 Jhon_Walker）的基础上
重命名并发展而来，特此致谢。原项目的完整版权声明保留在 [LICENSE](LICENSE) 中。
