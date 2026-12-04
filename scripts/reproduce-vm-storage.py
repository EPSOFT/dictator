#!/usr/bin/env python3
import os
import runpy
import shutil
import subprocess
import tarfile
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

DISK_BYTES = 16 << 30
COPY = r"""
import Darwin
import Foundation

let source = CommandLine.arguments[1]
let expected = try URL(fileURLWithPath: source).resourceValues(forKeys: [.fileSizeKey]).fileSize
let target = URL(fileURLWithPath: CommandLine.arguments[2])
let volume = try target.deletingLastPathComponent().resourceValues(forKeys: [.volumeSupportsSparseFilesKey, .volumeMaximumFileSizeKey])
let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
timer.setEventHandler { _ = try? target.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize }
timer.resume()
let result = copyfile(source, target.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_DATA_SPARSE))
let error = errno
timer.cancel()
let bytes = try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize
print("copyfile status=\(result) errno=\(result == 0 ? 0 : error) fileSize=\(bytes ?? -1) oldSizeCheck=\(bytes == expected) sparse=\(volume.volumeSupportsSparseFiles == true) maxFile=\(volume.volumeMaximumFileSize ?? -1)")
exit(result == 0 ? 0 : 1)
"""


def measure(label, command, file, fits):
    start = time.monotonic()
    result = subprocess.run(command)
    size = file.stat() if file.exists() else None
    print(f"{label}: exit={result.returncode} logical={size.st_size if size else 'missing'} "
          f"allocated={size.st_blocks * 512 if size else 'missing'} elapsed={time.monotonic() - start:.1f}s", flush=True)
    assert (result.returncode == 0 and size is not None and size.st_size == DISK_BYTES) == fits


@contextmanager
def mounted_image(root, filesystem, size):
    drive = root / "mount"
    image = root / "drive.sparseimage"
    subprocess.run(["hdiutil", "create", "-quiet", "-size", size, "-type", "SPARSE", "-fs", filesystem,
                    "-volname", "DX", image], check=True)
    subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", drive, image], check=True)
    try:
        yield drive
    finally:
        subprocess.run(["hdiutil", "detach", str(drive)], check=True)
        image.unlink()


def reproduce(root):
    (root / "mount").mkdir()
    helper = root / "copy.swift"
    helper.write_text(COPY)
    subprocess.run(["swiftc", helper, "-o", root / "copy"], check=True)
    raw = root / "disk.raw"
    with raw.open("wb") as file:
        file.write(b"VM disk")
        file.seek(DISK_BYTES // 2)
        file.write(b"second extent")
        file.truncate(DISK_BYTES)
    zstd = shutil.which("zstd")
    if not zstd:
        raise SystemExit("zstd is required for the golden image fixture")
    compressed = root / "dictator-arm64.raw.zst"
    subprocess.run([zstd, "-q", "-1", raw, "-o", compressed], check=True)
    golden = root / "golden.tar"
    with tarfile.open(golden, "w") as archive:
        archive.add(compressed, arcname=compressed.name)
    pack = runpy.run_path(str(Path(__file__).with_name("pack-memory-models.py")))
    models = root / "models.tar"
    members = []
    with tarfile.open(models, "w", format=tarfile.PAX_FORMAT) as archive:
        for path, _, size, _ in pack["FILES"]:
            member = "memory-models/" + path
            members.append(member)
            fixture = root / member
            fixture.parent.mkdir(parents=True, exist_ok=True)
            with fixture.open("wb") as file:
                file.truncate(size)
            archive.add(fixture, arcname=member, filter=pack["normalized"])
    for fs in ["APFS", "ExFAT", "MS-DOS FAT32", "HFS+"]:
        print(f"\n{fs}", flush=True)
        with mounted_image(root, fs, "40g") as drive:
            target = drive / raw.name
            fits = fs != "MS-DOS FAT32"
            measure("move", [root / "copy", raw, target], target, fits)
            target.unlink(missing_ok=True)
            command = 'set -o pipefail; ulimit -f "$1" && /usr/bin/tar -xOf "$4" dictator-arm64.raw.zst | "$2" -q -d --long=27 --sparse -o "$3"'
            measure("golden", ["/bin/bash", "-c", command, "golden", str(DISK_BYTES // 1024),
                               zstd, target, golden], target, fits)
            target.unlink(missing_ok=True)
            subprocess.run(["/usr/bin/tar", "-x", "--no-same-owner", "--no-same-permissions", "-f",
                            models, "-C", drive, "--", *members], check=True)
            for member in members:
                assert (drive / member).stat().st_size == (root / member).stat().st_size
            print(f"models: extracted {len(members)} members, all logical sizes match", flush=True)
            environment = dict(os.environ, DICTATOR_TEST_VM_MOUNT=str(drive), AGENT_HARNESS_HOME=str(root / "test-home"),
                               AGENT_HARNESS_KEYCHAIN_SERVICE="org.telegram.agent-harness.tests.storage")
            subprocess.run(["swift", "test", "--package-path", Path(__file__).resolve().parents[1],
                            "--filter", "VMStorageTests.testMoveToMountedDiskImage"], env=environment, check=True)
    with mounted_image(root, "ExFAT", "128m") as drive:
        result = subprocess.run(["/usr/bin/tar", "-x", "--no-same-owner", "--no-same-permissions", "-f",
                                 models, "-C", drive, "--", *members], stderr=subprocess.PIPE, text=True)
        print(f"128 MiB exFAT model extraction: exit={result.returncode} {result.stderr.strip()}", flush=True)
        assert result.returncode != 0
        assert any(not (drive / member).exists() or (drive / member).stat().st_size != (root / member).stat().st_size
                   for member in members)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="dictator-vm-storage-") as temporary:
        reproduce(Path(temporary))
