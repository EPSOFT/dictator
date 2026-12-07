import Foundation

public enum EgressGuest {
    public static let relayPort = 3129
    public static let dnsPort = 5353

    public static let rules = """
    table inet harness_egress {
        chain redirect_out {
            type nat hook output priority -100; policy accept;
            meta skuid "hermes" ip daddr != 127.0.0.0/8 meta l4proto tcp redirect to :\(relayPort)
            meta skuid "hermes" udp dport 53 redirect to :\(dnsPort)
        }
        chain filter_out {
            type filter hook output priority 0; policy accept;
            meta skuid "hermes" meta nfproto ipv6 ip6 daddr != ::1 reject
            meta skuid "hermes" ip daddr != 127.0.0.0/8 meta l4proto udp udp dport != 53 reject
            meta skuid "hermes" tcp dport 53 reject
            meta skuid "hermes" ip daddr != 127.0.0.0/8 meta l4proto icmp reject
        }
    }
    """

    public static var relay: String {
        let systemUsers = "(" + networkedSystemUsers.filter { $0 != "hermes" }.map { "\"\($0)\", " }.joined() + ")"
        return relaySource.replacingOccurrences(of: "{{TRANSPORT}}", with: GuestGuardian.transport).replacingOccurrences(of: "{{TAINT}}", with: GuestGuardian.taint).replacingOccurrences(of: "{{SYSTEM_DNS}}", with: GuestNameLookup.systemResolver).replacingOccurrences(of: "{{SYSTEM_USERS}}", with: systemUsers)
    }

