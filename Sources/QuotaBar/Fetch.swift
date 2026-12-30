import Foundation

/// A failure with wording fit for the menu.
struct FetchError: Error {
    var message: String
    var retryAfter: TimeInterval?
}

/// Reads one provider's usage. Logins belong to Claude Code and Codex: this app never renews or writes them.
protocol Provider: Actor {
    nonisolated var name: String { get }
    nonisolated var initial: String { get }
    /// `userAsked` is true for the Refresh menu item, which also rereads the login.
    func fetch(userAsked: Bool) async throws -> Usage
}

actor Claude: Provider {
    let name = "Claude"
    let initial = "C"

    private struct Login {
        var token: String
        var expires: Date
        var plan: String
    }

    private var login: Login?
    private var rejectedToken: String?
    private var keychainRefused = false

    func fetch(userAsked: Bool) async throws -> Usage {
        if userAsked {
            login = nil
            keychainRefused = false
        }
        let login = try currentLogin()
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!)
        request.setValue("Bearer \(login.token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        // Resets are only reported to a current Claude Code version.
        request.setValue("claude-cli/\(Self.installedVersion()) (external, cli)", forHTTPHeaderField: "User-Agent")
        do {
            return try parseClaude(try await get(request), plan: login.plan)
        } catch is Unauthorized {
            rejectedToken = login.token
            self.login = nil
            throw Self.signInNeeded
        }
    }

    private static let signInNeeded = FetchError(message: "Login expired. Open Claude Code to refresh it.")

    private func currentLogin() throws -> Login {
        if let login, login.expires > Date() { return login }
        login = nil
        // After a refusal, only the user's own Refresh may cause another macOS prompt.
        guard !keychainRefused else { throw Self.refused }
        let fresh = try readKeychain()
        guard fresh.expires > Date(), fresh.token != rejectedToken else { throw Self.signInNeeded }
        login = fresh
        return fresh
    }

    private static let refused = FetchError(message: "Keychain access refused. Choose Refresh to retry.")

    /// Uses the same system tool Claude Code uses to save its login, so macOS does not normally prompt.
    private func readKeychain() throws -> Login {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let notFound: Int32 = 44
        guard process.terminationStatus != notFound else {
            throw FetchError(message: "Not signed in. Open Claude Code to sign in.")
        }
        guard process.terminationStatus == 0 else {
            keychainRefused = true
            throw Self.refused
        }
        guard let oauth = (try? parseObject(data))?["claudeAiOauth"] as? JSON,
              let token = oauth["accessToken"] as? String,
              let expires = oauth["expiresAt"] as? Double else {
            throw FetchError(message: "Not signed in. Open Claude Code to sign in.")
        }
        return Login(
            token: token, expires: Date(timeIntervalSince1970: expires / 1000),
            plan: oauth["subscriptionType"] as? String ?? "")
    }

    /// The installer names each version's binary after its version, so no process launch is needed.
    private static func installedVersion() -> String {
        let link = NSHomeDirectory() + "/.local/bin/claude"
        let version = (try? FileManager.default.destinationOfSymbolicLink(atPath: link)).map {
            ($0 as NSString).lastPathComponent
        }
        guard let version, version.first?.isNumber == true else { return "2.1.358" }
        return version
    }
}

actor Codex: Provider {
    let name = "Codex"
    let initial = "X"

    private var rejectedToken: String?

    func fetch(userAsked: Bool) async throws -> Usage {
        let path = NSHomeDirectory() + "/.codex/auth.json"
        guard let data = FileManager.default.contents(atPath: path),
              let tokens = (try? parseObject(data))?["tokens"] as? JSON,
              let token = tokens["access_token"] as? String else {
            throw FetchError(message: "Not signed in. Open Codex to sign in.")
        }
        guard token != rejectedToken else { throw Self.signInNeeded }

        let accountID = tokens["account_id"] as? String
        func call(_ path: String) async throws -> Data {
            var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/" + path)!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
            request.setValue("codex-cli", forHTTPHeaderField: "User-Agent")
            return try await get(request)
        }
        do {
            let usage = try await call("usage")
            let hasResets = (try codexResetCount(usage) ?? 0) > 0
            // Only adds expiry dates, so losing it must not lose the usage.
            let details = hasResets ? try? await call("rate-limit-reset-credits") : nil
            return try parseCodex(usage, resetDetails: details)
        } catch is Unauthorized {
            rejectedToken = token
            throw Self.signInNeeded
        }
    }

    private static let signInNeeded = FetchError(message: "Login expired. Open Codex to refresh it.")
}

// MARK: - HTTP

private struct Unauthorized: Error {}

/// Logins must not follow a redirect to another host.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest) async -> URLRequest? { nil }
}

private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.timeoutIntervalForRequest = 20
    return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
}()

private func get(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await session.data(for: request)
    let http = response as? HTTPURLResponse
    switch http?.statusCode ?? 0 {
    case 200: return data
    case 401: throw Unauthorized()
    case 429:
        let wait = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 0
        throw FetchError(message: "Rate limited. Will retry later.", retryAfter: max(wait, 900))
    case let code: throw FetchError(message: "Server error (HTTP \(code)).")
    }
}
