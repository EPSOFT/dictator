#!/usr/bin/env python3
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parent
RECIPES = ROOT / "golden"
MODELS = runpy.run_path(str(ROOT / "pack-memory-models.py"))
LAYERS = ("golden-base", "memory-pack", "toolbox-pack", "opencode-pack")


def write_json(path, value):
    path.write_text(json.dumps(value, sort_keys=True, indent=2) + "\n")


def digest(path):
    with path.open("rb") as file:
        hasher = hashlib.sha256()
        for chunk in iter(lambda: file.read(4 << 20), b""):
            hasher.update(chunk)
        return hasher.hexdigest()


def record(path, name):
    return dict(path=name, bytes=path.stat().st_size, sha256=digest(path))


def fingerprint(files):
    lines = sorted("{path}\t{bytes}\t{sha256}".format(**file) for file in files)
    return hashlib.sha256("\n".join(lines).encode()).hexdigest()[:16]


def fetch(pin, target):
    if target.is_file() and digest(target) == pin["sha256"]:
        return
    partial = target.with_suffix(".part")
    subprocess.run(["curl", "-q", "-fLsS", "--proto", "=https", "--retry", "3", "-o", partial, pin["url"]], check=True)
    if digest(partial) != pin["sha256"]:
        raise ValueError("Source hash mismatch for " + pin["url"])
    partial.replace(target)


def add_opencode(work, release, cache):
    binary = cache / "opencode-linux-arm64.tar.gz"
    fetch(release, binary)
    with tarfile.open(binary) as source, tarfile.open(work / "payload.tar.xz", "w:xz", preset=3) as tar:
        name = "home/hermes/.opencode/bin/opencode"
        member = source.getmember("opencode")
        if not member.isfile():
            raise ValueError("Expected a regular opencode binary")
        info = tarfile.TarInfo(name)
        info.mode, info.size = 0o755, member.size
        tar.addfile(info, source.extractfile(member))
        link = tarfile.TarInfo("usr/local/bin/opencode")
        link.type, link.linkname, link.mode = tarfile.SYMTYPE, "/" + name, 0o777
        tar.addfile(link)


