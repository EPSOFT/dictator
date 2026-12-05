import Foundation

enum MacMCPEnvironment {
    private static let reserved: Set<String> = [
        "PATH", "HOME", "SHELL", "TMPDIR", "ENV", "BASH_ENV", "ZDOTDIR", "IFS", "PS4", "PROMPT_COMMAND",
        "NODE_OPTIONS", "NODE_PATH", "NODE_EXTRA_CA_CERTS", "NODE_TLS_REJECT_UNAUTHORIZED", "PERLLIB",
        "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS", "CLASSPATH", "SSL_CERT_FILE", "SSL_CERT_DIR",
        "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
        "GOFLAGS", "RUSTC_WRAPPER", "RUSTFLAGS",
        "ESBUILD_BINARY_PATH", "GRPC_PROXY",
        "SSLKEYLOGFILE", "RANDFILE", "HTTPLIB2_CA_CERTS", "GRPC_DEFAULT_SSL_ROOTS_FILE_PATH",
        "FTP_PROXY", "SOCKS_PROXY", "SOCKS4_PROXY", "SOCKS5_PROXY", "WS_PROXY", "WSS_PROXY",
        "NODE_REPL_EXTERNAL_MODULE", "NODE_V8_COVERAGE", "NODE_DEBUG", "PHPRC", "PHP_INI_SCAN_DIR",
        "GOPATH", "GOROOT", "GOPROXY", "GOENV", "GOBIN", "GOMODCACHE", "GOCACHE", "GOTMPDIR", "GOPRIVATE", "GONOSUMDB",
        "GONOSUMCHECK", "GONOPROXY", "GOINSECURE", "GOSUMDB", "GOTOOLCHAIN", "GOEXPERIMENT", "GOWORK",
        "CDPATH", "FPATH", "GLOBIGNORE", "SHELLOPTS", "BASHOPTS", "INPUTRC", "HISTFILE", "FIGNORE", "MAIL", "MAILPATH",
        "PS1", "PS2", "PS3",
        "EDITOR", "VISUAL", "FCEDIT", "PAGER", "MANPAGER", "MANPATH", "MANOPT", "BROWSER", "ASKPASS",
        "LESS", "LESSOPEN", "LESSCLOSE", "LESSKEY", "LESSHISTFILE", "LESSSECURE",
        "TERMINFO", "TERMINFO_DIRS", "TERMCAP", "TZDIR", "LOCPATH", "NLSPATH", "GCONV_PATH", "HOSTALIASES",
        "RES_OPTIONS", "LOCALDOMAIN", "RESOLV_HOST_CONF", "NIS_PATH", "SASL_PATH", "LDAPCONF", "LDAPRC",
        "PWD", "OLDPWD", "TMP", "TEMP", "TEMPDIR", "TMPPREFIX", "DISPLAY", "XAUTHORITY",
        "WGETRC", "NETRC", "KUBECONFIG", "CONTAINER_HOST", "GH_CONFIG_DIR", "GH_HOST", "VIRTUAL_ENV",
        "AWS_CONFIG_FILE", "AWS_SHARED_CREDENTIALS_FILE", "AWS_CA_BUNDLE", "AZURE_CONFIG_DIR",
        "CC", "CXX", "CPP", "AR", "AS", "NM", "LD", "CFLAGS", "CXXFLAGS", "CPPFLAGS", "LDFLAGS", "MAKEFLAGS", "MAKEFILES",
        "MFLAGS", "CPATH", "LIBRARY_PATH", "SDKROOT", "DEVELOPER_DIR", "TOOLCHAINS", "CFFIXED_USER_HOME",
        "RSYNC_RSH", "RSYNC_PROXY", "RSYNC_CONNECT_PROG", "R_ENVIRON", "R_ENVIRON_USER",
        "PGPASSFILE", "PGSYSCONFDIR", "PGOPTIONS", "NODE_ICU_DATA", "NODE_COMPILE_CACHE"
    ]
    private static let reservedPrefixes = [
        "DYLD_", "LD_", "NPM_CONFIG_", "YARN_", "PNPM_", "COREPACK_", "BUN_", "DENO_", "PYTHON",
        "PIP_", "UV_", "PERL5", "RUBY", "GEM_", "BUNDLE_", "GIT_", "CARGO_",
        "SSL_", "OPENSSL_", "SSH_", "GNUPG", "GPG_", "PASSWORD_STORE_", "KRB5", "XDG_", "SUDO_", "DBUS_",
        "CURL_", "BASH_", "PERL_", "PERLIO", "LUA_", "RUSTC", "RUSTUP", "RUSTDOC", "CGO_", "JAVA_", "JDK_", "_JAVA_",
        "MAVEN_", "GRADLE_", "DOTNET_", "COMPLUS_", "CORECLR_", "MONO_", "ASPNETCORE_", "ELECTRON_",
        "CMAKE_", "PKG_CONFIG", "C_INCLUDE", "CPLUS_INCLUDE", "OBJC_", "MALLOC", "__CF", "__XPC_", "CFNETWORK_", "TS_NODE_", "GLOBAL_AGENT_",
        "NSZOMBIE", "NSDEBUG", "NSUNBUFFERED", "NSAUTORELEASE", "NSDEALLOCATE",
        "DOCKER_", "COMPOSE_", "PODMAN_", "KUBE_", "KUBERNETES_", "TF_", "ANSIBLE_", "CLOUDSDK_", "HOMEBREW_",
        "NVM_", "RBENV_", "PYENV_", "ASDF_", "VOLTA_", "FNM_", "MISE_", "SDKMAN_", "CONDA_", "POETRY_", "PIPENV_",
        "AWS_ENDPOINT_URL", "AWS_CONTAINER_", "AWS_EC2_METADATA", "AWS_WEB_IDENTITY", "AWS_CONFIG", "AWS_SHARED",
        "HG", "PERLDB", "COMPOSER_", "SBT_", "ANT_", "JVM_", "JAVAC_", "KOTLIN_", "SCALA_", "GROOVY_",
        "PGSERVICE", "PGSSL", "PGGSS", "MYSQL_", "TCLLIBPATH", "TCL_LIBRARY", "TK_LIBRARY", "JULIA_", "ERL_",
        "ERLANG_", "ELIXIR_", "GHC_", "WEBKIT_INSPECTOR_"
    ]
    private static let modelProviders = [
        "ANTHROPIC", "OPENAI", "AZURE_OPENAI", "GEMINI", "GOOGLE", "GROQ", "MISTRAL", "COHERE", "DEEPSEEK",
        "OLLAMA", "OPENROUTER", "PERPLEXITY", "TOGETHER", "FIREWORKS", "XAI", "HUGGINGFACE", "HF",
        "BEDROCK", "AWS_BEDROCK", "VERTEX", "GOOGLE_VERTEX", "CEREBRAS", "DASHSCOPE", "MOONSHOT", "ZHIPU"
    ]

    private static func isReserved(_ name: String) -> Bool {
        if reserved.contains(name) || reservedPrefixes.contains(where: name.hasPrefix) {
            return true
        }
        if name.hasPrefix("R_"), name.contains("PROFILE") {
            return true
        }
        return (name.hasSuffix("_BASE_URL") || name.hasSuffix("_API_BASE"))
            && modelProviders.contains { name.hasPrefix($0 + "_") }
    }

    static func issue(env: [String: String], secrets: [String] = [], secretValues: [String: String] = [:]) -> HarnessFailure? {
        for name in Set(env.keys).union(secrets).sorted() {
            guard name.utf8.count <= 64, name.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil else {
                return HarnessFailure(CoreL10n.message("mcp.environment.invalidName", MacCommandLine.argument(name)))
            }
            let upper = name.uppercased()
            if isReserved(upper) {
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
