import Foundation

enum GoldenPacks {
    static let opencode = HarnessPlugin(id: "opencode", name: "opencode", summary: "", detail: "", capability: "opencode", symbol: "terminal", downloadMB: 80, version: 1, minimumMemoryMB: 0, installScript: """
    bash -euo pipefail >>"$LOG" 2>&1 <<'INSTALL_OPENCODE' || fail "opencode install"
      dir=$(mktemp -d)
      trap 'rm -rf "$dir"' EXIT
      cd "$dir"
      curl --fail --location --retry 3 --max-time 300 https://github.com/anomalyco/opencode/releases/download/v1.19.6/opencode-linux-arm64.tar.gz -o opencode.tar.gz
      echo '5b68c1f4c5e75b4134e664cc8f36d634d64208d4fcfe5bcf3b48bab699c2dbac  opencode.tar.gz' | sha256sum -c -
      tar -xzf opencode.tar.gz opencode
      install -D -m 0755 opencode /opt/dictator/opencode.new
      mv -f /opt/dictator/opencode.new /opt/dictator/opencode
      ln -sfnT /opt/dictator/opencode /usr/local/bin/opencode
      runuser -u hermes -- mkdir -p /home/hermes/.opencode/bin
      runuser -u hermes -- ln -sfnT /opt/dictator/opencode /home/hermes/.opencode/bin/opencode
      test "$(runuser -u hermes -- env OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_MODELS_FETCH=1 /usr/local/bin/opencode --version)" = 1.19.6
    INSTALL_OPENCODE
    """)

    static var names: [String] {
        [HarnessPlugins.memoryId, HarnessPlugins.toolboxId, opencode.id].map { $0 + "-pack" }
    }

    static func supported(_ plugin: HarnessPlugin) -> Bool {
        let stock = plugin.id == opencode.id ? opencode : HarnessPlugins.plugin(id: plugin.id)
        return [opencode.id, HarnessPlugins.memoryId, HarnessPlugins.toolboxId].contains(plugin.id)
            && stock.map(HarnessPlugins.signature) == HarnessPlugins.signature(plugin)
    }

    static func script(_ plugins: [HarnessPlugin]) -> String {
        guard !plugins.isEmpty else { return "" }
        let jobs = plugins.map { plugin in
            "if wanted \(plugin.id); then try_pack \(plugin.id) \(HarnessPlugins.signature(plugin)) > /var/log/harness-pack-\(plugin.id).log 2>&1 & pack_jobs+=($!); fi"
        }.joined(separator: "\n")
        return """
        try_pack() (
          set -euo pipefail
          id=$1
          signature=$2
          dir=$(mktemp -d /var/tmp/dictator-pack.XXXXXXXX)
          trap 'rm -rf "$dir"' EXIT
          cd "$dir"
          report "plugin $id: checking for a prebuilt pack"
          curl -fsS --max-time 1200 \(GuestScripts.guestProxyURL)/harness/packs/$id -o pack.tar
          tar -xf pack.tar pack.json payload.tar.xz install.sh check.sh
          rm pack.tar
          python3 - "$id-pack" <<'VERIFY_PACK'
        import json, pathlib, sys
        pack = json.loads(pathlib.Path("pack.json").read_bytes())
        base = pathlib.Path("/usr/share/dictator/golden-base").read_text().strip()
        sys.exit(0 if pack["name"] == sys.argv[1] and pack["baseFingerprint"] == base else 1)
        VERIFY_PACK
          report "plugin $id: installing the prebuilt pack"
          configure_interrupted() { flock /run/harness-apt.lock dpkg --configure -a || true; }
          configure_interrupted
          if ! bash install.sh; then
            configure_interrupted
            bash install.sh
          fi
          bash check.sh
          mkdir -p \(HarnessPlugins.defaultMarkers) \(HarnessPlugins.addonMarkers)
          touch \(HarnessPlugins.addonMarkers)/$id
          echo "$signature" > \(HarnessPlugins.defaultMarkers)/$id
          report "plugin $id: installed"
        )
        pack_jobs=()
        \(jobs)
        for job in "${pack_jobs[@]}"; do wait "$job" || true; done
        remaining=""
        for id in $todo; do
          if [ ! -s \(HarnessPlugins.defaultMarkers)/$id ] || ! grep -Fqx "$(expected_signature "$id")" \(HarnessPlugins.defaultMarkers)/$id; then remaining="$remaining $id"; fi
        done
        todo=$remaining
        [ -n "$todo" ] || exit 0
        for id in $todo; do
          report "golden: the $id pack didn't install: $(tail -n 3 /var/log/harness-pack-$id.log 2>/dev/null | tr '\n' ' ' | tr -cd '[:print:]' | cut -c1-300)"
          report "plugin $id: using the background installer"
        done
        """
    }
}
