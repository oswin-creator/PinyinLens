import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

public enum TextCompositionState: Sendable, Equatable {
    case unknown
    case composing
    case inactive
}

public struct FocusSnapshot: Sendable, Equatable {
    public let caretRect: CGRect?
    public let elementFrame: CGRect?
    public let hasTextSelection: Bool
    public let compositionState: TextCompositionState
    public let isEditableTextInput: Bool
    public let processIdentifier: pid_t?
    public let usesProcessFallback: Bool
    public let focusContextIdentifier: UInt64?
    /// Caret (or composition-start) location used as the anchor for the
    /// committed-word diff. `nil` when unknown or when a real text selection
    /// is present.
    public let caretLocation: Int?
    /// Lightweight "text before caret" context: at most 32 characters
    /// immediately before `caretLocation`. `nil` when the host does not
    /// expose readable AX text or the read failed; an empty string means the
    /// caret sits at the very beginning of the document.
    public let textBeforeCaret: String?

    public init(
        caretRect: CGRect?,
        elementFrame: CGRect?,
        hasTextSelection: Bool = false,
        compositionState: TextCompositionState = .unknown,
        isEditableTextInput: Bool = false,
        processIdentifier: pid_t? = nil,
        usesProcessFallback: Bool = false,
        focusContextIdentifier: UInt64? = nil,
        caretLocation: Int? = nil,
        textBeforeCaret: String? = nil
    ) {
        self.caretRect = caretRect
        self.elementFrame = elementFrame
        self.hasTextSelection = hasTextSelection
        self.compositionState = compositionState
        self.isEditableTextInput = isEditableTextInput
        self.processIdentifier = processIdentifier
        self.usesProcessFallback = usesProcessFallback
        self.focusContextIdentifier = focusContextIdentifier
        self.caretLocation = caretLocation
        self.textBeforeCaret = textBeforeCaret
    }
}

struct CandidateScanGate: Sendable {
    static func allowsScanning(
        compositionState: TextCompositionState,
        isEditableTextInput: Bool,
        hasCaret: Bool,
        allowsProcessFallback: Bool = false
    ) -> Bool {
        if allowsProcessFallback {
            return true
        }
        switch compositionState {
        case .composing:
            return true
        case .inactive, .unknown:
            return isEditableTextInput || hasCaret
        }
    }
}

enum FocusResolutionPolicy {
    static func resolve(
        direct directSnapshot: FocusSnapshot?,
        allowsProcessFallback: Bool,
        fallback: () -> FocusSnapshot?
    ) -> FocusSnapshot? {
        if let directSnapshot,
            !directSnapshot.hasTextSelection,
            CandidateScanGate.allowsScanning(
                compositionState: directSnapshot.compositionState,
                isEditableTextInput:
                    directSnapshot.isEditableTextInput,
                hasCaret: directSnapshot.caretRect != nil
            )
        {
            return directSnapshot
        }
        if allowsProcessFallback,
            !(directSnapshot?.hasTextSelection ?? false),
            let fallbackSnapshot = fallback()
        {
            return fallbackSnapshot
        }
        return directSnapshot
    }
}

public struct FocusMonitor: Sendable {
    public init() {}

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let options =
            [
                "AXTrustedCheckOptionPrompt": prompt
            ] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func requestAccessibility() {
        _ = isAccessibilityTrusted(prompt: true)
    }

    public static func isSecureInputEnabled() -> Bool {
        IsSecureEventInputEnabled()
    }

