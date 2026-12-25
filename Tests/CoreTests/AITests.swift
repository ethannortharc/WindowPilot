import Network
import XCTest
@testable import WindowPilotCore

// MARK: - Address

final class APIAddressTests: XCTestCase {

    private func base(_ text: String, _ service: AIService = .openAICompatible) throws -> String {
        try APIAddress(text, for: service).base.absoluteString
    }

    func testReadsAddressesAsPeoplePasteThem() throws {
        XCTAssertEqual(try base("https://api.openai.com/v1"), "https://api.openai.com/v1")
        XCTAssertEqual(try base(" api.deepseek.com/ "), "https://api.deepseek.com/v1")
        XCTAssertEqual(try base("https://openrouter.ai/api/v1/chat/completions"), "https://openrouter.ai/api/v1")
        XCTAssertEqual(try base("localhost:11434"), "http://localhost:11434/v1")
        XCTAssertEqual(try base("https://x.example/v1?key=1#a"), "https://x.example/v1")
        XCTAssertEqual(try base("HTTPS://x.example/v1"), "https://x.example/v1")
        for text in ["https://api.anthropic.com", "https://api.anthropic.com/v1/", "api.anthropic.com/v1/messages"] {
            XCTAssertEqual(try base(text, .claudeAPI), "https://api.anthropic.com/v1", text)
        }
        XCTAssertEqual(try base("https://x.example/anthropic", .claudeAPI), "https://x.example/anthropic/v1")
    }

    func testOnlyTheOwnNetworkMayDoWithoutEncryption() {
        for text in [
            "http://localhost:1234", "http://127.0.0.1", "http://nas.local/v1", "http://nas:8080", "http://192.168.1.5",
            "http://172.20.0.1", "http://100.94.1.2", "http://[::1]:8080",
        ] {
            XCTAssertNoThrow(try base(text), text)
        }
        for text in [
            "http://api.openai.com/v1", "http://8.8.8.8", "http://172.32.0.1", "http://10.example.com", "http://192.168.1.5.example.com",
            "http://[2001:db8::1]", "http://134744072", "http://0x08080808", "http://0X08080808", "http://８８８", "ftp://localhost", "https://me:secret@api.openai.com", "", "https://",
        ] {
            XCTAssertThrowsError(try base(text), text)
        }
    }

    func testKeyBelongsToSchemeHostAndPort() throws {
        XCTAssertEqual(try APIAddress("https://API.OpenAI.com/v1", for: .openAICompatible).origin, "https://api.openai.com")
        XCTAssertEqual(try APIAddress("http://localhost:1234/v1", for: .openAICompatible).origin, "http://localhost:1234")
        XCTAssertNotEqual(
            try APIAddress("https://[2001:db8::1]:8080", for: .openAICompatible).origin,
            try APIAddress("https://[2001:db8::1:8080]", for: .openAICompatible).origin
        )
    }

    func testSecretsInAnAddressAreNotKept() {
        for (typed, kept) in [
            ("https://x.example/v1?key=SECRET", "https://x.example/v1"), ("x.example#SECRET", "x.example"),
            ("https://me:SECRET@x.example/v1", "https://@x.example/v1"), ("me:SECRET@x.example", "@x.example"),
            ("https://me:SEC@RET@x.example", "https://@x.example"), ("https://x.example/a@b/v1", "https://x.example/a@b/v1"),
        ] {
            XCTAssertEqual(APIAddress.withoutSecrets(typed), kept)
        }
        // Not quietly another address than the one on screen.
        XCTAssertThrowsError(try base("https://@x.example/v1"))
        XCTAssertThrowsError(try base("@x.example"))
    }
}

// MARK: - Settings

final class AISettingsTests: XCTestCase {

    private var settings: TabSettings!

    override func setUp() {
        let name = "wp-ai-\(UUID().uuidString)"
        settings = TabSettings(defaults: UserDefaults(suiteName: name)!)
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    }

    func testClaudeCodeUntilTheUserChooses() throws {
        XCTAssertEqual(settings.aiService, .claudeCode)
        XCTAssertEqual(settings.aiModel, "sonnet")
        XCTAssertTrue(try settings.aiClient { _ in XCTFail("no key is needed"); return "" } is ClaudeCommand)
    }

