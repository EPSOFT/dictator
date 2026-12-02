import XCTest
@testable import HarnessCore

final class GuestDatabaseRepairTests: XCTestCase {
    func testBootRepairKeepsBusyDatabasesAndStillPreservesDamagedCopies() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("db-repair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let module = directory.appendingPathComponent("repair_db.py")
        try GuestFiles.repairDatabases.write(to: module, atomically: true, encoding: .utf8)

        let script = #"""
        import sqlite3
        import subprocess
        import sys
        from pathlib import Path

        module = Path(sys.argv[1])
        root = module.parent
        database = root / "state.db"
        connection = sqlite3.connect(database)
        try:
            connection.execute("CREATE TABLE fixture (value TEXT)")
            connection.execute("INSERT INTO fixture VALUES ('retained')")
            connection.commit()
            subprocess.run([sys.executable, module, root], check=True, timeout=40)
            assert database.is_file()
            assert not list(root.glob("state.db.malformed-*"))

            connection.execute("BEGIN EXCLUSIVE")
            subprocess.run([sys.executable, module, root], check=True, timeout=40)
            assert database.is_file()
            assert not list(root.glob("state.db.malformed-*"))
            connection.rollback()
        finally:
            connection.close()
        with sqlite3.connect(database) as reopened:
            assert reopened.execute("SELECT value FROM fixture").fetchone() == ("retained",)

        if sys.version_info >= (3, 11):
            damaged = root / "damaged.db"
            contents = b"fixture data instead of a database" * 100
            damaged.write_bytes(contents)
            subprocess.run([sys.executable, module, root], check=True, timeout=40)
            copies = list(root.glob("damaged.db.malformed-*"))
            assert len(copies) == 1 and copies[0].read_bytes() == contents
        """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [ProcessInfo.processInfo.environment["DATABASE_REPAIR_PYTHON"] ?? "python3", "-I", "-c", script, module.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