    public static let relaySource = #"""
#!/usr/bin/env python3
import ipaddress
import json
import os
import socket
import struct
import subprocess
import sys
import threading
import time

{{TRANSPORT}}
{{TAINT}}

RELAY_PORT = 3129
DNS_PORT = 5353
SYSTEM_DNS = "{{SYSTEM_DNS}}"
SYSTEM_USERS = {{SYSTEM_USERS}}
LOOKUP_TYPES = {1: socket.AF_INET, 28: socket.AF_INET6}
LOOKUP_WAIT = 3.5
FORWARD_WAIT = 1.5
MAX_RECORDS = 8
SO_ORIGINAL_DST = 80
NAMES = {}
NAMES_LOCK = threading.Lock()
SOCKETS = {"at": 0.0, "map": {}}
SOCKETS_LOCK = threading.Lock()
INTERFACES = {"expires": float("-inf"), "addresses": frozenset()}
INTERFACES_LOCK = threading.Lock()


def log(text):
    try:
        subprocess.run(["/usr/local/bin/harness-log"], input=("egress: " + text).encode(), timeout=2)
    except Exception:
        pass


def hex_endpoint(address, port):
    try:
        packed = socket.inet_aton(address)
    except OSError:
        return set()
    v4 = "%08X:%04X" % (struct.unpack("<I", packed)[0], port)
    v6 = "0000000000000000FFFF0000%08X:%04X" % (struct.unpack("<I", packed)[0], port)
    return {v4, v6, "00000000:%04X" % port, "00000000000000000000000000000000:%04X" % port}


def socket_inode(kind, address, port):
    wanted = hex_endpoint(address, port)
    for name in (kind, kind + "6"):
        try:
            with open("/proc/net/" + name) as handle:
                next(handle)
                for line in handle:
                    parts = line.split()
                    if len(parts) > 9 and parts[1] in wanted and int(parts[7]) == HERMES:
                        return parts[9]
        except (OSError, StopIteration, ValueError):
            continue
    return None


def scan_sockets():
    found = {}
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        folder = "/proc/%s/fd" % name
        try:
            for fd in os.listdir(folder):
                try:
                    target = os.readlink(folder + "/" + fd)
                except OSError:
                    continue
                if target.startswith("socket:["):
                    found[target[8:-1]] = int(name)
        except OSError:
            continue
    return found


def owner_pid(inode):
    with SOCKETS_LOCK:
        now = time.monotonic()
        if inode in SOCKETS["map"] and now - SOCKETS["at"] < 1.0:
            return SOCKETS["map"][inode]
        if now - SOCKETS["at"] < 0.1:
            time.sleep(0.1 - (now - SOCKETS["at"]))
        SOCKETS["map"] = scan_sockets()
        SOCKETS["at"] = time.monotonic()
        return SOCKETS["map"].get(inode)


def process(kind, peer):
    inode = socket_inode(kind, peer[0], peer[1])
    pid = owner_pid(inode) if inode else None
    if not pid or not is_agent(pid):
        return {"known": False, "window": "", "label": "", "live": bool(live_windows())}
    window, outside = caller_window(pid)
    live = live_windows()
    return {"known": True, "window": window, "label": label(pid), "outside": outside,
            "live": bool(live), "live_windows": live, "fetch": git_fetch_only(pid)}


def decide(host, port, dns=False, who=None):
    body = json.dumps({"host": host, "port": port, "dns": dns, "process": who}).encode()
    try:
        status, data = privileged("POST", "/harness/egress", body, timeout=3 if dns else 200)
        return status == 200 and json.loads(data.decode() or "{}").get("allow") is True
    except Exception:
        return False


def is_address(text):
    try:
        socket.inet_pton(socket.AF_INET, text)
        return True
    except (OSError, ValueError):
        pass
    try:
        socket.inet_pton(socket.AF_INET6, text)
        return True
    except (OSError, ValueError):
        return False


def is_loopback(text):
    if text == "localhost" or text.endswith(".localhost") or text == "::1":
        return True
    try:
        return socket.inet_pton(socket.AF_INET, text)[0] == 127
    except (OSError, ValueError):
        return False


def kind(data):
    if data[:1] == b"\x16":
        return "tls"
    head = data.split(b"\r\n", 1)[0]
    parts = head.split(b" ")
    if len(parts) == 3 and parts[0].isalpha() and parts[0].isupper() and parts[2].startswith(b"HTTP/1."):
        return "http"
    return "other"


def complete(data):
    if data[:1] == b"\x16":
        return len(data) >= 5 and len(data) >= 5 + struct.unpack(">H", data[3:5])[0]
    return b"\r\n\r\n" in data


def peek(client, limit=16389, wait=3.0):
    deadline = time.time() + wait
    data = b""
    client.settimeout(0.3)
    try:
        while len(data) < limit and time.time() < deadline:
            try:
                data = client.recv(limit, socket.MSG_PEEK)
            except socket.timeout:
                continue
            if not data or complete(data) or (kind(data) == "other" and len(data) >= 16):
                break
            time.sleep(0.02)
    except OSError:
        pass
    client.settimeout(None)
    return data


def destination(first, address):
    sort = kind(first)
    if sort == "other":
        return (None, None) if is_loopback(address) else (address, address)
    named = server_name(first) if sort == "tls" else http_host(first)
    if not named or is_loopback(named):
        return None, None
    if is_address(named):
        return (named, address) if named == address else (None, None)
    return named, named


def server_name(data):
    try:
        if len(data) < 6 or data[0] != 0x16 or data[5] != 0x01:
            return None
        pos = 9 + 2 + 32
        pos += 1 + data[pos]
        pos += 2 + struct.unpack(">H", data[pos:pos + 2])[0]
        pos += 1 + data[pos]
        end = pos + 2 + struct.unpack(">H", data[pos:pos + 2])[0]
        pos += 2
        while pos + 4 <= end and pos + 4 <= len(data):
            kind, size = struct.unpack(">HH", data[pos:pos + 4])
            pos += 4
            if kind == 0 and size >= 5 and data[pos + 2] == 0:
                length = struct.unpack(">H", data[pos + 3:pos + 5])[0]
                return data[pos + 5:pos + 5 + length].decode("ascii", "ignore").lower() or None
            pos += size
    except Exception:
        return None
    return None


def http_host(data):
    try:
        head = data.split(b"\r\n\r\n", 1)[0].decode("latin-1")
        for line in head.split("\r\n")[1:]:
            if line.lower().startswith("host:"):
                return line[5:].strip().rsplit(":", 1)[0].strip("[]").lower() or None
    except Exception:
        return None
    return None


def copy(source, target):
    try:
        while True:
            chunk = source.recv(65536)
            if not chunk:
                break
            target.sendall(chunk)
    except OSError:
        pass
    for sock, how in ((target, socket.SHUT_WR), (source, socket.SHUT_RD)):
        try:
            sock.shutdown(how)
        except OSError:
            pass


def ipv4_local_addresses(lines):
    address = None
    for line in lines:
        fields = line.split()
        if len(fields) == 2 and fields[0] == "|--":
            address = fields[1]
        elif fields == ["/32", "host", "LOCAL"] and address is not None:
            try:
                yield ipaddress.IPv4Address(address)
            except ValueError:
                pass
        else:
            address = None


def ipv6_local_addresses(lines):
    for line in lines:
        fields = line.split()
        if len(fields) == 6 and len(fields[0]) == 32:
            try:
                yield numeric_address(str(ipaddress.IPv6Address(int(fields[0], 16))))
            except ValueError:
                pass


def interface_addresses():
    with INTERFACES_LOCK:
        now = time.monotonic()
        if now >= INTERFACES["expires"]:
            addresses = set()
            for path, parse in (("/proc/net/fib_trie", ipv4_local_addresses), ("/proc/net/if_inet6", ipv6_local_addresses)):
                try:
                    with open(path) as handle:
                        addresses.update(parse(handle))
                except (OSError, UnicodeError):
                    continue
            INTERFACES.update(expires=now + 3, addresses=frozenset(addresses))
        return INTERFACES["addresses"]


def numeric_address(text):
    address = ipaddress.ip_address(text.split("%", 1)[0])
    return address.ipv4_mapped if address.version == 6 and address.ipv4_mapped is not None else address


def inside(text, local):
    try:
        address = numeric_address(text)
    except ValueError:
        return True
    return address.is_loopback or address.is_unspecified or address in local


def dial(host, port):
    found = socket.getaddrinfo(host, port, 0, socket.SOCK_STREAM, socket.IPPROTO_TCP)
    local = interface_addresses()
    if not found or any(inside(entry[4][0], local) for entry in found):
        return None
    failure = None
    for family, sort, protocol, _, address in found:
        sock = socket.socket(family, sort, protocol)
        sock.settimeout(20)
        try:
            sock.connect(address)
            return sock
        except OSError as error:
            failure = error
            sock.close()
    raise failure


def serve(client, peer):
    upstream = None
    try:
        who = process("tcp", peer)
        raw = client.getsockopt(socket.SOL_IP, SO_ORIGINAL_DST, 16)
        port = struct.unpack(">H", raw[2:4])[0]
        address = socket.inet_ntoa(raw[4:8])
        first = peek(client)
        name, target = destination(first, address)
        if not name or not target:
            log("blocked a connection to %s:%d whose name doesn't match its address" % (address, port))
            return
        if not decide(name, port, who=who):
            log("blocked %s:%d" % (name, port))
            return
        upstream = dial(target, port)
        if upstream is None:
            log("blocked %s:%d because it leads back into the VM" % (name, port))
            return
        upstream.settimeout(None)
        other = threading.Thread(target=copy, args=(upstream, client), daemon=True)
        other.start()
        copy(client, upstream)
        other.join()
    except Exception as error:
        log("relay error: %s" % error)
    finally:
        for sock in (client, upstream):
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass


def relay():
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(("127.0.0.1", RELAY_PORT))
    listener.listen(256)
    while True:
        client, peer = listener.accept()
        threading.Thread(target=serve, args=(client, peer), daemon=True).start()


def skip_name(packet, pos):
    while pos < len(packet):
        length = packet[pos]
        if length == 0:
            return pos + 1
        if length & 0xC0 == 0xC0:
            return pos + 2
        pos += 1 + length
    return pos


def question(packet):
    labels = []
    pos = 12
    while pos < len(packet) and packet[pos] != 0:
        length = packet[pos]
        if length & 0xC0 or pos + 1 + length > len(packet):
            return None, pos
        label = packet[pos + 1:pos + 1 + length]
        if any(byte >= 0x80 for byte in label):
            return None, pos
        labels.append(label.decode("ascii"))
        pos += 1 + length
    if pos >= len(packet):
        return None, pos
    return ".".join(labels).lower(), pos + 5


def acceptable(packet):
    if len(packet) < 17 or struct.unpack(">H", packet[4:6])[0] != 1:
        return None
    name, end = question(packet)
    return name if name and end <= len(packet) else None


def refuse(packet):
    flags = struct.unpack(">H", packet[2:4])[0]
    return packet[:2] + struct.pack(">H", (flags | 0x8000) & 0xFFF0 | 5) + b"\x00\x00" * 4


def remember(name, answer):
    try:
        count = struct.unpack(">H", answer[6:8])[0]
        pos = skip_name(answer, 12) + 4
        for _ in range(count):
            pos = skip_name(answer, pos)
            kind, _, _, size = struct.unpack(">HHIH", answer[pos:pos + 10])
            pos += 10
            if kind == 1 and size == 4:
                with NAMES_LOCK:
                    NAMES[socket.inet_ntoa(answer[pos:pos + 4])] = name
                    if len(NAMES) > 20000:
                        NAMES.clear()
            pos += size
    except Exception:
        pass


def refused(packet, code=5):
    flags = struct.unpack(">H", packet[2:4])[0]
    return packet[:2] + struct.pack(">H", (flags | 0x8000) & 0xFFF0 | code) + packet[4:6] + b"\x00\x00\x00\x00\x00\x00" + packet[12:question(packet)[1]]


def upstream_resolver():
    for path in ("/run/systemd/resolve/resolv.conf", "/etc/resolv.conf"):
        try:
            for line in open(path):
                parts = line.split()
                if len(parts) >= 2 and parts[0] == "nameserver" and ":" not in parts[1] and not parts[1].startswith("127."):
                    return parts[1]
        except OSError:
            continue
    return None


def query_type(packet):
    name, end = question(packet)
    if not name or end > len(packet):
        return None
    kind, klass = struct.unpack(">HH", packet[end - 4:end])
    return kind if klass == 1 else None


def mac_addresses(name):
    try:
        status, data = privileged("POST", "/harness/resolve", json.dumps({"name": name}).encode(), timeout=LOOKUP_WAIT)
        if status != 200:
            return None
        found = json.loads(data.decode() or "{}").get("addresses")
    except Exception:
        return None
    if not isinstance(found, list):
        return None
    return [entry for entry in found if isinstance(entry, str)]


def synthesized(packet, kind, addresses):
    records = []
    for text in addresses:
        try:
            records.append(socket.inet_pton(LOOKUP_TYPES[kind], text))
        except (OSError, ValueError):
            continue
    records = records[:MAX_RECORDS]
    flags = struct.unpack(">H", packet[2:4])[0]
    header = packet[:2] + struct.pack(">HHHHH", 0x8000 | (flags & 0x7900) | 0x0080, 1, len(records), 0, 0)
    body = b"".join(b"\xc0\x0c" + struct.pack(">HHIH", kind, 1, 60, len(rdata)) + rdata for rdata in records)
    return header + packet[12:question(packet)[1]] + body


def forwarded(packet):
    upstream = upstream_resolver()
    if not upstream:
        return None
    forward = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    forward.settimeout(FORWARD_WAIT)
    try:
        forward.sendto(packet, (upstream, 53))
        reply, _ = forward.recvfrom(65535)
        return reply
    except OSError:
        return None
    finally:
        forward.close()


def resolve(packet, name):
    kind = query_type(packet)
    if kind in LOOKUP_TYPES:
        found = mac_addresses(name)
        if found:
            return synthesized(packet, kind, found)
    return forwarded(packet)


def answer(server, packet, client):
    name = acceptable(packet)
    if not name:
        server.sendto(refuse(packet), client)
        return
    if not decide(name, 53, dns=True, who=process("udp", client)):
        server.sendto(refused(packet), client)
        return
    reply = resolve(packet, name)
    if reply is None:
        server.sendto(refused(packet, 2), client)
        return
    remember(name, reply)
    server.sendto(reply, client)


def socket_owner(kind, address, port):
    wanted = hex_endpoint(address, port)
    for name in (kind, kind + "6"):
        try:
            with open("/proc/net/" + name) as handle:
                next(handle)
                for line in handle:
                    parts = line.split()
                    if len(parts) > 9 and parts[1] in wanted:
                        return int(parts[7])
        except (OSError, StopIteration, ValueError):
            continue
    return None


def system_uids():
    found = {0}
    try:
        import pwd
        for user in SYSTEM_USERS:
            try:
                found.add(pwd.getpwnam(user).pw_uid)
            except KeyError:
                continue
    except ImportError:
        pass
    found.discard(HERMES)
    return found


def answer_system(server, packet, client):
    owner = socket_owner("udp", client[0], client[1])
    if owner is None or owner == HERMES or owner not in system_uids():
        server.sendto(refuse(packet), client)
        return
    name = acceptable(packet)
    reply = resolve(packet, name) if name else forwarded(packet)
    if reply is None:
        reply = refused(packet, 2) if name else refuse(packet)
    server.sendto(reply, client)


def serve_dns(address, port, handler):
    server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    server.bind((address, port))
    while True:
        packet, client = server.recvfrom(65535)
        if len(packet) > 12:
            threading.Thread(target=handler, args=(server, packet, client), daemon=True).start()


def dns():
    serve_dns("127.0.0.1", DNS_PORT, answer)


def system_dns():
    try:
        serve_dns(SYSTEM_DNS, 53, answer_system)
    except OSError as error:
        log("the VM's own name lookups use the NAT network's DNS: %s" % error)


if __name__ == "__main__":
    threading.Thread(target=dns, daemon=True).start()
    threading.Thread(target=system_dns, daemon=True).start()
    log("guarding the agent's connections")
    relay()
"""#

    public static let unit = """
    [Unit]
    Description=Dictator egress guard for the agent's connections
    After=network.target harness-bridge.service
    Before=hermes-gateway.service

