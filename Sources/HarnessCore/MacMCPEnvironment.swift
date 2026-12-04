import Foundation

enum MacMCPEnvironment {
    private static let reserved: Set<String> = [
        "PATH", "HOME", "SHELL", "TMPDIR", "ENV", "BASH_ENV", "ZDOTDIR", "IFS", "PS4", "PROMPT_COMMAND",
        "NODE_OPTIONS", "NODE_PATH", "NODE_EXTRA_CA_CERTS", "NODE_TLS_REJECT_UNAUTHORIZED", "PERLLIB",
        "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS", "CLASSPATH", "SSL_CERT_FILE", "SSL_CERT_DIR",
        "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
        "GOFLAGS", "RUSTC_WRAPPER", "RUSTFLAGS"
    ]
    private static let reservedPrefixes = [
        "DYLD_", "LD_", "NPM_CONFIG_", "YARN_", "PNPM_", "COREPACK_", "BUN_", "DENO_", "PYTHON",
        "PIP_", "UV_", "PERL5", "RUBY", "GEM_", "BUNDLE_", "GIT_", "CARGO_"
    ]

    static func issue(env: [String: String], secrets: [String] = [], secretValues: [String: String] = [:]) -> HarnessFailure? {
        for name in Set(env.keys).union(secrets).sorted() {
            guard name.utf8.count <= 64, name.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil else {
                return HarnessFailure(CoreL10n.message("mcp.environment.invalidName", MacCommandLine.argument(name)))
            }
            let upper = name.uppercased()
            if reserved.contains(upper) || reservedPrefixes.contains(where: upper.hasPrefix) {
                return HarnessFailure(CoreL10n.message("mcp.environment.reserved", name))
            }
            for value in [env[name], secretValues[name]].compactMap({ $0 }) {
                if value.utf8.count > 4096 || value.utf8.contains(0) || value.rangeOfCharacter(from: .newlines) != nil {
                    return HarnessFailure(CoreL10n.message("mcp.environment.invalidValue", name))
                }
            }
        }
        return nil
    }
}

enum MacCommandLine {
    static func displayValue(_ value: String) -> String {
        var text = ""
        for scalar in value.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                text += scalar.escaped(asASCII: true)
            } else {
                text.unicodeScalars.append(scalar)
            }
        }
        return text
    }

    static func argument(_ value: String) -> String {
        if !value.isEmpty, value.range(of: #"\A[a-zA-Z0-9/@%_.,:=+~-]+\z"#, options: .regularExpression) != nil {
            return value
        }
        return displayValue(value.debugDescription)
    }
}
