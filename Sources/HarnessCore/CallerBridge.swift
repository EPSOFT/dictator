import Foundation

public enum CallerBridge {
    public static let directory = "/opt/harness-bridge"
    public static let scriptPath = directory + "/bridge.py"

    public static var script: String {
        return source.replacingOccurrences(of: "{{TRANSPORT}}", with: GuestGuardian.transport).replacingOccurrences(of: "{{TAINT}}", with: GuestGuardian.taint).replacingOccurrences(of: "{{RELAY}}", with: socketRelay)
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
CONNECTIONS = max(1, int(os.environ.get("HARNESS_BRIDGE_CONNECTIONS", "128")))
RESERVED = min(8, CONNECTIONS // 2)
SLOTS = threading.BoundedSemaphore(CONNECTIONS)
AGENT_SLOTS = threading.BoundedSemaphore(CONNECTIONS - RESERVED)
AGENT_WAITERS = threading.BoundedSemaphore(512)
AGENT_WAIT_TIMEOUT = 30
FIRST_BYTE_TIMEOUT = 5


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


def socket_owner(peer, local):
    source = endpoint_forms(*peer)
    target = endpoint_forms(*local)
    for name in ("tcp", "tcp6"):
        try:
            with open("/proc/net/" + name) as handle:
                next(handle)
                for line in handle:
                    parts = line.split()
                    if len(parts) > 9 and parts[1] in source and parts[2] in target and parts[9] != "0":
                        return int(parts[7]), parts[9]
        except (OSError, StopIteration, ValueError):
            continue
    return None, None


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


def origin(peer, local):
    uid, inode = socket_owner(peer, local)
    owners = holders(inode) if uid == HERMES else []
    callers = [caller_window(pid) for pid in owners]
    windows = {window for window, _ in callers}
    windows.discard("")
    window = AMBIGUOUS if len(windows) > 1 else next(iter(windows), "")
    live = live_windows()
    who = {"known": bool(owners), "window": window, "label": label(owners[0]) if owners else "",
           "live": bool(live), "live_windows": live}
    if any(outside for _, outside in callers):
        who["outside"] = True
    return who


def connect_upstream():
    connection = Privileged(10)
    connection.connect()
    connection.sock.settimeout(None)
    return connection.sock


{{RELAY}}


def serve(client, peer, local):
    upstream = None
    try:
        client.settimeout(FIRST_BYTE_TIMEOUT)
        if not client.recv(1, socket.MSG_PEEK):
            return
        client.settimeout(None)
        who = origin(peer, local)
        upstream = connect_upstream()
        upstream.sendall(PREFIX + json.dumps(who, separators=(",", ":")).encode() + b"\n")
        relay(client, upstream)
    except socket.timeout:
        pass
    except Exception as error:
        log("a connection from the agent failed: %s" % error)
    finally:
        for sock in (client, upstream):
            if sock is not None:
                close(sock)


def is_agent_client(uid):
    return uid is None or uid == HERMES


def acquire_slot(uid, timeout=0):
    agent = is_agent_client(uid)
    deadline = time.monotonic() + timeout
    if agent and not AGENT_SLOTS.acquire(timeout=timeout):
        return False
    if SLOTS.acquire(timeout=max(0, deadline - time.monotonic())):
        return True
    if agent:
        AGENT_SLOTS.release()
    return False


def release_slot(uid):
    SLOTS.release()
    if is_agent_client(uid):
        AGENT_SLOTS.release()


def serve_slot(client, peer, local, uid):
    try:
        serve(client, peer, local)
    finally:
        release_slot(uid)


def wait_for_slot(client, peer, local, uid):
    try:
        acquired = acquire_slot(uid, timeout=AGENT_WAIT_TIMEOUT)
    finally:
        AGENT_WAITERS.release()
    if acquired:
        serve_slot(client, peer, local, uid)
    else:
        close(client)


def dispatch(client, peer, local, uid):
    ready = acquire_slot(uid)
    if not ready and not (is_agent_client(uid) and AGENT_WAITERS.acquire(blocking=False)):
        close(client)
        return
    try:
        target = serve_slot if ready else wait_for_slot
        threading.Thread(target=target, args=(client, peer, local, uid), daemon=True).start()
    except Exception as error:
        if ready:
            release_slot(uid)
        else:
            AGENT_WAITERS.release()
        close(client)
        log("couldn't serve a connection: %s" % error)


def main():
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind((LISTEN_ADDRESS, LISTEN_PORT))
    listener.listen(256)
    log("telling Dictator which program made each call (pid %d)" % os.getpid())
    while True:
        try:
            client, peer = listener.accept()
        except OSError as error:
            log("couldn't accept a connection: %s" % error)
            time.sleep(0.2)
            continue
        local = client.getsockname()
        uid, _ = socket_owner(peer, local)
        dispatch(client, peer, local, uid)


if __name__ == "__main__":
    main()
"""#

    static let socketRelay = #"""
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