    func testEachServiceRemembersItsOwn() {
        settings.aiService = .openAICompatible
        XCTAssertEqual(settings.aiModel, "")
        settings.aiModel = "llama"
        settings.aiAddress = "http://localhost:11434"
        XCTAssertEqual(settings.aiDestination, "localhost")
        settings.aiService = .claudeAPI
        XCTAssertEqual(settings.aiAddress, "https://api.anthropic.com")
        settings.aiModel = ""
        XCTAssertEqual(settings.aiModel, "claude-opus-5-6", "empty means the usual one")
        settings.aiService = .openAICompatible
        XCTAssertEqual(settings.aiModel, "llama")
    }

    func testAsksForTheKeyOfTheAddressInUse() throws {
        settings.aiService = .openAICompatible
        settings.aiAddress = "https://api.deepseek.com"
        var asked: [String] = []
        let client = try XCTUnwrap(settings.aiClient { asked.append($0); return "" } as? APIClient)
        XCTAssertEqual(asked, [], "not before it is needed: this is the main thread")
        _ = try client.question("Q", systemPrompt: "S", isPlain: true)
        XCTAssertEqual(asked, ["https://api.deepseek.com"])
        settings.aiAddress = "http://api.deepseek.com"
        XCTAssertThrowsError(try settings.aiClient { _ in "" })
    }
}

// MARK: - HTTP

final class APIClientTests: XCTestCase {

    private func client(_ service: AIService, _ address: String, key: String = "k", model: String = "m", timeout: TimeInterval = 5) throws -> APIClient {
        try APIClient(service: service, address: APIAddress(address, for: service), key: key, model: model, timeout: timeout)
    }

