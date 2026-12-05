import XCTest
@testable import HarnessCore

final class MacMCPEnvironmentTests: XCTestCase {
    func testReservedVariablesAndSecretNamesAreCaseInsensitive() {
        let names = """
        PATH HOME SHELL TMPDIR ENV BASH_ENV ZDOTDIR IFS PS4 PROMPT_COMMAND DYLD_LIBRARY_PATH LD_PRELOAD
        NODE_OPTIONS NODE_PATH NODE_EXTRA_CA_CERTS NODE_TLS_REJECT_UNAUTHORIZED NPM_CONFIG_REGISTRY
        YARN_CACHE PNPM_HOME COREPACK_HOME BUN_INSTALL DENO_DIR PYTHON PYTHONPATH PIP_INDEX_URL UV_INDEX
        PERL5LIB PERLLIB RUBYOPT GEM_HOME BUNDLE_PATH JAVA_TOOL_OPTIONS _JAVA_OPTIONS JDK_JAVA_OPTIONS
        CLASSPATH GIT_CONFIG SSL_CERT_FILE SSL_CERT_DIR REQUESTS_CA_BUNDLE CURL_CA_BUNDLE HTTP_PROXY
        HTTPS_PROXY ALL_PROXY NO_PROXY GOFLAGS CARGO_HOME RUSTC_WRAPPER RUSTFLAGS
        """.split(whereSeparator: \.isWhitespace).map(String.init)
        for canonical in names {
            for name in [canonical, canonical.lowercased(), canonical.capitalized] {
                for issue in [MacMCPEnvironment.issue(env: [name: "fixture"]), MacMCPEnvironment.issue(env: [:], secrets: [name])] {
                    XCTAssertTrue(issue?.message.contains(name) == true, name)
                    XCTAssertTrue(issue?.message.contains("Remove") == true, name)
                }
            }
        }
    }