def build(args, home):
    output = args.out.resolve()
    output.mkdir(parents=True, exist_ok=True)
    cache = home / "cache"
    vm = home / "vm"
    disk = vm / "disk.raw"
    cache.mkdir(exist_ok=True)
    vm.mkdir(exist_ok=True)
    generated = home / "recipes"
    generated.mkdir(exist_ok=True)

    def guest(step, directory):
        try:
            subprocess.run([args.cli, "golden", step, directory], check=True)
        except subprocess.CalledProcessError:
            log = directory / "build.log"
            if log.is_file():
                shutil.copyfile(log, home / "failed-pack.log")
            raise

    def prepare_provisioned(work):
        inputs = [record(generated / key, key) for key in ("seed", "bootstrap")]
        inputs.append(record(RECIPES / "debian.json", "debian.json"))
        provisioned = cache / ("provisioned-" + fingerprint(inputs) + ".raw")
        disk.unlink(missing_ok=True)
        if provisioned.is_file():
            subprocess.run(["cp", "-c", provisioned, disk], check=True)
            return
        debian = cache / "debian-genericcloud-arm64.tar.xz"
        fetch(json.loads((RECIPES / "debian.json").read_text()), debian)
        subprocess.run(["tar", "-xJf", debian, "-C", vm, "disk.raw"], check=True)
        with disk.open("r+b") as raw:
            raw.truncate(16 << 30)
        guest("provision", work)
        temporary = provisioned.with_suffix(".part")
        subprocess.run(["cp", "-c", disk, temporary], check=True)
        temporary.replace(provisioned)

    guest("recipes", generated)
    layers = {}
    base = None
    for name in LAYERS:
        with tempfile.TemporaryDirectory(prefix="work-", dir=home) as directory:
            work = Path(directory)
            inputs = []
            def copy(file):
                shutil.copyfile(file, work / file.name)
                inputs.append(record(file, file.name))

            if name == "golden-base":
                for item in ("seed", "seal", "bootstrap"):
                    copy(generated / item)
                copy(RECIPES / "debian.json")
            else:
                (work / "base").write_text(base["fingerprint"])
                inputs.append(record(work / "base", "base"))
                for file in sorted((RECIPES / name).iterdir()):
                    copy(file)
                if name != "opencode-pack":
                    copy(RECIPES / "debs.sh")
                    copy(generated / "apt-snapshot")
                    copy(RECIPES / ("memory.lock" if name == "memory-pack" else "toolbox.lock"))
                if name == "memory-pack":
                    for item in ("memory.env", "harness-hindsight.service", "harness-hindsight-listener.service"):
                        copy(generated / item)
                    inputs.extend(dict(path="models/" + path, bytes=size, sha256=sha) for path, _, size, sha in MODELS["FILES"])
                if name == "toolbox-pack":
                    copy(generated / "toolbox.apt")
            inputs.append(record(Path(__file__), "golden-layers.py"))
            key = fingerprint(inputs)
            records = output / "published" / name
            records.mkdir(parents=True, exist_ok=True)
            saved = records / (key + ".json")
            if saved.exists():
                item = json.loads(saved.read_text())
                folder = output / name / item["fingerprint"]
                archive = folder / item["archive"]["name"]
                if archive.is_file() and archive.stat().st_size == item["archive"]["bytes"] and (folder / archive.with_suffix(".json").name).is_file() and digest(archive) == item["archive"]["sha256"]:
                    layers[name] = item
                    if name == "golden-base":
                        base = item
                    print("Published; skipping", name, item["fingerprint"], flush=True)
                    continue
            print("Building", name, key, flush=True)
            write_json(work / "inputs.json", sorted(inputs, key=lambda f: f["path"]))
            members = ["inputs.json"]
            raw_size = None
            if name == "golden-base":
                prepare_provisioned(work)
                guest("seal", work)
                raw_size = disk.stat().st_size
                subprocess.run(["zstd", "-q", "-T0", "-16", "--long=27", "-o", work / "dictator-arm64.raw.zst", disk], check=True)
                members.append("dictator-arm64.raw.zst")
            else:
                if name == "opencode-pack":
                    add_opencode(work, json.loads((work / "release.json").read_text()), cache)
                else:
                    if name == "toolbox-pack":
                        prepare_provisioned(work)
                    else:
                        base_archive = output / "golden-base" / base["fingerprint"] / base["archive"]["name"]
                        disk.unlink(missing_ok=True)
                        with tarfile.open(base_archive) as tar:
                            with (work / "base.zst").open("wb") as compressed:
                                shutil.copyfileobj(tar.extractfile("dictator-arm64.raw.zst"), compressed, 4 << 20)
                        subprocess.run(["zstd", "-qd", "--sparse", "--long=27", "-o", disk, work / "base.zst"], check=True)
                        (work / "base.zst").unlink()
                    if name == "memory-pack":
                        for path, url, size, sha in MODELS["FILES"]:
                            MODELS["fetch"](path, url, size, sha, [str(cache / "models")], str(work / "models" / path))
                    guest("pack", work)
                members.extend(("payload.tar.xz", "install.sh", "check.sh"))
            files = [record(work / member, member) for member in sorted(members)]
            fp = fingerprint(files)
            metadata = dict(name=name, asset=name, fingerprint=fp, files=files, inputFingerprint=key,
                            baseFingerprint=base["fingerprint"] if base else None, rawBytes=raw_size)
            write_json(work / "pack.json", metadata)
            filename = "dictator-" + name + "-" + fp + ".tar"
            parent = output / name
            parent.mkdir(exist_ok=True)
            with tempfile.TemporaryDirectory(dir=parent) as temporary:
                stage = Path(temporary)
                archive = stage / filename
                with tarfile.open(archive, "w", format=tarfile.USTAR_FORMAT) as tar:
                    for member in sorted(members + ["pack.json"]):
                        info = tar.gettarinfo(str(work / member), arcname=member)
                        info.uid = info.gid = info.mtime = 0
                        info.uname = info.gname = ""
                        info.mode = 0o755 if member.endswith(".sh") else 0o644
                        with (work / member).open("rb") as handle:
                            tar.addfile(info, handle)
                metadata["archive"] = dict(name=filename, bytes=archive.stat().st_size, sha256=digest(archive))
                write_json(archive.with_suffix(".json"), metadata)
                folder = parent / fp
                folder.mkdir(exist_ok=True)
                archive.replace(folder / filename)
                archive.with_suffix(".json").replace(folder / archive.with_suffix(".json").name)
            tmp = saved.with_suffix(".tmp")
            write_json(tmp, metadata)
            tmp.replace(saved)
            layers[name] = metadata
            if name == "golden-base":
                base = metadata
            print(name, fp, metadata["archive"]["bytes"], flush=True)
    release = output / args.build
    release.mkdir(exist_ok=True)
    tmp = release / "manifest.tmp"
    write_json(tmp, dict(build=args.build, layers=layers))
    tmp.replace(release / "manifest.json")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("build")
    parser.add_argument("out", type=Path)
    parser.add_argument("cli", type=Path)
    args = parser.parse_args()
    if not args.build.isascii() or not args.build.isdigit() or len(args.build) > 20:
        parser.error("Expected a numeric build")
    home = Path(os.environ["AGENT_HARNESS_HOME"]).resolve()
    home.mkdir(parents=True, exist_ok=True)
    marker = home / "layer-builder.lock"
    if not marker.exists() and any(home.iterdir()):
        parser.error("Use an empty dedicated AGENT_HARNESS_HOME for the first build")
    with marker.open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        build(args, home)