    private func body(_ request: URLRequest) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
    }

    func testClaudeQuestion() throws {
        let request = try client(.claudeAPI, "https://api.anthropic.com").question("Q", systemPrompt: "S", isPlain: false)
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "k")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "anthropic-version"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(try body(request), [
            "model": "m", "max_tokens": 16_000, "system": "S", "messages": [["role": "user", "content": "Q"]],
            "output_config": ["effort": "low"],
        ])
    }

    func testOpenAIQuestion() throws {
        let request = try client(.openAICompatible, "https://api.openai.com/v1").question("Q", systemPrompt: "S", isPlain: false)
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        XCTAssertEqual(try body(request), [
            "model": "m", "messages": [["role": "system", "content": "S"], ["role": "user", "content": "Q"]],
            "response_format": ["type": "json_object"],
        ])
        let keyless = try client(.openAICompatible, "localhost:1234", key: "").question("Q", systemPrompt: "S", isPlain: true)
        XCTAssertNil(keyless.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(try body(keyless)["response_format"])
    }

    private func answer(_ service: AIService, _ json: String) throws -> String {
        try APIClient.answer(from: APIClient.reply(Data(json.utf8), status: 200), of: service)
    }

    func testReadsAnswers() throws {
        XCTAssertEqual(try answer(.claudeAPI, #"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"{} "}]}"#), "{}")
        XCTAssertEqual(try answer(.openAICompatible, #"{"choices":[{"finish_reason":"stop","message":{"content":"{}"}}]}"#), "{}")
        XCTAssertEqual(try answer(.openAICompatible, #"{"choices":[{"message":{"content":"<think>{maybe}</think>\n{}"}}]}"#), "{}")
        for (service, json) in [
            (AIService.claudeAPI, #"{"stop_reason":"refusal","content":[]}"#),
            (.claudeAPI, #"{"stop_reason":"max_tokens","content":[{"type":"text","text":"{"}]}"#),
            (.openAICompatible, #"{"choices":[{"finish_reason":"length","message":{"content":"{"}}]}"#),
            (.openAICompatible, #"{"choices":[{"finish_reason":"stop","message":{"content":"   "}}]}"#),
            (.openAICompatible, #"{"choices":[]}"#),
        ] {
            XCTAssertThrowsError(try answer(service, json), json) { XCTAssertTrue($0 is AIFailure) }
        }
    }

    // MARK: Against a server

    func testAnswerArrivesAndExtrasAreDroppedWhenRefused() throws {
        let server = try Server { request in
            request.contains("response_format")
                ? (400, [:], #"{"error":{"message":"unknown field"}}"#)
                : (200, [:], #"{"choices":[{"finish_reason":"stop","message":{"content":"{\"say\":\"hi\"}"}}]}"#)
        }
        XCTAssertEqual(try client(.openAICompatible, server.address).ask("Q", systemPrompt: "S"), #"{"say":"hi"}"#)
        XCTAssertEqual(server.requests.count, 2)
    }

    func testRefusalsNeverRepeatTheKey() throws {
        let key = "sk-" + String(repeating: "x1", count: 60)
        for status in [200, 400, 401, 403, 404, 422, 500] {
            let server = try Server { _ in (status, [:], #"{"error":{"message":"\#(String(repeating: "Some words. ", count: 9))Bad key \#(key)"}}"#) }
            XCTAssertThrowsError(try client(.openAICompatible, server.address, key: key).ask("Q", systemPrompt: "S")) {
                let message = ($0 as? AIFailure)?.message ?? ""
                XCTAssertFalse(message.isEmpty || message.contains("x1x1"), "\(status): \(message)")
            }
        }
    }

    func testRefusalsAreExplained() throws {
        for (status, body, expected) in [
            (401, #"{"error":{"message":"Incorrect key: sk-secret"}}"#, AIFailure.notSetUp("The AI service didn't accept the API key.")),
            (404, #"{"error":"model 'm' not found"}"#, .notSetUp("model 'm' not found")),
            (404, "", .notSetUp("There is no AI service at this address.")),
            (200, "<html>", .notSetUp("There is no AI service at this address.")),
            (200, #"{"error":{"message":"Model overloaded"}}"#, .failed("Model overloaded")),
            (400, #"{"error":{"message":"no such thing"}}"#, .failed("no such thing")),
            (529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#, .failed("Overloaded")),
            (500, "", .failed("HTTP error 500.")),
        ] {
            let server = try Server { _ in (status, [:], body) }
            XCTAssertThrowsError(try client(.claudeAPI, server.address).ask("Q", systemPrompt: "S")) {
                XCTAssertEqual($0 as? AIFailure, expected)
            }
        }
    }

    func testKeyDoesNotFollowARedirect() throws {
        let other = try Server { _ in (200, [:], "{}") }
        let server = try Server { _ in (307, ["Location": other.address + "/v1/messages"], "") }
        XCTAssertThrowsError(try client(.claudeAPI, server.address).ask("Q", systemPrompt: "S"))
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(other.requests.count, 0)
    }

    func testNothingIsSentToClaudeWithoutAKey() throws {
        let server = try Server { _ in (200, [:], "{}") }
        XCTAssertThrowsError(try client(.claudeAPI, server.address, key: "").ask("Q", systemPrompt: "S")) {
            XCTAssertEqual($0 as? AIFailure, .notSetUp("The AI service needs an API key."))
        }
        XCTAssertEqual(server.requests.count, 0)
    }

    func testListsModels() throws {
        let server = try Server { _ in (200, [:], #"{"data":[{"id":"b2"},{"id":"a10"},{"id":"a9"}]}"#) }
        XCTAssertEqual(try client(.openAICompatible, server.address).models(), ["a9", "a10", "b2"])
        XCTAssertEqual(try client(.claudeAPI, server.address).models(), ["b2", "a10", "a9"])
        XCTAssertTrue(server.requests[0].hasPrefix("GET /v1/models HTTP"))
        XCTAssertTrue(server.requests[1].hasPrefix("GET /v1/models?limit=1000 HTTP"))
    }

    func testSilenceTimesOutAndCanBeCancelled() throws {
        let server = try Server { _ in nil }
        XCTAssertThrowsError(try client(.claudeAPI, server.address, timeout: 0.5).ask("Q", systemPrompt: "S")) {
            XCTAssertEqual($0 as? AIFailure, .timedOut)
        }
        let slow = try client(.claudeAPI, server.address, timeout: 30)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { slow.cancel() }
        let start = Date()
        XCTAssertThrowsError(try slow.ask("Q", systemPrompt: "S")) { XCTAssertEqual($0 as? AIFailure, .cancelled) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testNobodyThereIsAnError() throws {
        XCTAssertThrowsError(try client(.openAICompatible, "http://127.0.0.1:1").ask("Q", systemPrompt: "S")) {
            guard case .failed = $0 as? AIFailure else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try client(.openAICompatible, "http://127.0.0.1:1", model: "").ask("Q", systemPrompt: "S")) {
            guard case .notSetUp = $0 as? AIFailure else { return XCTFail("\($0)") }
        }
    }

    func testCheckTellsWhetherAModelIsUpToIt() throws {
        for (answer, expected) in [(#"{\"do\":[{\"switch\":3}]}"#, true), (#"{\"do\":[{\"switch\":1}]}"#, false), ("Hello!", false)] {
            let server = try Server { _ in (200, [:], #"{"choices":[{"message":{"content":"\#(answer)"}}]}"#) }
            XCTAssertEqual(try TabPrompt.check(client(.openAICompatible, server.address)), expected, answer)
        }
    }
}

/// Answers every request on this Mac as told; nil: not at all.
private final class Server {
    typealias Reply = (status: Int, headers: [String: String], body: String)

    let address: String
    private(set) var requests: [String] = []
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test-server")
    private var connections: [NWConnection] = []

    init(_ reply: @escaping (String) -> Reply?) throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        var accept: ((NWConnection) -> Void)?
        listener.newConnectionHandler = { accept?($0) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port else { throw AIFailure.timedOut }
        address = "http://127.0.0.1:\(port.rawValue)"
        accept = { [unowned self] connection in
            connections.append(connection)
            connection.start(queue: queue)
            read(connection, Data(), reply)
        }
    }

    deinit { listener.cancel() }

    private func read(_ connection: NWConnection, _ earlier: Data, _ reply: @escaping (String) -> Reply?) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isDone, _ in
            guard let self else { return }
            let all = earlier + (data ?? Data()), text = String(decoding: all, as: UTF8.self)
            let head = text.range(of: "\r\n\r\n")
            let length = text.range(of: "Content-Length: ", options: .caseInsensitive)
                .flatMap { Int(text[$0.upperBound...].prefix { $0.isNumber }) } ?? 0
            guard let head, text[head.upperBound...].utf8.count >= length else {
                if !isDone { self.read(connection, all, reply) }
                return
            }
            self.requests.append(text)
            guard let answer = reply(text) else { return }
            let headers = answer.headers.map { "\($0): \($1)\r\n" }.joined()
            let response = "HTTP/1.1 \(answer.status) X\r\n\(headers)Content-Length: \(answer.body.utf8.count)\r\nConnection: close\r\n\r\n\(answer.body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

// MARK: - Claude Code

final class ClaudeCommandTests: XCTestCase {

    func testRunsWithoutToolsOrTheUsersConfiguration() {
        let arguments = ClaudeCommand.arguments(model: "sonnet", systemPrompt: "x")
        XCTAssertEqual(arguments[arguments.firstIndex(of: "--tools")! + 1], "")
        XCTAssertEqual(arguments[arguments.firstIndex(of: "--setting-sources")! + 1], "")
        for flag in ["--restricted", "--strict-mcp-config", "--no-session-persistence"] {
            XCTAssertTrue(arguments.contains(flag), flag)
        }
    }

    func testReadsAnswersAndErrors() throws {
        XCTAssertEqual(try ClaudeCommand.answer(from: Data(#"{"is_error":false,"result":"hi"}"#.utf8)), "hi")
        XCTAssertThrowsError(try ClaudeCommand.answer(from: Data(#"{"is_error":true,"result":"Not logged in"}"#.utf8))) {
            XCTAssertEqual($0 as? AIFailure, .failed("Not logged in"))
        }
        XCTAssertThrowsError(try ClaudeCommand.answer(from: Data()))
    }

    func testFindsTheCommandWithoutAPath() {
        XCTAssertEqual(ClaudeCommand.locate(home: "/h") { $0 == "/opt/homebrew/bin/claude" }, "/opt/homebrew/bin/claude")
        XCTAssertNil(ClaudeCommand.locate(home: "/h") { _ in false })
    }

    /// A `claude` that behaves as `script` says.
    private func command(_ script: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wp-claude-\(UUID().uuidString)")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.path
    }

    func testQuittingBeforeReadingALongPromptIsOnlyAnError() throws {
        let path = try command("exit 1")
        let prompt = String(repeating: "x", count: 2_000_000)
        XCTAssertThrowsError(try ClaudeCommand(model: "m").run(path, prompt, systemPrompt: "", timeout: 10))
    }

    func testLongPromptArrivesWhole() throws {
        let path = try command(#"n=$(wc -c | tr -d ' '); echo "{\"result\":\"$n\"}""#)
        let prompt = String(repeating: "x", count: 2_000_000)
        XCTAssertEqual(try ClaudeCommand(model: "m").run(path, prompt, systemPrompt: "", timeout: 30), "2000000")
    }

    func testCommandThatWillNotQuitIsStopped() throws {
        let path = try command("trap '' TERM; while :; do :; done")
        let start = Date()
        XCTAssertThrowsError(try ClaudeCommand(model: "m").run(path, "x", systemPrompt: "", timeout: 0.5)) {
            XCTAssertEqual($0 as? AIFailure, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 6)
    }

    func testCancelBeforeStartDoesNotRun() {
        let command = ClaudeCommand(model: "m")
        command.cancel()
        XCTAssertThrowsError(try command.ask("x", systemPrompt: "x"))
    }
}
