import Foundation

// MARK: - AIService

/// Who sorts tabs and answers requests: the user's choice.
public enum AIService: String, CaseIterable {
    /// The `claude` command on this Mac, with the login it already has.
    case claudeCode
    case claudeAPI
    /// OpenAI, or any of the services and local servers with the same API.
    case openAICompatible

    public var name: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .claudeAPI: return "Claude API"
        case .openAICompatible: return "OpenAI-Compatible API"
        }
    }

    /// The first one is used until the user enters another.
    public var knownAddresses: [String] {
        switch self {
        case .claudeCode: return []
        case .claudeAPI: return ["https://api.anthropic.com"]
        case .openAICompatible:
            return [
                "https://api.openai.com/v1", "https://openrouter.ai/api/v1", "https://api.deepseek.com/v1",
                "http://localhost:11434/v1", "http://localhost:1234/v1",
            ]
        }
    }

    /// Offered before the service has been asked for its list.
    public var knownModels: [String] {
        switch self {
        case .claudeCode: return ["sonnet", "opus", "haiku"]
        case .claudeAPI: return ["claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"]
        case .openAICompatible: return []
        }
    }
}

// MARK: - AIClient

/// One question to a model that can answer with text and do nothing else.
public protocol AIClient: AnyObject {
    /// Ask and wait for the answer. Blocking: call off the main thread, once
    /// per instance.
    func ask(_ prompt: String, systemPrompt: String) throws -> String
    func cancel()
}

public enum AIFailure: Error, Equatable {
    /// Something the user can put right in Settings.
    case notSetUp(String)
    case cancelled
    case timedOut
    case failed(String)

    public var message: String {
        switch self {
        case .notSetUp(let detail): return detail
        case .cancelled: return "Cancelled."
        case .timedOut: return "The AI took too long to answer."
        case .failed(let detail): return detail.isEmpty ? "The AI couldn't answer." : "The AI couldn't answer: \(detail)"
        }
    }
}
