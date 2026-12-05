import Foundation

public enum CallerBridge {
    public static let directory = "/opt/harness-bridge"
    public static let scriptPath = directory + "/bridge.py"

    public static var script: String {
        return source.replacingOccurrences(of: "{{TRANSPORT}}", with: GuestGuardian.transport).replacingOccurrences(of: "{{TAINT}}", with: GuestGuardian.taint)
    }

    public static let source = #"""
#!/usr/bin/env python3
import json
import os
import socket
import subprocess
import threading
import time

{{TRANSPORT}}
{{TAINT}}

LISTEN_ADDRESS = os.environ.get("HARNESS_BRIDGE_ADDRESS", "127.0.0.1")
LISTEN_PORT = int(os.environ.get("HARNESS_BRIDGE_PORT", "8080"))
PREFIX = b"HARNESS-ORIGIN "
ANCESTOR_LIMIT = 16
SLOTS = threading.BoundedSemaphore(int(os.environ.get("HARNESS_BRIDGE_CONNECTIONS", "128")))


def log(text):
    try:
        subprocess.run(["/usr/local/bin/harness-log"], input=("bridge: " + text).encode(), timeout=2)
    except Exception:
        pass


def endpoint_forms(address, port):
    try:
        packed = socket.inet_aton(address)
    except OSError:
        return set()
    number = int.from_bytes(packed, "little")
    return {"%08X:%04X" % (number, port), "0000000000000000FFFF0000%08X:%04X" % (number, port)}


def socket_inode(address, port):
    wanted = endpoint_forms(address, port)
    for name in ("tcp", "tcp6"):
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


def holders(inode):
    target = "socket:[%s]" % inode
    found = []
    for name in os.listdir("/proc"):
        if not name.isdigit() or not is_agent(int(name)):
            continue
        folder = "/proc/%s/fd" % name
        try:
            for fd in os.listdir(folder):
                try:
                    if os.readlink(folder + "/" + fd) == target:
                        found.append(int(name))
                        break
                except OSError:
                    continue
        except OSError:
            continue
    return found


def windows_live():
    try:
        names = os.listdir(ROOT_CGROUP)
    except OSError:
        return False
    for name in names:
        if not name.startswith("w") or name.endswith("-helpers"):
            continue
        try:
            with open(os.path.join(ROOT_CGROUP, name, "cgroup.procs")) as handle:
                if handle.read().strip():
                    return True
        except OSError:
            continue
    return False


def window_of(pid):
    seen = 0
    while pid > 1 and seen < ANCESTOR_LIMIT:
        window = taint_window(pid)
        if window:
            return window
        pid = parent_of(pid)
        seen += 1
    return ""


def origin(peer):
    live = windows_live()
    inode = socket_inode(peer[0], peer[1])
    owners = holders(inode) if inode else []
    if not owners:
        return {"known": False, "window": "", "label": "", "live": live}
    windows = set(window_of(pid) for pid in owners)
    windows.discard("")
    if len(windows) > 1:
        window = AMBIGUOUS
    else:
        window = next(iter(windows), "")
    return {"known": True, "window": window, "label": label(owners[0]), "live": live}


def connect_upstream():
    connection = Privileged(10)
    connection.connect()
    connection.sock.settimeout(None)
    return connection.sock


def copy(source, target):
    try:
        while True:
            chunk = source.recv(65536)
            if not chunk:
                break
            target.sendall(chunk)
    except OSError:
        pass


def close(sock):
    for step in (lambda: sock.shutdown(socket.SHUT_RDWR), sock.close):
        try:
            step()
        except OSError:
            pass


def relay(client, upstream):
    def downstream():
        copy(upstream, client)
        close(client)
        close(upstream)

    other = threading.Thread(target=downstream, daemon=True)
    other.start()
    copy(client, upstream)
    try:
        upstream.shutdown(socket.SHUT_WR)
    except OSError:
        pass
    other.join()


def serve(client, peer):
    upstream = None
    try:
        who = origin(peer)
        upstream = connect_upstream()
        upstream.sendall(PREFIX + json.dumps(who, separators=(",", ":")).encode() + b"\n")
        relay(client, upstream)
    except Exception as error:
        log("a connection from the agent failed: %s" % error)
    finally:
        for sock in (client, upstream):
            if sock is not None:
                close(sock)


def serve_slot(client, peer):
    try:
        serve(client, peer)
    finally:
        SLOTS.release()


def main():
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind((LISTEN_ADDRESS, LISTEN_PORT))
    listener.listen(256)
    log("telling Dictator which program made each call (pid %d)" % os.getpid())
    while True:
        SLOTS.acquire()
        try:
            client, peer = listener.accept()
        except OSError as error:
            SLOTS.release()
            log("couldn't accept a connection: %s" % error)
            time.sleep(0.2)
            continue
        try:
            threading.Thread(target=serve_slot, args=(client, peer), daemon=True).start()
        except Exception as error:
            SLOTS.release()
            close(client)
            log("couldn't serve a connection: %s" % error)


if __name__ == "__main__":
    main()
"""#

    public static let dropIn = """
    [Service]
    ExecStart=
    ExecStart=/usr/bin/python3 -I -S \(scriptPath)
    """

    public static var bootScript: String {
        return """
        mkdir -p \(directory) /etc/systemd/system/harness-bridge.service.d
        chmod 700 \(directory)
        cat > \(scriptPath).new <<'HARNESS_CALLER_BRIDGE'
        \(script)
        HARNESS_CALLER_BRIDGE
        cat > /etc/systemd/system/harness-bridge.service.d/identity.conf.new <<'HARNESS_CALLER_BRIDGE_UNIT'
        \(dropIn)
        HARNESS_CALLER_BRIDGE_UNIT
        bridge_changed=0
        if ! cmp -s \(scriptPath).new \(scriptPath) || ! cmp -s /etc/systemd/system/harness-bridge.service.d/identity.conf.new /etc/systemd/system/harness-bridge.service.d/identity.conf || ! systemctl show -p ExecStart --value harness-bridge.service 2>/dev/null | grep -q "bridge.py"; then
        mv -f \(scriptPath).new \(scriptPath)
        mv -f /etc/systemd/system/harness-bridge.service.d/identity.conf.new /etc/systemd/system/harness-bridge.service.d/identity.conf
        chmod 600 \(scriptPath)
        bridge_changed=1
        else
        rm -f \(scriptPath).new /etc/systemd/system/harness-bridge.service.d/identity.conf.new
        fi
        if [ "$bridge_changed" = 1 ]; then
        systemctl daemon-reload
        systemctl --ignore-dependencies restart harness-bridge.service
        bridge_ready=0
        for attempt in $(seq 1 50); do curl -fsS --max-time 2 \(GuestScripts.guestProxyURL)/harness/ping >/dev/null 2>&1 && bridge_ready=1 && break; sleep 0.2; done
        if [ "$bridge_ready" = 1 ]; then
        echo "bridge: Dictator now learns which program made each tool call" | /usr/local/bin/harness-log
        else
        rm -f /etc/systemd/system/harness-bridge.service.d/identity.conf
        systemctl daemon-reload
        systemctl --ignore-dependencies restart harness-bridge.service
        echo "bridge: the caller bridge didn't start, so the plain bridge is back and tool calls are attributed by guessing" | /usr/local/bin/harness-log
        fi
        fi

        """
    }
}
