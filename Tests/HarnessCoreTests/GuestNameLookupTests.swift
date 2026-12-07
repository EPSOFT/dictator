import XCTest
@testable import HarnessCore

final class GuestNameLookupTests: XCTestCase {
    private func post(_ proxy: ProxyServer, _ body: String, privileged: Bool = true) -> (head: String, json: [String: Any]) {
        let raw = "POST \(GuestNameLookup.route) HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let reply = exchange(raw, serve: { proxy.serve(fd: $0, privileged: privileged) })
        return (reply.head, (try? JSONSerialization.jsonObject(with: Data(reply.body.utf8))) as? [String: Any] ?? [:])
    }

    private func proxy(internet: Bool = true, resolve: @escaping (String) -> [String]) -> ProxyServer {
        var config = HarnessConfig.default
        config.internet = internet
        let proxy = ProxyServer(config: config, llmKey: nil, agentAPIKey: "k", journal: Journal(url: nil), usageURL: nil)
        proxy.guestNames = GuestNameLookup(resolve: resolve)
        return proxy
    }

    func testOnlyPublicHostNamesAreLookedUpOnTheMac() {
        XCTAssertEqual(GuestNameLookup.acceptable("PyPI.org."), "pypi.org")
        XCTAssertEqual(GuestNameLookup.acceptable("files.pythonhosted.org"), "files.pythonhosted.org")
        XCTAssertEqual(GuestNameLookup.acceptable("_dmarc.example.com"), "_dmarc.example.com")
        for name in ["router", "printer.local", "localhost", "db.localhost", "1.0.0.127.in-addr.arpa", "192.168.0.1", "a..b", "-bad.example", "bad-.example", "ünicode.example", "x.onion", "", String(repeating: "a", count: 64) + ".com"] {
            XCTAssertNil(GuestNameLookup.acceptable(name), name)
        }
    }

    func testTheMacNeverHandsTheVMLoopbackLinkLocalOrScopedAddresses() {
        XCTAssertEqual(GuestNameLookup.numeric(["151.101.0.223", "2a04:4e42::223", "151.101.0.223", "127.0.0.1", "0.0.0.0", "169.254.1.1", "::1", "::", "fe80::1", "fe80::1%en0", "::ffff:127.0.0.1", "300.1.1.1", "nonsense"]), ["151.101.0.223", "2a04:4e42::223"])
    }

