import Foundation

/// What `claude auth status --json` reports. Unknown keys are ignored; every field but `loggedIn` may be missing.
public struct ClaudeAuthStatus: Codable, Equatable, Sendable {
    /// Signed in to Claude (claude.ai subscription or Console).
    public var loggedIn: Bool
    /// "claude.ai", "console", "apiKey", … as Claude Code reports it.
    public var authMethod: String?
    /// "firstParty", "bedrock", "vertex", …
    public var apiProvider: String?
    /// "pro", "max", "team", "enterprise", … for claude.ai sign-ins.
    public var subscriptionType: String?
    public var email: String?
    public var orgName: String?
    public var orgId: String?

    public init(loggedIn: Bool, authMethod: String? = nil, apiProvider: String? = nil, subscriptionType: String? = nil,
                email: String? = nil, orgName: String? = nil, orgId: String? = nil) {
        self.loggedIn = loggedIn; self.authMethod = authMethod; self.apiProvider = apiProvider
        self.subscriptionType = subscriptionType; self.email = email; self.orgName = orgName; self.orgId = orgId
    }

    enum CodingKeys: String, CodingKey { case loggedIn, authMethod, apiProvider, subscriptionType, email, orgName, orgId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        loggedIn = (try? c.decodeIfPresent(Bool.self, forKey: .loggedIn)) ?? false
        authMethod = try? c.decodeIfPresent(String.self, forKey: .authMethod)
        apiProvider = try? c.decodeIfPresent(String.self, forKey: .apiProvider)
        subscriptionType = try? c.decodeIfPresent(String.self, forKey: .subscriptionType)
        email = try? c.decodeIfPresent(String.self, forKey: .email)
        orgName = try? c.decodeIfPresent(String.self, forKey: .orgName)
        orgId = try? c.decodeIfPresent(String.self, forKey: .orgId)
    }

    /// Decodes the command's output. Tolerates text before or after the JSON object. Nil when there's no JSON object.
    public static func decode(_ data: Data) -> ClaudeAuthStatus? {
        if let status = try? JSONDecoder().decode(ClaudeAuthStatus.self, from: data) { return status }
        let text = String(decoding: data, as: UTF8.self)
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return nil }
        return try? JSONDecoder().decode(ClaudeAuthStatus.self, from: Data(text[open...close].utf8))
    }

    /// Whether this is a sign-in with a Claude account (claude.ai), as opposed to an API key, a Console login billed per
    /// token, or a cloud provider. Show & Tell only sends with a Claude account. An unknown method counts as a Claude
    /// account, so a CLI that stops reporting it still works.
    public var usesClaudeAccount: Bool {
        guard loggedIn else { return false }
        if let provider = apiProvider?.lowercased(), !provider.isEmpty, provider != "firstparty" { return false }
        guard let method = authMethod?.lowercased(), !method.isEmpty else { return true }
        return !(method.contains("apikey") || method.contains("api_key") || method.contains("api key") || method == "console")
    }

    /// A short line for the UI, e.g. "Signed in with Claude Team (Acme)". Doesn't include the email.
    public var summary: String {
        guard loggedIn else { return "Not signed in to Claude" }
        var text = "Signed in"
        if let plan = subscriptionType, !plan.isEmpty {
            text += " with Claude \(plan.prefix(1).uppercased())\(plan.dropFirst())"
        } else if let method = authMethod, !method.isEmpty {
            text += " (\(method))"
        }
        if let org = orgName, !org.isEmpty { text += " (\(org))" }
        return text
    }
}

/// The person's own Claude sign-in, managed by the `claude` CLI. Show & Tell never sees a key or token.
public enum ClaudeAuth {
    /// Runs `claude auth status --json`. Nil if the command fails or prints no JSON.
    public static func status(cli: URL) async -> ClaudeAuthStatus? {
        let output = await CommandRunner.run(cli, ["auth", "status", "--json"], environment: ClaudeCLI.environment(), timeout: 20)
        guard !output.timedOut else { return nil }
        if let status = ClaudeAuthStatus.decode(output.stdout) { return status }
        // Some versions exit non-zero with JSON {"loggedIn": false}; if nothing parses, report nil.
        return nil
    }

    /// Opens Terminal on `claude auth login --claudeai` (the browser sign-in for a Claude subscription). Check `status`
    /// again when the app becomes active.
    public static func signIn(cli: URL) throws {
        try TerminalLauncher.open(command: "\(TerminalLauncher.shellQuote(cli.path)) auth login --claudeai", in: nil)
    }

    /// Runs `claude auth logout`.
    public static func signOut(cli: URL) async {
        _ = await CommandRunner.run(cli, ["auth", "logout"], environment: ClaudeCLI.environment(), timeout: 20)
    }
}
