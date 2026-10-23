import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Answers questions typed into the quick switcher with Apple Intelligence's
/// on-device model, the one Siri uses, streamed into the panel as it writes.
/// Siri itself cannot be embedded in another app; this is the same model,
/// answering in place. Nothing leaves the Mac.
///
/// One conversation per opening of the panel, so a follow-up question can
/// lean on the answer before it.
@MainActor
final class Assistant: ObservableObject {
    @Published private(set) var question: String?
    @Published private(set) var answer = ""
    @Published private(set) var isResponding = false
    @Published private(set) var failure: String?

    /// What to tell the model about this Mac: routines, active browser and
    /// account. Read at the start of each conversation.
    var context: () -> String = { "" }

    private var task: Task<Void, Never>?
    private var session: AnyObject?

    /// Why it cannot answer here, or nil when it can.
    var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(.appleIntelligenceNotEnabled):
                return "Turn on Apple Intelligence in System Settings to ask questions here."
            case .unavailable(.deviceNotEligible):
                return "This Mac does not support Apple Intelligence."
            case .unavailable(.modelNotReady):
                return "Apple Intelligence is still downloading its model. Try again shortly."
            case .unavailable:
                return "Apple Intelligence is not available right now."
            }
        }
        #endif
        return "Answers need macOS 26 or later with Apple Intelligence."
    }

    var isAvailable: Bool { unavailableReason == nil }

    func ask(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        task?.cancel()
        question = prompt
        answer = ""
        failure = nil
        if let reason = unavailableReason {
            failure = reason
            return
        }
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            let session = (self.session as? LanguageModelSession) ?? LanguageModelSession(instructions: instructions())
            self.session = session
            isResponding = true
            task = Task { [weak self] in
                do {
                    for try await snapshot in session.streamResponse(to: prompt) {
                        guard let self, !Task.isCancelled else { return }
                        self.answer = snapshot.content
                    }
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.failure = Self.describe(error)
                    // A failed turn can leave the conversation unusable; start afresh next time.
                    self.session = nil
                }
                self?.isResponding = false
            }
        }
        #endif
    }

    /// Clears the answer; `forget` also ends the conversation.
    func reset(forget: Bool = false) {
        task?.cancel()
        task = nil
        question = nil
        answer = ""
        failure = nil
        isResponding = false
        if forget { session = nil }
    }

    private func instructions() -> String {
        """
        You answer questions typed into Tideline's quick switcher, a Spotlight-style panel on the user's Mac. \
        Answer directly and briefly: one to three sentences, or a short list when that is clearer. \
        Use plain text; Markdown bold and lists are fine, headings are not. \
        If a question is about this Mac's setup, use the facts below; do not claim to have changed anything, \
        because you cannot take actions. Today is \(Date().formatted(date: .complete, time: .omitted)).

        \(context())
        """
    }

    #if canImport(FoundationModels)
    @available(macOS 26, *)
    private static func describe(_ error: Error) -> String {
        guard let error = error as? LanguageModelSession.GenerationError else { return error.localizedDescription }
        switch error {
        case .guardrailViolation, .refusal:
            return "Apple Intelligence would not answer that."
        case .exceededContextWindowSize:
            return "That conversation got too long. Close the panel and ask again."
        case .unsupportedLanguageOrLocale:
            return "Apple Intelligence does not support that language yet."
        default:
            return error.localizedDescription
        }
    }
    #else
    private static func describe(_ error: Error) -> String { error.localizedDescription }
    #endif
}
