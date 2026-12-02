#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
import sys
import tarfile
import tempfile
import urllib.request

NAME = "memory-models"
EMBEDDING = "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/"
RERANKER = "https://huggingface.co/prithivida/flashrank/resolve/858a1ac046a05663a35367eac852d7f76feeefdd/"
FILES = [
    ("multilingual-e5-small/model_qint8_avx512_vnni.onnx", EMBEDDING + "model_qint8_avx512_vnni.onnx", 118346824, "dd476dd0c2514e9b9be83aeb3853fac0763e0bdf4a71645407587d77c48a2d88"),
    ("multilingual-e5-small/tokenizer.json", EMBEDDING + "tokenizer.json", 17082730, "0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39"),
    ("multilingual-e5-small/sentencepiece.bpe.model", EMBEDDING + "sentencepiece.bpe.model", 5069051, "cfc8146abe2a0488e9e2a0c56de7952f7c11ab059eca145a0a727afce0db2865"),
    ("multilingual-e5-small/tokenizer_config.json", EMBEDDING + "tokenizer_config.json", 443, "a1d6bc8734a6f635dc158508bef000f8e2e5a759c7d92f984b2c86e5ff53425b"),
    ("multilingual-e5-small/special_tokens_map.json", EMBEDDING + "special_tokens_map.json", 167, "d05497f1da52c5e09554c0cd874037a083e1dc1b9cfd48034d1c717f1afc07a7"),
    ("multilingual-e5-small/config.json", EMBEDDING + "config.json", 653, "bbb7c1333fc4b3e27fbc9cd5d2070aabcc1d4dfb99917c3633e772f97545a6b6"),
    ("ms-marco-MultiBERT-L-12/ms-marco-MultiBERT-L-12.zip", RERANKER + "ms-marco-MultiBERT-L-12.zip", 103473926, "2c8ae5542f1538e355e9f295d349fc030b5cf7d398c8728c362f0e5129776971"),
]


def digest(path):
    hasher = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(4 * 1024 * 1024), b""):
            hasher.update(chunk)
    return hasher.hexdigest()


def fetch(path, url, size, sha256, sources, target):
    os.makedirs(os.path.dirname(target), exist_ok=True)
    for source in sources:
        candidate = os.path.join(source, path)
        if os.path.isfile(candidate) and os.path.getsize(candidate) == size and digest(candidate) == sha256:
            with open(candidate, "rb") as reader, open(target, "wb") as writer:
                for chunk in iter(lambda: reader.read(4 * 1024 * 1024), b""):
                    writer.write(chunk)
            return
    print("downloading " + url, file=sys.stderr)
    with urllib.request.urlopen(url, timeout=60) as response, open(target, "wb") as writer:
        for chunk in iter(lambda: response.read(4 * 1024 * 1024), b""):
            writer.write(chunk)
    if os.path.getsize(target) != size or digest(target) != sha256:
        os.remove(target)
        sys.exit("error: %s doesn't match its size or sha256" % path)


def fingerprint():
    lines = sorted("%s\t%d\t%s" % (path, size, sha256) for path, _, size, sha256 in FILES)
    return hashlib.sha256("\n".join(lines).encode()).hexdigest()[:16]


def normalized(info):
    info.mtime = 0
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    info.mode = 0o644
    return info


def main():
    parser = argparse.ArgumentParser(description="Pack Deep Memory's search models for the Dictator updates channel.")
    parser.add_argument("--build", required=True, help="the first Dictator build these models go with")
    parser.add_argument("--out", required=True, help="folder for the archive and the manifest")
    parser.add_argument("--from", dest="sources", action="append", default=[], help="a folder that already holds <model>/<file>; checked before downloading")
    arguments = parser.parse_args()
    os.makedirs(arguments.out, exist_ok=True)
    stamp = fingerprint()
    existing = os.path.join(arguments.out, "dictator-%s-%s.json" % (NAME, stamp))
    if os.path.isfile(existing):
        with open(existing) as handle:
            packed = json.load(handle)["archive"]
        archive = os.path.join(arguments.out, packed["name"])
        if os.path.isfile(archive) and os.path.getsize(archive) == packed["bytes"] and digest(archive) == packed["sha256"]:
            print(json.dumps(packed))
            return
    manifest = {
        "name": NAME,
        "fingerprint": stamp,
        "dictatorBuild": int(arguments.build),
        "files": [{"path": path, "bytes": size, "sha256": sha256} for path, _, size, sha256 in FILES],
        "totalBytes": sum(size for _, _, size, _ in FILES),
    }
    with tempfile.TemporaryDirectory(dir=arguments.out) as staging:
        for path, url, size, sha256 in FILES:
            fetch(path, url, size, sha256, arguments.sources, os.path.join(staging, NAME, path))
        manifest_path = os.path.join(staging, NAME, "manifest.json")
        with open(manifest_path, "w") as handle:
            json.dump(manifest, handle, indent=2, sort_keys=True)
            handle.write("\n")
        archive = os.path.join(arguments.out, "dictator-%s-%s.tar" % (NAME, stamp))
        with tarfile.open(archive + ".part", "w", format=tarfile.PAX_FORMAT) as tar:
            tar.add(manifest_path, arcname=NAME + "/manifest.json", filter=normalized)
            for path, _, _, _ in FILES:
                tar.add(os.path.join(staging, NAME, path), arcname=NAME + "/" + path, filter=normalized)
        os.replace(archive + ".part", archive)
    manifest["archive"] = {"name": os.path.basename(archive), "bytes": os.path.getsize(archive), "sha256": digest(archive)}
    with open(os.path.join(arguments.out, "dictator-%s-%s.json" % (NAME, stamp)), "w") as handle:
        json.dump(manifest, handle, indent=2, sort_keys=True)
        handle.write("\n")
    print(json.dumps(manifest["archive"]))


if __name__ == "__main__":
    main()
