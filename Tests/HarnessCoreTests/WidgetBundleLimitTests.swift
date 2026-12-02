import XCTest
@testable import HarnessCore

final class WidgetBundleLimitTests: XCTestCase {
    func testBundleStopsWalkingOnceOversizedAndKeepsSmallBundlesIntact() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("widget-bundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let module = directory.appendingPathComponent("harness_mcp.py")
        try GuestFiles.harnessMCP.write(to: module, atomically: true, encoding: .utf8)

        let script = #"""
        import base64
        import io
        import random
        import runpy
        import sys
        import tarfile
        from pathlib import Path
        from unittest.mock import patch

        guest = runpy.run_path(sys.argv[1])
        bundle = guest["widget_bundle"]
        root = Path(sys.argv[1]).parent / "widgets"
        folder = root / "widget"
        folder.mkdir(parents=True)
        (folder / "asset.txt").write_bytes(b"fixture asset")
        (folder / "widget.loom").write_bytes(b"older source")
        encoded = bundle(folder, "widget", b"fixture source")
        with tarfile.open(fileobj=io.BytesIO(base64.b64decode(encoded)), mode="r:gz") as archive:
            assert archive.getnames() == ["widget", "widget/asset.txt", "widget/widget.loom"]
            assert archive.extractfile("widget/asset.txt").read() == b"fixture asset"
            assert archive.extractfile("widget/widget.loom").read() == b"fixture source"

        generator = random.Random(177)
        for index in range(5):
            (folder / ("asset-%s.bin" % index)).write_bytes(generator.randbytes(930 * 1024))
        (folder / "zzz.txt").write_bytes(b"trailing fixture")
        inspected = []
        gettarinfo = tarfile.TarFile.gettarinfo

        def record(archive, name, *args, **kwargs):
            inspected.append(Path(name).name)
            return gettarinfo(archive, name, *args, **kwargs)

        with patch.object(tarfile.TarFile, "gettarinfo", record):
            assert bundle(folder, "widget", b"fixture source") is None
        assert "zzz.txt" not in inspected, inspected
        with patch("os.path.expanduser", side_effect=lambda path: str(root) if path == "~/widgets" else path):
            payload = guest["attach_widget"]({"name": "widget"}, True)
        assert payload["loom"] == "older source"
        assert "bundle" not in payload
        """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", script, module.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
