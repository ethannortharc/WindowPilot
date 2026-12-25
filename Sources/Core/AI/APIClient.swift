import Foundation

// MARK: - APIClient

/// One question over HTTP, to the Claude API or an OpenAI-compatible one.
///
/// The model is offered no tools. Nothing is cached, and redirects are not
/// followed: the key and the titles go to the address the user entered or
/// nowhere.
public final class APIClient: AIClient {

    private let service: AIService
    private let address: APIAddress
    /// Read when it is first needed, off the main thread: the Keychain may have
    /// to ask the user.
    private lazy var key = readKey()
    private let readKey: () -> String
    private let model: String
    private let timeout: TimeInterval

    private static let needsKey = "The AI service needs an API key."

    private let lock = NSLock()
    private var task: URLSessionTask?
    private var isCancelled = false

    /// - Parameter timeout: generous, for models that run on the user's Mac.
    public init(service: AIService, address: APIAddress, key: @escaping @autoclosure () -> String, model: String, timeout: TimeInterval = 120) {
        self.service = service
        self.address = address
        self.readKey = key
        self.model = model
        self.timeout = timeout
    }

    public func ask(_ prompt: String, systemPrompt: String) throws -> String {
        guard !model.isEmpty else { throw AIFailure.notSetUp("Choose the AI's model in Settings.") }
        // Others may do without one.
        guard service != .claudeAPI || !key.isEmpty else { throw AIFailure.notSetUp(Self.needsKey) }
        do {
            return try Self.answer(from: send(question(prompt, systemPrompt: systemPrompt, isPlain: false)), of: service)
        } catch let refusal as Refusal where refusal.status == 400 || refusal.status == 422 {
            // Not every model and server knows the extras.
            do {
                return try Self.answer(from: send(question(prompt, systemPrompt: systemPrompt, isPlain: true)), of: service)
            } catch let refusal as Refusal { throw failure(refusal) }
        } catch let refusal as Refusal { throw failure(refusal) }
    }

    /// The models this key may use.
    public func models() throws -> [String] {
        var url = address.base.appendingPathComponent("models")
        if service == .claudeAPI { url = URL(string: url.absoluteString + "?limit=1000") ?? url }
        let reply: [String: Any]
        do { reply = try send(request(url)) } catch let refusal as Refusal { throw failure(refusal) }
        let names = (reply["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        // Claude's list is newest first; others come in no useful order.
        return service == .claudeAPI ? names : names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func cancel() {
        lock.withLock {
            isCancelled = true
            task?.cancel()
        }
    }

    // MARK: Request

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if service == .claudeAPI {
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        } else if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// - Parameter isPlain: without the extras that make answers quicker or
    ///   more reliable.
    func question(_ prompt: String, systemPrompt: String, isPlain: Bool) throws -> URLRequest {
        var body: [String: Any] = ["model": model]
        let user = ["role": "user", "content": prompt]
        var request: URLRequest
        if service == .claudeAPI {
            request = self.request(address.base.appendingPathComponent("messages"))
            body["max_tokens"] = 16_000
            body["system"] = systemPrompt
            body["messages"] = [user]
            if !isPlain { body["output_config"] = ["effort": "low"] }
        } else {
            request = self.request(address.base.appendingPathComponent("chat/completions"))
            body["messages"] = [["role": "system", "content": systemPrompt], user]
            if !isPlain { body["response_format"] = ["type": "json_object"] }
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    // MARK: Reply

    /// Anything but an answer.
    struct Refusal: Error, Equatable {
        let status: Int
        let detail: String
    }

    private func send(_ request: URLRequest) throws -> [String: Any] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.urlCache = nil
        configuration.httpCookieAcceptPolicy = .never
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let done = DispatchSemaphore(value: 0)
        var outcome: (data: Data?, response: URLResponse?, error: Error?)
        let task = session.dataTask(with: request) {
            outcome = ($0, $1, $2)
            done.signal()
        }
        try lock.withLock {
            if isCancelled { throw AIFailure.cancelled }
            self.task = task
            task.resume()
        }
        done.wait()

        if lock.withLock({ isCancelled }) { throw AIFailure.cancelled }
        if let error = outcome.error {
            if (error as? URLError)?.code == .timedOut { throw AIFailure.timedOut }
            throw AIFailure.failed("\(address.base.host ?? ""): \(error.localizedDescription)")
        }
        return try Self.reply(outcome.data ?? Data(), status: (outcome.response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func reply(_ data: Data, status: Int) throws -> [String: Any] {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if status == 200, let object, object["error"] == nil || object["error"] is NSNull { return object }
        // {"error": {"message": …}}, or one of the simpler forms servers use.
        let error = object?["error"]
        let detail = (error as? [String: Any])?["message"] as? String ?? error as? String
            ?? object?["message"] as? String ?? object?["detail"] as? String ?? ""
        throw Refusal(status: status, detail: detail)
    }

    func failure(_ refusal: Refusal) -> AIFailure {
        // Some services repeat the key in what they say.
        let detail = String((key.isEmpty ? refusal.detail : refusal.detail.replacingOccurrences(of: key, with: "…")).prefix(160))
        switch refusal.status {
        case 401: return .notSetUp(key.isEmpty ? Self.needsKey : "The AI service didn't accept the API key.")
        case 200 where detail.isEmpty, 404 where detail.isEmpty: return .notSetUp("There is no AI service at this address.")
        case 404: return .notSetUp(detail)
        default: return .failed(detail.isEmpty ? "HTTP error \(refusal.status)." : detail)
        }
    }

    static func answer(from reply: [String: Any], of service: AIService) throws -> String {
        var text: String, stop: String?
        if service == .claudeAPI {
            // Thinking comes in blocks of its own.
            let blocks = (reply["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }
            text = blocks.compactMap { $0["text"] as? String }.joined()
            stop = reply["stop_reason"] as? String
        } else {
            let choice = (reply["choices"] as? [[String: Any]])?.first
            let message = choice?["message"] as? [String: Any]
            text = message?["content"] as? String ?? ""
            stop = message?["refusal"] is String ? "refusal" : choice?["finish_reason"] as? String
            // Some local models think out loud first.
            if let thought = text.range(of: "</think>", options: .backwards) { text = String(text[thought.upperBound...]) }
        }
        switch stop {
        case "refusal", "content_filter": throw AIFailure.failed("it declined the request.")
        case "max_tokens", "length": throw AIFailure.failed("the answer was cut off.")
        default: break
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AIFailure.failed("") }
        return text
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}
