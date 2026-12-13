import Foundation
import PinyinLensCore
import OSLog

private let runtimeLogger = Logger(
    subsystem: "com.local.pinyinlens",
    category: "TranslationRuntime"
)

/// Resolves an explicitly selected model into a concrete local runtime.
public actor TranslationRuntime: TranslationEngine {
    public typealias ModelResolver =
        @Sendable (_ modelID: String) async ->
        ResolvedTranslationModel?

    /// Test seam: builds the engine for an online provider. Production
    /// defaults to `OnlineTranslationEngine`; unit tests inject a fake
    /// so rate-limit fallback is verifiable without network access.
    typealias OnlineEngineFactory =
        @Sendable (_ provider: OnlineTranslationProvider) throws
            -> any TranslationEngine

    private let systemEngine: (any TranslationEngine)?
    private let onlineEngineFactory: OnlineEngineFactory?
    private let modelResolver: ModelResolver
    private var activeModel: ResolvedTranslationModel?
    private var activeSystemModelID: String?
    private var activeOnlineModelID: String?
    private var activeEngine: (any TranslationEngine)?
    private(set) var activeDirection: TranslationDirection?
    private(set) var lastError: String?
    private var preparationGeneration: UInt64 = 0

    public init(
        systemEngine: (any TranslationEngine)? = nil,
        modelResolver: @escaping ModelResolver
    ) {
        self.init(
            systemEngine: systemEngine,
            onlineEngineFactory: nil,
            modelResolver: modelResolver
        )
    }

    init(
        systemEngine: (any TranslationEngine)? = nil,
        onlineEngineFactory: OnlineEngineFactory?,
        modelResolver: @escaping ModelResolver
    ) {
        self.systemEngine = systemEngine
        self.onlineEngineFactory = onlineEngineFactory
        self.modelResolver = modelResolver
    }

    @discardableResult
    public func prepare(
        modelID: String,
        direction: TranslationDirection
    ) async -> String? {
        preparationGeneration &+= 1
        let generation = preparationGeneration

        if modelID == SystemTranslationModel.appleTranslationID {
            guard let systemEngine else {
                clearActiveRuntime()
                lastError = "系统翻译不支持当前方向"
                return lastError
            }
            let supportsDirection = await systemEngine.supports(
                direction
            )
            guard generation == preparationGeneration else {
                return nil
            }
            guard supportsDirection else {
                clearActiveRuntime()
                lastError = "系统翻译不支持当前方向"
                return lastError
            }
            activeEngine = systemEngine
            activeDirection = direction
            activeSystemModelID = modelID
            activeOnlineModelID = nil
            activeModel = nil
            lastError = nil
            runtimeLogger.notice(
                "prepare system target=\(direction.target.rawValue, privacy: .public)"
            )
            return nil
        }

        if let provider = OnlineTranslationProvider(rawValue: modelID) {
            clearActiveRuntime()
            do {
                activeEngine = try onlineEngineFactory?(provider)
                    ?? OnlineTranslationEngine(provider: provider)
                activeOnlineModelID = modelID
                activeDirection = direction
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
            return lastError
        }

        guard let descriptor = await modelResolver(modelID) else {
            guard generation == preparationGeneration else {
                return nil
            }
            clearActiveRuntime()
            lastError = "未找到所选翻译模型"
            return lastError
        }
        guard generation == preparationGeneration else {
            return nil
        }
        guard descriptor.supportedDirections.contains(direction) else {
            clearActiveRuntime()
            lastError = "当前模型不支持目标语言"
            runtimeLogger.error(
                "prepare rejected model=\(modelID, privacy: .public) target=\(direction.target.rawValue, privacy: .public)"
            )
            return lastError
        }

        let engine: any TranslationEngine
        do {
            engine = try makeEngine(
                for: descriptor,
                direction: direction
            )
        } catch {
            guard generation == preparationGeneration else {
                return nil
            }
            clearActiveRuntime()
            lastError = error.localizedDescription
            runtimeLogger.error(
                "prepare failed model=\(modelID, privacy: .public) target=\(direction.target.rawValue, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
            return lastError
        }
        guard generation == preparationGeneration else {
            return nil
        }

        // Release the previous multi-gigabyte container before committing
        // the latest successfully prepared runtime.
        clearActiveRuntime()
        activeModel = descriptor
        activeDirection = direction
        activeEngine = engine
        lastError = nil
        runtimeLogger.notice(
            "prepare model=\(modelID, privacy: .public) target=\(direction.target.rawValue, privacy: .public)"
        )
        return nil
    }

    public func supports(
        _ direction: TranslationDirection
    ) async -> Bool {
        if let activeEngine,
            activeDirection == direction
        {
            return await activeEngine.supports(direction)
        }
        if let systemEngine,
            await systemEngine.supports(direction)
        {
            return true
        }
        return false
    }

    public func releaseResources(for modelID: String) {
        if activeSystemModelID == modelID || activeOnlineModelID == modelID {
            clearActiveRuntime()
            lastError = nil
            return
        }
        guard activeModel?.modelID == modelID else { return }
        clearActiveRuntime()
        lastError = nil
    }

    /// Verifies that a model can actually load and run without replacing or
    /// disturbing the currently active runtime.
    @discardableResult
    public func validate(
        modelID: String,
        direction: TranslationDirection
    ) async -> String? {
        if modelID == SystemTranslationModel.appleTranslationID {
            guard let systemEngine else {
                return "系统翻译不支持当前方向"
            }
            return await systemEngine.supports(direction)
                ? nil
                : "系统翻译不支持当前方向"
        }

        guard let descriptor = await modelResolver(modelID) else {
            return "未找到所选翻译模型"
        }
        guard descriptor.supportedDirections.contains(direction) else {
            return "当前模型不支持目标语言"
        }

        do {
            try Task.checkCancellation()
            let engine = try makeEngine(
                for: descriptor,
                direction: direction
            )
            if let mlxEngine = engine as? MLXTranslationEngine {
                try await mlxEngine.warmUp(target: direction.target)
            }
            try Task.checkCancellation()
            runtimeLogger.notice(
                "validate model=\(modelID, privacy: .public) target=\(direction.target.rawValue, privacy: .public)"
            )
            return nil
        } catch {
            if Task.isCancelled {
                return nil
            }
            runtimeLogger.error(
                "validate failed model=\(modelID, privacy: .public) target=\(direction.target.rawValue, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
            return error.localizedDescription
        }
    }

    public func translate(
        _ request: TranslationRequest
    ) async throws -> TranslationResult? {
        try Task.checkCancellation()

        if activeDirection == request.direction,
            let activeEngine
        {
            do {
                if let result = try await activeEngine.translate(request) {
                    try Task.checkCancellation()
                    lastError = nil
                    return result
                }
            } catch {
                try Task.checkCancellation()
                // Online engines (Google / Index) can be rate-limited
                // (HTTP 429), unhealthy (5xx) or unreachable. Answer this
                // single request from the ready local Apple system
                // translation instead of surfacing the failure.
                if let fallback = try await systemFallbackForResult(
                    request
                ) {
                    return fallback
                }
                lastError = error.localizedDescription
                runtimeLogger.error(
                    "translate failed target=\(request.direction.target.rawValue, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
                )
            }
        }

        if let lastError {
            runtimeLogger.error(
                "translate returning stored failure target=\(request.direction.target.rawValue, privacy: .public)"
            )
            throw NSError(
                domain: "PinyinLens.TranslationRuntime",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: lastError]
            )
        }
        guard activeDirection == request.direction else {
            runtimeLogger.error(
                "translate direction mismatch request=\(request.direction.target.rawValue, privacy: .public) active=\(self.activeDirection?.target.rawValue ?? "none", privacy: .public)"
            )
            throw PinyinLensError.engineUnavailable
        }
        throw PinyinLensError.engineUnavailable
    }

    /// Silent per-request fallback for failing online engines: when the
    /// active online model (Google / Index) raises a rate limit, server
    /// error or network failure, the local Apple system translation —
    /// when it is ready for this direction — answers this single
    /// request. User settings are never changed, and a failing fallback
    /// simply lets the original error surface.
    private func systemFallbackForResult(
        _ request: TranslationRequest
    ) async throws -> TranslationResult? {
        guard let activeOnlineModelID,
            activeOnlineModelID.hasPrefix("online-"),
            let systemEngine,
            await systemEngine.supports(request.direction)
        else {
            return nil
        }
        do {
            guard
                let result = try await systemEngine.translate(request)
            else {
                return nil
            }
            try Task.checkCancellation()
            lastError = nil
            runtimeLogger.info(
                "online engine unavailable, Apple system translation answered target=\(request.direction.target.rawValue, privacy: .public) online_model=\(activeOnlineModelID, privacy: .public)"
            )
            return result
        } catch {
            if error is CancellationError {
                throw error
            }
            runtimeLogger.debug(
                "system fallback unavailable target=\(request.direction.target.rawValue, privacy: .public)"
            )
            return nil
        }
    }

    private func clearActiveRuntime() {
        activeEngine = nil
        activeModel = nil
        activeSystemModelID = nil
        activeOnlineModelID = nil
        activeDirection = nil
    }

    private func makeEngine(
        for model: ResolvedTranslationModel,
        direction: TranslationDirection
    ) throws -> any TranslationEngine {
        switch model.storage {
        case let .mlx(directory, promptProfile):
            return MLXTranslationEngine(
                modelDirectory: directory,
                modelID: model.modelID,
                promptProfile: promptProfile,
                supportedTargets: Set(
                    model.supportedDirections.map(\.target)
                )
            )
        case let .ctranslate2(directory):
            return try CTranslate2Engine(
                direction: direction,
                modelDirectory: directory
            )
        }
    }
}
