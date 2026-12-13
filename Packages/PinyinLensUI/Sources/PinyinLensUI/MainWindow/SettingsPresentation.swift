import PinyinLensCore

extension TranslationMode {
    var title: String {
        switch self {
        case .smartFusion:
            "智能融合"
        case .dictionaryFirst:
            "词典优先"
        case .modelFirst:
            "模型优先"
        }
    }

    var explanation: String {
        switch self {
        case .smartFusion:
            "综合模型与词典结果，优先采用一致的译法。"
        case .dictionaryFirst:
            "单词和短语先查词典，短句优先使用模型。"
        case .modelFirst:
            "先使用当前翻译模型，无结果时查词典。"
        }
    }
}

extension CandidateTranslationScope {
    func explanation(
        for target: TranslationTarget
    ) -> String {
        switch self {
        case .selected:
            return "只翻译当前高亮的候选词。"
        case .row:
            return "翻译候选栏整行的候选词。"
        }
    }

    var title: String {
        switch self {
        case .selected:
            "仅选中项"
        case .row:
            "整行"
        }
    }

    var explanation: String {
        explanation(for: .english)
    }
}