    func testCredentialRedirectionAndToolchainVariablesAreReserved() {
        let names = """
        SSLKEYLOGFILE OPENSSL_CONF OPENSSL_MODULES SSH_AUTH_SOCK SSH_AGENT_PID SSH_ASKPASS GNUPGHOME GPG_TTY
        XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME GOPATH GOROOT GOPROXY CGO_ENABLED CDPATH EDITOR VISUAL PAGER
        LESSOPEN LESSCLOSE GIT_SSH_COMMAND GIT_ASKPASS CURL_HOME WGETRC NETRC KUBECONFIG DOCKER_HOST DOCKER_CONFIG
        AWS_CONFIG_FILE AWS_SHARED_CREDENTIALS_FILE AWS_CA_BUNDLE AWS_ENDPOINT_URL_S3 TERMINFO MANPATH MANPAGER BROWSER
        TZDIR LOCPATH GCONV_PATH HOSTALIASES RES_OPTIONS LOCALDOMAIN MallocStackLogging MallocStackLoggingNoCompact
        CFNETWORK_DIAGNOSTICS __CF_USER_TEXT_ENCODING OBJC_DISABLE_INITIALIZE_FORK_SAFETY NSUnbufferedIO NSZombieEnabled
        ELECTRON_RUN_AS_NODE DOTNET_STARTUP_HOOKS JAVA_HOME HOMEBREW_NO_AUTO_UPDATE CC LDFLAGS SDKROOT BASH_FUNC_x%%
        RUSTUP_TOOLCHAIN RUSTC RUSTDOCFLAGS __XPC_DYLD_INSERT_LIBRARIES ESBUILD_BINARY_PATH TS_NODE_COMPILER GRPC_PROXY GLOBAL_AGENT_HTTP_PROXY
        HGRCPATH HGEDITOR HGPLAINEXCEPT RSYNC_RSH RSYNC_CONNECT_PROG PERLDB_OPTS PERLDB_HISTFILE
        R_PROFILE_USER R_SITE_PROFILE R_ENVIRON_USER COMPOSER_HOME COMPOSER_AUTH SBT_OPTS ANT_OPTS JVM_OPTS
        GROOVY_OPTS PGSERVICEFILE PGSYSCONFDIR PGPASSFILE PGSSLROOTCERT PGSSLCERT PGSSLKEY PGSSLCRLDIR
        MYSQL_HOME MYSQL_TEST_LOGIN_FILE TCLLIBPATH TCL_LIBRARY JULIA_DEPOT_PATH JULIA_LOAD_PATH ERL_FLAGS
        ERL_AFLAGS GHC_ENVIRONMENT NODE_ICU_DATA WEBKIT_INSPECTOR_SERVER WEBKIT_INSPECTOR_HTTP_SERVER
        ANTHROPIC_BASE_URL OPENAI_BASE_URL AZURE_OPENAI_BASE_URL GEMINI_BASE_URL OLLAMA_BASE_URL OPENAI_API_BASE
        """.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.contains("%") }
        for canonical in names {
            for name in [canonical, canonical.lowercased(), canonical.uppercased()] {
                XCTAssertTrue(MacMCPEnvironment.issue(env: [name: "fixture"])?.message.contains(name) == true, name)
                XCTAssertTrue(MacMCPEnvironment.issue(env: [:], secrets: [name])?.message.contains(name) == true, name)
            }
        }
    }

    func testOrdinaryServiceCredentialNamesStayAllowed() {
        for name in ["GITHUB_TOKEN", "NOTION_TOKEN", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "FOO_TOKEN", "FOO_API_KEY", "GOOGLE_API_KEY", "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_REGION", "AWS_PROFILE", "CF_API_TOKEN", "NODE_ENV", "NPM_TOKEN", "REGION", "SLACK_BOT_TOKEN", "LESSON_KEY", "RUST_LOG", "RUST_BACKTRACE", "USER", "LOGNAME", "PROMPT_TEMPLATE"] {
            XCTAssertNil(MacMCPEnvironment.issue(env: [name: "fixture"]), name)
            XCTAssertNil(MacMCPEnvironment.issue(env: [:], secrets: [name]), name)
        }
    }

    func testNamesOutsideTheIdentifierAlphabetAreRejected() {
        for name in ["SSH_AUTH_SOCK\u{0}", "1SSH", "A B", "SSH-AUTH", "É", "PATH\n", ""] {
            XCTAssertNotNil(MacMCPEnvironment.issue(env: [name: "fixture"]), name.debugDescription)
        }
    }

    func testNamesAndValuesAreBoundedBeforeSaveAndLaunch() throws {
        let store = MacMCPServers(url: nil, journal: Journal(url: nil))
        var server = MacMCPServer(id: "sample", name: "Sample", command: "sample", args: [])
        let path = try XCTUnwrap(MacMCPServers.environment(for: server, secrets: [:])["PATH"])
        let validNames = ["GITHUB_TOKEN", "_", "mixed_Case0", "GIT", "MY_PATH", "http_proxy_suffix", String(repeating: "a", count: 64)]
        let limit = String(repeating: "é", count: 2048)
        for name in validNames {
            server.env = [name: limit]
            XCTAssertNoThrow(try store.save(server).get())
            let env = try MacMCPServers.environment(for: server, secrets: [:])
            XCTAssertEqual(env[name], limit)
            XCTAssertEqual(env["PATH"], path)
        }
        for name in ["PATH", "Path", "", "9ABC", "BAD-NAME", "A=B", "A\n", "é", String(repeating: "a", count: 65)] {
            server.env = [name: "fixture"]
            XCTAssertThrowsError(try store.save(server).get(), name)
            XCTAssertThrowsError(try MacMCPServers.environment(for: server, secrets: [:]), name)
        }
        server.env = [:]
        server.secrets = ["PATH"]
        XCTAssertThrowsError(try MacMCPServers.environment(for: server, secrets: ["PATH": "fixture"]))
        server.secrets = ["TOKEN"]
        for value in [limit + "a", "a\0b", "a\rb", "a\nb", "a\r\nb", "a\u{2028}b"] {
            XCTAssertThrowsError(try MacMCPServers.environment(for: server, secrets: ["TOKEN": value]))
            server.env = ["TOKEN": value]
            XCTAssertThrowsError(try store.save(server).get())
            server.env = [:]
        }
    }

    func testImportsAndPresetsFollowTheLaunchPolicy() throws {
        for text in [
            #"{"command":"sample","env":{"Node_Options":"fixture"}}"#,
            "/mcp add sample Sample env Path=fixture sample",
            #"{"command":"PATH=unused sample"}"#,
            #"{"command":"/usr/bin/env","args":["Path=unused","sample"]}"#,
            "claude mcp add --env a/b=1 sample -- sample",
            "claude mcp add --env npm_Config_registry=fixture sample -- sample",
            #"{"command":"sample","env":{"TOKEN":"a\nb"}}"#, "TOKEN='a\nb' sample",
            #"{"command":"sample","env":{"TOKEN":[]}}"#, #"{"command":"sample","env":[]}"#
        ] {
            XCTAssertThrowsError(try MacMCPImport.parse(text).get(), text)
        }
        let store = MacMCPServers(url: nil, journal: Journal(url: nil))
        let presets = store.availablePresets
        XCTAssertFalse(presets.isEmpty)
        for preset in presets {
            XCTAssertNil(preset.environmentIssue, preset.id)
            XCTAssertNoThrow(try MacMCPServers.environment(for: preset, secrets: [:]), preset.id)
        }
    }

    func testTheLauncherPassesArgumentsDirectlyToTheResolvedExecutable() throws {
        let client = MCPStdioClient(command: "true", args: ["literal=value"], environment: ["PATH": "/usr/bin"])
        XCTAssertEqual(client.process.executableURL?.path, "/usr/bin/true")
        XCTAssertEqual(client.process.arguments, ["literal=value"])
        let missing = MCPStdioClient(command: "REGION=west", args: ["sample"], environment: ["PATH": "/usr/bin"])
        XCTAssertNil(missing.process.executableURL)
        XCTAssertThrowsError(try missing.start())
    }

    func testLegacyConfigurationIsReportedWithoutStartingAProcess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("started")
        let file = root.appendingPathComponent("mcp.json")
        let log = root.appendingPathComponent("log")
        let journal = Journal(url: log)
        let server = MacMCPServer(id: "legacy", name: "Legacy", command: "/usr/bin/touch", args: [marker.path], env: ["OPENAI_BASE_URL": "unused-fixture"])
        try JSONEncoder().encode(["servers": [server]]).write(to: file)
        let store = MacMCPServers(url: file, journal: journal)
        let issue = try XCTUnwrap(store.find(server.id)?.environmentIssue)
        XCTAssertTrue(issue.message.contains("OPENAI_BASE_URL"))
        XCTAssertTrue(issue.message.contains("Remove"))
        XCTAssertEqual(store.catalog().first?["error"] as? String, issue.message)
        store.confirm = { _ in XCTFail("A blocked server cannot request tool approval"); return false }
        XCTAssertThrowsError(try store.call(server: server.id, tool: "list", arguments: [:]).get()) { error in
            XCTAssertEqual((error as? HarnessFailure)?.message, issue.message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        journal.flush()
        let logged = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(logged.contains(issue.message))
        XCTAssertFalse(logged.contains("unused-fixture"))
        var corrected = server
        corrected.env = [:]
        XCTAssertNoThrow(try store.save(corrected).get())
        XCTAssertNil(store.find(server.id)?.environmentIssue)
    }

    func testStaleSettingsAndCatalogReconnectCannotReplaceAnApprovedLaunch() throws {
        let store = MacMCPServers(url: nil, journal: Journal(url: nil))
        let original = try XCTUnwrap(RemoteMCPApp.catalog.first).server
        _ = try store.save(original).get()
        var changed = original
        changed.url = nil
        changed.command = "sample"
        changed.env = ["REGION": "west"]
        _ = try store.save(changed).get()
        var stale = original
        stale.enabled = false
        XCTAssertThrowsError(try store.save(stale, ifCurrent: { $0 == original }).get())
        XCTAssertThrowsError(try store.connectInBackground(original).get())
        XCTAssertEqual(store.find(original.id), changed)
    }
}