    func testTheRelayGetsTheMacsAddressesFromAReservedPortOnly() {
        var asked: [String] = []
        let lock = NSLock()
        let proxy = proxy { name in
            lock.lock()
            asked.append(name)
            lock.unlock()
            return ["151.101.0.223", "127.0.0.1"]
        }
        let found = post(proxy, #"{"name":"PyPI.org"}"#)
        XCTAssertTrue(found.head.contains("200"), found.head)
        XCTAssertEqual(found.json["addresses"] as? [String], ["151.101.0.223"])
        XCTAssertTrue(post(proxy, #"{"name":"pypi.org"}"#, privileged: false).head.contains("403"))
        XCTAssertTrue(post(proxy, #"{"name":"router"}"#).head.contains("400"))
        XCTAssertEqual(asked, ["pypi.org"])
    }

    func testWithoutInternetTheMacResolvesNothingForTheVM() {
        var asked = false
        let proxy = proxy(internet: false) { _ in
            asked = true
            return ["151.101.0.223"]
        }
        XCTAssertTrue(post(proxy, #"{"name":"pypi.org"}"#).head.contains("403"))
        XCTAssertFalse(asked)
        proxy.resolvesGuestNames = true
        XCTAssertTrue(post(proxy, #"{"name":"pypi.org"}"#).head.contains("200"), "plugin installs boot with a network even when the agent has none")
    }

    func testASlowOrBusyMacResolverAnswersAtOnceInsteadOfPilingUp() {
        let release = DispatchSemaphore(value: 0)
        let lookup = GuestNameLookup { _ in
            release.wait()
            return ["151.101.0.223"]
        }
        let started = Date()
        XCTAssertNil(lookup.addresses(of: "pypi.org"))
        XCTAssertLessThan(Date().timeIntervalSince(started), GuestNameLookup.wait + 2)
        let group = DispatchGroup()
        for _ in 0..<(GuestNameLookup.maximumPending - 1) {
            DispatchQueue.global().async(group: group) { _ = lookup.addresses(of: "pypi.org") }
        }
        Thread.sleep(forTimeInterval: 0.3)
        let busy = Date()
        XCTAssertNil(lookup.addresses(of: "pypi.org"))
        XCTAssertLessThan(Date().timeIntervalSince(busy), 0.5, "a full queue refuses at once")
        for _ in 0..<GuestNameLookup.maximumPending {
            release.signal()
        }
        group.wait()
        XCTAssertEqual(GuestNameLookup { _ in ["151.101.0.223"] }.addresses(of: "pypi.org"), ["151.101.0.223"])
    }

    func testTheVMsResolverAsksTheRelayStubFirstAndKeepsTheNATServersAsFallback() {
        XCTAssertTrue(GuestGuardian.resolverScript.contains("set -- \(GuestNameLookup.systemResolver) \"$@\""))
        XCTAssertTrue(GuestGuardian.resolverScript.contains("if [ -f /etc/systemd/system/harness-egress.service ]"))
        XCTAssertTrue(EgressGuest.relay.contains("SYSTEM_DNS = \"\(GuestNameLookup.systemResolver)\""))
        XCTAssertFalse(EgressGuest.relay.contains("{{SYSTEM_USERS}}"))
        XCTAssertFalse(EgressGuest.relay.contains("\"hermes\", "), "the agent's lookups always go through the guarded port")
    }

    func testTheRelayAnswersFromTheMacAndFallsBackToTheNATServer() throws {
        let output = try runPython("__name__ = 'test'\n" + EgressGuest.relay + "\n" + #"""
import io

def query(name, kind, ident=b"\x12\x34", extra=b""):
    labels = b"".join(bytes([len(part)]) + part.encode() for part in name.split("."))
    return ident + b"\x01\x00" + struct.pack(">HHHH", 1, 0, 0, 1 if extra else 0) + labels + b"\x00" + struct.pack(">HH", kind, 1) + extra

def records(reply):
    count = struct.unpack(">H", reply[6:8])[0]
    pos = skip_name(reply, 12) + 4
    found = []
    for _ in range(count):
        pos = skip_name(reply, pos)
        kind, klass, ttl, size = struct.unpack(">HHIH", reply[pos:pos + 10])
        pos += 10
        found.append((kind, socket.inet_ntop(socket.AF_INET if kind == 1 else socket.AF_INET6, reply[pos:pos + size])))
        pos += size
    assert pos == len(reply), (pos, len(reply))
    return found

calls = []
mac = {"status": 200, "addresses": ["151.101.0.223", "2a04:4e42::223", "151.101.64.223"]}
def privileged(method, path, body=None, timeout=40):
    calls.append((path, json.loads(body)))
    if mac["status"] is None:
        raise OSError("vsock down")
    return mac["status"], json.dumps({"addresses": mac["addresses"]}).encode()

forwarded_packets = []
def forwarded(packet):
    forwarded_packets.append(packet)
    return b"NAT" + packet[:2]

edns = b"\x00\x00\x29\x10\x00\x00\x00\x00\x00\x00\x00"
reply = resolve(query("pypi.org", 1, extra=edns), "pypi.org")
assert reply[:2] == b"\x12\x34"
flags = struct.unpack(">H", reply[2:4])[0]
assert flags & 0x8000 and flags & 0x0100 and flags & 0x0080 and flags & 0x000F == 0, hex(flags)
assert struct.unpack(">HHHH", reply[4:12]) == (1, 2, 0, 0)
assert records(reply) == [(1, "151.101.0.223"), (1, "151.101.64.223")], records(reply)
remember("pypi.org", reply)
assert NAMES["151.101.64.223"] == "pypi.org"

six = resolve(query("pypi.org", 28), "pypi.org")
assert records(six) == [(28, "2a04:4e42::223")]

mac["addresses"] = ["151.101.0.223"]
nodata = resolve(query("pypi.org", 28), "pypi.org")
assert struct.unpack(">HHHH", nodata[4:12]) == (1, 0, 0, 0) and struct.unpack(">H", nodata[2:4])[0] & 0x000F == 0
assert not forwarded_packets

mac["addresses"] = ["10.0.0.%d" % n for n in range(40)]
assert len(records(resolve(query("pypi.org", 1), "pypi.org"))) == MAX_RECORDS

mac["addresses"] = []
assert resolve(query("missing.example", 1), "missing.example") == b"NAT\x12\x34"
mac["status"] = None
assert resolve(query("pypi.org", 1), "pypi.org") == b"NAT\x12\x34"
mac["status"] = 503
assert resolve(query("pypi.org", 1), "pypi.org") == b"NAT\x12\x34"
calls.clear()
assert resolve(query("example.com", 16), "example.com") == b"NAT\x12\x34"
assert not calls, "only address lookups go to the Mac"
assert calls == [] and len(forwarded_packets) == 4

failed = refused(query("pypi.org", 1), 2)
assert struct.unpack(">H", failed[2:4])[0] & 0x000F == 2

conf = {"/run/systemd/resolve/resolv.conf": None, "/etc/resolv.conf": "nameserver 127.0.0.153\nnameserver fd00::1\nnameserver 192.168.64.1\n"}
def open(path, *args):
    if conf.get(path) is None:
        raise FileNotFoundError(path)
    return io.StringIO(conf[path])
assert upstream_resolver() == "192.168.64.1"
conf["/etc/resolv.conf"] = "nameserver 127.0.0.153\n"
assert upstream_resolver() is None

sent = []
class Server:
    def sendto(self, data, client):
        sent.append(data)
owners = {}
socket_owner = lambda kind, address, port: owners.get(port)
mac["status"] = 200
mac["addresses"] = ["151.101.0.223"]
owners[4000] = 0
answer_system(Server(), query("pypi.org", 1), ("127.0.0.1", 4000))
assert records(sent[-1]) == [(1, "151.101.0.223")]
owners[4001] = HERMES
answer_system(Server(), query("pypi.org", 1), ("127.0.0.1", 4001))
assert struct.unpack(">H", sent[-1][2:4])[0] & 0x000F == 5, "the agent never skips the guarded port"
owners[4002] = 4242
answer_system(Server(), query("pypi.org", 1), ("127.0.0.1", 4002))
assert struct.unpack(">H", sent[-1][2:4])[0] & 0x000F == 5, "services without network access get no lookups"
answer_system(Server(), query("pypi.org", 1), ("127.0.0.1", 4003))
assert struct.unpack(">H", sent[-1][2:4])[0] & 0x000F == 5
print("mac lookups ok")
"""#)
        XCTAssertTrue(output.contains("mac lookups ok"), output)
    }

    private func runPython(_ script: String) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", script]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, output)
        return output
    }
}