    public func focusedApplicationProcessIdentifier() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        return Self.focusedApplicationProcessIdentifier(from: system)
    }

    public func snapshot() -> FocusSnapshot? {
        snapshot(shouldAbort: { false })
    }

    public func snapshot(
        shouldAbort: @Sendable () -> Bool
    ) -> FocusSnapshot? {
        guard !shouldAbort() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        let ownProcessIdentifier =
            ProcessInfo.processInfo.processIdentifier
        guard !shouldAbort() else { return nil }
        guard
            Self.focusedApplicationProcessIdentifier(from: system)
                != ownProcessIdentifier
        else {
            return nil
        }
        guard !shouldAbort() else { return nil }
        guard let focused = Self.axAttribute(system, kAXFocusedUIElementAttribute) else {
            return nil
        }
        guard !shouldAbort() else { return nil }
        guard let element = AXValueReader.element(focused) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(element, 0.25)
        var processIdentifier: pid_t = 0
        if AXUIElementGetPid(element, &processIdentifier) != .success {
            processIdentifier = 0
        }
        guard processIdentifier != ownProcessIdentifier else {
            return nil
        }
        guard !shouldAbort() else { return nil }
        let selectedRange = Self.selectedRange(of: element)
        let markedRange = Self.markedRange(of: element)
        let compositionState = Self.compositionState(for: markedRange)
        let caretLocation = Self.preCaretAnchorLocation(
            selectedRange: selectedRange,
            markedRange: markedRange
        )
        let isEditableTextInput = Self.isEditableTextInput(
            role: Self.role(of: element),
            editable: Self.boolAttribute(
                Self.axAttribute(element, "AXEditable")
            )
        )
        let hasTextSelection = Self.isTextSelection(
            selectedRange,
            markedRange: markedRange
        )
        guard !shouldAbort() else { return nil }
        let frame = Self.elementFrame(of: element)
        guard !shouldAbort() else { return nil }
        let caret =
            hasTextSelection
            ? nil
            : CaretGeometryPolicy.preferredRange(
                selectedRange: selectedRange,
                markedRange: markedRange
            ).flatMap {
                Self.caretRect(
                    for: $0,
                    markedRange: markedRange,
                    in: element,
                    elementFrame: frame,
                    shouldAbort: shouldAbort
                )
            }
        guard hasTextSelection || caret != nil || frame != nil else {
            return nil
        }
        guard !shouldAbort() else { return nil }
        let textBeforeCaret = hasTextSelection
            ? nil
            : Self.textBeforeCaret(
                of: element,
                selectedRange: selectedRange,
                markedRange: markedRange,
                shouldAbort: shouldAbort
            )
        return FocusSnapshot(
            caretRect: caret,
            elementFrame: frame,
            hasTextSelection: hasTextSelection,
            compositionState: compositionState,
            isEditableTextInput: isEditableTextInput,
            processIdentifier: processIdentifier > 0 ? processIdentifier : nil,
            focusContextIdentifier: UInt64(CFHash(element)),
            caretLocation: caretLocation,
            textBeforeCaret: textBeforeCaret
        )
    }

    public func processFallbackSnapshot() -> FocusSnapshot? {
        processFallbackSnapshot(shouldAbort: { false })
    }

    public func processFallbackSnapshot(
        shouldAbort: @Sendable () -> Bool
    ) -> FocusSnapshot? {
        guard !shouldAbort() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        let ownProcessIdentifier =
            ProcessInfo.processInfo.processIdentifier
        let processIdentifier: pid_t?
        guard !shouldAbort() else { return nil }
        if let focusedApplicationPID =
            Self.focusedApplicationProcessIdentifier(from: system)
        {
            processIdentifier = focusedApplicationPID
        } else {
            processIdentifier =
                NSWorkspace.shared.frontmostApplication?
                .processIdentifier
        }
        guard !shouldAbort() else { return nil }
        guard let processIdentifier,
            processIdentifier != ownProcessIdentifier
        else {
            return nil
        }
        return FocusSnapshot(
            caretRect: nil,
            elementFrame: nil,
            compositionState: .unknown,
            isEditableTextInput: false,
            processIdentifier: processIdentifier,
            usesProcessFallback: true
        )
    }

    private static func focusedApplicationProcessIdentifier(
        from system: AXUIElement
    ) -> pid_t? {
        guard
            let focusedApplication = axAttribute(
                system,
                kAXFocusedApplicationAttribute
            ),
            let application = AXValueReader.element(
                focusedApplication
            )
        else {
            return nil
        }
        var processIdentifier: pid_t = 0
        guard
            AXUIElementGetPid(application, &processIdentifier)
                == .success,
            processIdentifier > 0
        else {
            return nil
        }
        return processIdentifier
    }

    private static func axAttribute(_ element: AXUIElement, _ name: String) -> Any? {
        axAttributeReference(element, name)
    }

    private static func axAttributeReference(
        _ element: AXUIElement,
        _ name: String
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard result == .success else { return nil }
        return value
    }

    private static func rangeValue(_ value: Any?) -> NSRange? {
        guard let range = AXValueReader.range(value),
            range.location != NSNotFound
        else {
            return nil
        }
        return NSRange(location: range.location, length: max(0, range.length))
    }

    private static func selectedRange(of element: AXUIElement) -> NSRange? {
        rangeValue(axAttribute(element, kAXSelectedTextRangeAttribute))
    }

    private static func markedRange(of element: AXUIElement) -> NSRange? {
        rangeValue(
            axAttribute(
                element,
                "AXTextInputMarkedRange"
            )
        )
    }

    /// Number of characters read immediately before the caret for the
    /// committed-word diff context window.
    static let textBeforeCaretContextLength = 32

    /// The `kAXValueAttribute` fallback only reads documents up to this
    /// character count so huge documents are never copied expensively.
    static let textBeforeCaretFallbackMaximumCharacters = 4_096

    /// Anchor location for the lightweight "text before caret" read.
    ///
    /// - Plain caret (empty selection): the caret location itself.
    /// - IME composition (selection covering the marked range): the marked
    ///   range start, i.e. the text before the composition being built.
    /// - Real text selection or unknown ranges: `nil`.
    static func preCaretAnchorLocation(
        selectedRange: NSRange?,
        markedRange: NSRange?
    ) -> Int? {
        if let selectedRange,
            selectedRange.length == 0,
            isValidTextLocation(selectedRange.location)
        {
            return selectedRange.location
        }
        if let selectedRange, let markedRange,
            selectedRange.length > 0, markedRange.length > 0,
            selectedRange.location >= markedRange.location,
            NSMaxRange(selectedRange) <= NSMaxRange(markedRange),
            isValidTextLocation(markedRange.location)
        {
            return markedRange.location
        }
        return nil
    }

    private static func isValidTextLocation(_ location: Int) -> Bool {
        location != NSNotFound && location >= 0 && location < Int.max
    }

    /// Reads at most `textBeforeCaretContextLength` characters immediately
    /// before the caret (or composition start). Prefers the cheap
    /// `kAXStringForRangeParameterizedAttribute`; falls back to a bounded
    /// `kAXValueAttribute` read for hosts that do not support it. Returns
    /// `nil` when the host exposes no readable text at all.
    static func textBeforeCaret(
        of element: AXUIElement,
        selectedRange: NSRange?,
        markedRange: NSRange?,
        shouldAbort: () -> Bool
    ) -> String? {
        guard let location = preCaretAnchorLocation(
            selectedRange: selectedRange,
            markedRange: markedRange
        ) else {
            return nil
        }
        let start = max(0, location - textBeforeCaretContextLength)
        let length = location - start
        if let text = stringForRange(
            of: element,
            location: start,
            length: length
        ) {
            return text
        }
        guard !shouldAbort() else { return nil }
        // Fallback for hosts without AXStringForRange: read the element
        // value, but only for small documents.
        guard supportsSmallDocument(of: element) else { return nil }
        guard let value = axAttribute(element, kAXValueAttribute) as? String
        else {
            return nil
        }
        let characters = value as NSString
        guard characters.length >= location else { return nil }
        return characters.substring(with: NSRange(location: start, length: length))
    }

    private static func stringForRange(
        of element: AXUIElement,
        location: Int,
        length: Int
    ) -> String? {
        var cfRange = CFRange(location: location, length: length)
        guard let axRange = AXValueCreate(.cfRange, &cfRange) else {
            return nil
        }
        var value: CFTypeRef?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            axRange,
            &value
        )
        guard result == .success else { return nil }
        if let text = value as? String {
            return text
        }
        if let text = value as? NSString {
            return text as String
        }
        return nil
    }

    private static func supportsSmallDocument(of element: AXUIElement) -> Bool {
        guard let value = axAttribute(element, kAXNumberOfCharactersAttribute)
        else {
            // Unknown document size: allow the bounded fallback read.
            return true
        }
        guard let number = value as? NSNumber else { return true }
        let characters = number.int64Value
        guard characters >= 0 else { return true }
        return characters <= Int64(textBeforeCaretFallbackMaximumCharacters)
    }

    static func isTextSelection(
        _ selectedRange: NSRange?,
        markedRange: NSRange?
    ) -> Bool {
        guard let selectedRange, selectedRange.length > 0 else {
            return false
        }
        // IME composition also exposes a non-empty selected range. Only
        // selections outside the marked-text range are real user selections.
        guard let markedRange,
            markedRange.length > 0,
            selectedRange.location >= markedRange.location,
            NSMaxRange(selectedRange) <= NSMaxRange(markedRange)
        else {
            return true
        }
        return false
    }

    static func compositionState(
        for markedRange: NSRange?
    ) -> TextCompositionState {
        guard let markedRange else { return .unknown }
        return markedRange.length > 0 ? .composing : .inactive
    }

    static func isEditableTextInput(
        role: String?,
        editable: Bool?
    ) -> Bool {
        if editable == true {
            return true
        }
        guard let role else { return false }
        return [
            kAXTextFieldRole,
            kAXTextAreaRole,
            kAXComboBoxRole,
        ]
        .map { $0 as String }
        .contains(role)
    }

    private static func role(of element: AXUIElement) -> String? {
        axAttribute(element, kAXRoleAttribute) as? String
    }

    private static func boolAttribute(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func caretRect(
        for range: NSRange,
        markedRange: NSRange?,
        in element: AXUIElement,
        elementFrame: CGRect?,
        shouldAbort: () -> Bool
    ) -> CGRect? {
        let rangeBounds = bounds(for: range, in: element)
        let markerBounds =
            CaretGeometryPolicy.shouldReadMarker(
                rangeBounds: rangeBounds,
                rangeLength: range.length
            )
            ? textMarkerBounds(in: element)
            : nil
        if let caret = CaretGeometryPolicy.preferred(
            rangeBounds: rangeBounds,
            markerBounds: markerBounds,
            elementFrame: elementFrame
        ) {
            return caret
        }
        // Some editors only return geometry for non-empty ranges. Read
        // adjacent character bounds without asking for the text itself.
        guard !shouldAbort(), let elementFrame else { return nil }
        if let lastCharacterRange =
            CaretGeometryPolicy.lastMarkedCharacterRange(markedRange),
            let caret = CaretGeometryPolicy.caretFromTextBounds(
                bounds(for: lastCharacterRange, in: element),
                elementFrame: elementFrame
            )
        {
            return caret
        }
        guard !shouldAbort(), range.length == 0,
            (0..<Int.max).contains(range.location)
        else { return nil }

        let following = NSRange(location: range.location, length: 1)
        if let caret = CaretGeometryPolicy.caretFromTextBounds(
            bounds(for: following, in: element),
            elementFrame: elementFrame,
            atLeadingEdge: true
        ) {
            return caret
        }
        guard !shouldAbort(), range.location > 0 else { return nil }
        let preceding = NSRange(location: range.location - 1, length: 1)
        return CaretGeometryPolicy.caretFromTextBounds(
            bounds(for: preceding, in: element),
            elementFrame: elementFrame
        )
    }

    private static func bounds(
        for range: NSRange,
        in element: AXUIElement
    ) -> CGRect? {
        var cfRange = CFRange(
            location: range.location,
            length: range.length
        )
        guard let axRange = AXValueCreate(.cfRange, &cfRange) else {
            return nil
        }
        var value: CFTypeRef?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            axRange,
            &value
        )
        return result == .success
            ? AXValueReader.rect(value)
            : nil
    }

    private static func textMarkerBounds(
        in element: AXUIElement
    ) -> CGRect? {
        guard
            let markerRange = axAttributeReference(
                element,
                kAXSelectedTextMarkerRangeAttribute as String
            )
        else {
            return nil
        }
        guard CFGetTypeID(markerRange) == AXTextMarkerRangeGetTypeID()
        else {
            return nil
        }
        var value: CFTypeRef?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForTextMarkerRangeParameterizedAttribute
                as CFString,
            markerRange,
            &value
        )
        guard result == .success else {
            return nil
        }
        return AXValueReader.rect(value)
    }

    private static func elementFrame(of element: AXUIElement) -> CGRect? {
        if let rect = AXValueReader.rect(axAttribute(element, "AXFrame")) {
            return rect
        }

        guard let positionValue = axAttribute(element, kAXPositionAttribute),
            let sizeValue = axAttribute(element, kAXSizeAttribute),
            let point = AXValueReader.point(positionValue),
            let size = AXValueReader.size(sizeValue)
        else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }
}