    [Service]
    ExecStart=/usr/bin/python3 /opt/harness-egress/egress.py
    Restart=always
    RestartSec=1

    [Install]
    WantedBy=multi-user.target
    """

    public static var bootScript: String {
        return """
        mkdir -p /opt/harness-egress
        cat > /opt/harness-egress/egress.py.new <<'HARNESS_EGRESS_RELAY'
        \(relay)
        HARNESS_EGRESS_RELAY
        cat > /etc/systemd/system/harness-egress.service <<'HARNESS_EGRESS_UNIT'
        \(unit)
        HARNESS_EGRESS_UNIT
        cat > /opt/harness-egress/rules.nft <<'HARNESS_EGRESS_RULES'
        \(rules)
        HARNESS_EGRESS_RULES
        changed=0
        if ! cmp -s /opt/harness-egress/egress.py.new /opt/harness-egress/egress.py; then
        mv /opt/harness-egress/egress.py.new /opt/harness-egress/egress.py
        changed=1
        else
        rm -f /opt/harness-egress/egress.py.new
        fi
        if ! command -v nft >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nftables >/var/log/harness-egress-apt.log 2>&1 || true
        fi
        systemctl daemon-reload
        systemctl enable harness-egress.service >/dev/null 2>&1 || true
        if [ "$changed" = 1 ]; then systemctl restart harness-egress.service; else systemctl start harness-egress.service; fi
        for attempt in $(seq 1 20); do ss -ltn 2>/dev/null | grep -q ':\(relayPort) ' && break; sleep 0.2; done
        if command -v nft >/dev/null 2>&1; then
        nft delete table inet harness_egress >/dev/null 2>&1 || true
        if nft -f /opt/harness-egress/rules.nft; then
        if ss -ltn 2>/dev/null | grep -q ':\(relayPort) '; then
        echo "egress: the agent's connections go through Dictator's guard" | /usr/local/bin/harness-log
        else
        echo "egress: the relay isn't listening, so the agent's connections are refused until it is" | /usr/local/bin/harness-log
        fi
        else
        iptables -I OUTPUT -m owner --uid-owner hermes ! -d 127.0.0.0/8 -j REJECT >/dev/null 2>&1 || systemctl stop hermes-gateway.service || true
        echo "egress: the firewall rules didn't load, so the agent's connections are blocked" | /usr/local/bin/harness-log
        fi
        else
        iptables -I OUTPUT -m owner --uid-owner hermes ! -d 127.0.0.0/8 -j REJECT >/dev/null 2>&1 || systemctl stop hermes-gateway.service || true
        echo "egress: nftables isn't available, so the agent's connections are blocked" | /usr/local/bin/harness-log
        fi

        """
    }
}
