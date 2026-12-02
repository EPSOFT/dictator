import Foundation

public enum GoldenBuilder {
    static let commit = "a6d60eda2aa6d0bf59189a79647ca8e35600a141"
    static let release = HermesRelease(tag: "v0.23.6", commit: commit, url: "")
    static let shallowCheckout = "su - hermes -c 'mkdir -p ~/.hermes && git clone --quiet --depth 1 --branch v0.23.6 https://github.com/NousResearch/hermes-agent.git ~/.hermes/hermes-agent' || exit 1"
    static let pinPackages = """
    cp /etc/apt/sources.list.d/debian.sources /etc/apt/sources.list.d/debian.sources.original
    sed -Ei 's!^URIs: .*debian-security.*!URIs: https://snapshot.debian.org/archive/debian-security/20261201T000000Z!; t pinned; s!^URIs: .*!URIs: https://snapshot.debian.org/archive/debian/20261201T000000Z!; :pinned; s/^Suites: trixie .*/Suites: trixie/; /^Types:/a Check-Valid-Until: no' /etc/apt/sources.list.d/debian.sources
    """

    public static func build(_ step: String, output: URL, completion: @escaping (Result<URL, Error>) -> Void) throws {
        let seed = GuestScripts.userData(config: .default, hermes: release, golden: true)
        if step == "recipes" {
            let recipes = [
                "seed": seed,
                "seal": GoldenGuest.seal,
                "bootstrap": GuestScripts.bootstrap(config: .default, agentAPIKey: ""),
                "apt-snapshot": pinPackages,
                "memory.env": (HarnessPlugins.offlineEnvironment + HarnessPlugins.memoryEnvironment).joined(separator: "\n"),
                "harness-hindsight.service": HarnessPlugins.memoryService,
                "harness-hindsight-listener.service": HarnessPlugins.memoryListener,
                "toolbox.apt": HarnessPlugins.toolboxApt.joined(separator: " ")
            ]
            for (name, recipe) in recipes {
                try recipe.write(to: output.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            completion(.success(output))
            return
        }
        guard ["provision", "seal", "pack"].contains(step), let home = HarnessPaths.homeOverride else { throw HarnessFailure("A builder step requires an isolated Debug home") }
        let paths = HarnessPaths(root: URL(fileURLWithPath: home))
        let lock = InstanceLock.forHarness(paths)
        guard lock.acquire() else { throw HarnessFailure("The builder home is in use") }
        let harness = try Harness(paths: paths, secrets: SecretStore(service: "org.telegram.golden.builder.\(UUID().uuidString)"))
        let images = ImageStore(paths: paths, journal: harness.journal)
        if step == "provision" { try images.makeSeed(userData: seed, metaData: GuestScripts.metaData(instanceId: "golden-build")) }
        let pack = GoldenGuest.task("""
        mkdir -p /mnt/golden
        mount -t virtiofs golden /mnt/golden
        cd /mnt/golden
        bash build.sh > build.log 2>&1
        """)
        harness.goldenBoot(disk: paths.disk, script: step == "seal" ? GoldenGuest.seal : pack, network: step != "seal", seed: step == "provision", directory: step == "pack" ? output : nil, timeout: 3600) { result in
            harness.journal.flush()
            lock.release()
            completion(result.map { _ in output })
        }
    }
}
