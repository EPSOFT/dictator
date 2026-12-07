import Foundation

public enum GuestGuardian {
    public static let reservedPortLimit: UInt32 = 1023
    public static let modes: Set<String> = ["snapshot", "restore", "window", "clean", "live", "sweep", "thaw", "kill", "block_gateway", "unblock_gateway"]
    public static let controlModes: Set<String> = ["window", "clean", "live", "sweep", "thaw", "kill", "block_gateway", "unblock_gateway"]
    public static let blockedMarker = "/var/lib/harness-guardian/gateway-blocked"
    public static let gatewayStaysOff = "guardian: the gateway stays off"

    public static func jobParams(mode: String, input: Data?) -> [String: Any] {
        guard let input else {
            return [:]
        }
        if controlModes.contains(mode) {
            return ((try? JSONSerialization.jsonObject(with: input)) as? [String: Any]) ?? [:]
        }
        return ["input": input.base64EncodedString()]
    }

    public static let transport = #"""
import http.client
import socket

VSOCK_HOST = 2
VSOCK_PORT = 8080


class Privileged(http.client.HTTPConnection):
    def __init__(self, timeout):
        super().__init__("dictator", timeout=timeout)

    def connect(self):
        sock = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
        for port in range(1023, 511, -1):
            try:
                sock.bind((socket.VMADDR_CID_ANY, port))
                break
            except OSError:
                continue
        else:
            sock.close()
            raise OSError("no reserved vsock port is free")
        sock.settimeout(self.timeout)
        sock.connect((VSOCK_HOST, VSOCK_PORT))
        self.sock = sock


def privileged(method, path, body=None, timeout=40):
    connection = Privileged(timeout)
    try:
        headers = {"Content-Type": "application/json"} if body is not None else {}
        connection.request(method, path, body=body, headers=headers)
        response = connection.getresponse()
        return response.status, response.read()
    finally:
        connection.close()
"""#

    public static let taint = #"""
import os
import subprocess
import threading
import time

ROOT_CGROUP = os.environ.get("HARNESS_TAINT_CGROUP", "/sys/fs/cgroup/harness-taint")
RUNTIME_DIR = os.environ.get("HARNESS_GUARDIAN_RUNTIME", "/run/harness-guardian")
OPEN_WINDOWS = os.path.join(RUNTIME_DIR, "open-windows")
WINDOWED_DIR = os.path.join(RUNTIME_DIR, "windowed")
HELPERS_DIR = os.path.join(RUNTIME_DIR, "legit-helpers")
AMBIGUOUS = "ambiguous"
PENDING = object()
GATEWAY_GROUP = "/system.slice/hermes-gateway.service"
WIDGET_GROUP = "/system.slice/harness-widgets.service"
GATEWAY = {"pid": 0, "at": float("-inf")}
WIDGET = {"pid": 0, "at": float("-inf")}
MAIN_PID_LOCK = threading.Lock()
MCP_SCRIPT = "\#(GuestAgentAccess.mcpPath)"
MCP_SHIM = "\#(GuestAgentAccess.protectionLibrary)"
HANDLER_WRAPPER = "\#(GuestAgentAccess.handlerPath)"
PYTHON_STARTUP = {b"PYTHONSTARTUP", b"PYTHONPATH", b"PYTHONHOME", b"PYTHONINSPECT",
                  b"PYTHONUSERBASE", b"PYTHONPLATLIBDIR", b"PYTHONPYCACHEPREFIX"}
SYSTEM_LIBRARY_DIRS = ("/lib/", "/lib64/", "/usr/lib/", "/usr/lib64/")


def agent_uid():
    try:
        import pwd
        return pwd.getpwnam(os.environ.get("HARNESS_AGENT_USER", "hermes")).pw_uid
    except (ImportError, KeyError):
        return -1


HERMES = agent_uid()


def uids(pid):
    try:
        with open("/proc/%d/status" % pid) as handle:
            for line in handle:
                if line.startswith("Uid:"):
                    return set(int(value) for value in line.split()[1:5])
    except (OSError, ValueError):
        return None
    return None


def is_agent(pid):
    found = uids(pid)
    return found is not None and HERMES in found


def process_cgroup(pid):
    try:
        with open("/proc/%d/cgroup" % pid) as handle:
            for line in handle:
                if line.startswith("0::"):
                    return line.strip().split(":", 2)[-1]
    except OSError:
        pass
    return ""


def taint_window(pid):
    return cgroup_window(process_cgroup(pid))


def cgroup_window(path):
    if path.startswith("/harness-taint/"):
        return window_name(path.split("/")[2])
    return None


def window_name(group):
    if group == AMBIGUOUS:
        return AMBIGUOUS
    name = group.removesuffix("-helpers")
    if name.startswith("w") and name[1:].isascii() and name[1:].isalnum():
        return name[1:]
    return None


def window_groups():
    try:
        return [group for group in os.listdir(ROOT_CGROUP) if window_name(group)]
    except OSError:
        return []


def published_open_windows():
    try:
        with open(OPEN_WINDOWS) as handle:
            return handle.read().split()
    except FileNotFoundError:
        return []
    except OSError:
        return [AMBIGUOUS]


def live_group(group):
    try:
        with open(os.path.join(ROOT_CGROUP, group, "cgroup.procs")) as handle:
            return bool(handle.readline().strip())
    except FileNotFoundError:
        return False
    except OSError:
        return None


def live_windows():
    live = set()
    for group in window_groups():
        if group == AMBIGUOUS or group.endswith("-helpers"):
            continue
        active = live_group(group)
        if active is None:
            return [AMBIGUOUS]
        if active:
            live.add(window_name(group))
            if len(live) > 64:
                return [AMBIGUOUS]
    if (live or published_open_windows()) and live_group(AMBIGUOUS) is not False:
        live.add(AMBIGUOUS)
    return sorted(live)


def in_service_group(path, unit):
    return path == unit or path.startswith(unit + "/")


def in_gateway_cgroup(pid):
    return in_service_group(process_cgroup(pid), GATEWAY_GROUP)


def comm(pid):
    try:
        with open("/proc/%d/comm" % pid) as handle:
            return handle.read().strip()
    except OSError:
        return ""


def argv_of(pid):
    try:
        with open("/proc/%d/cmdline" % pid, "rb") as handle:
            return [part.decode(errors="replace") for part in handle.read().split(b"\0") if part]
    except OSError:
        return []


def exe_of(pid):
    try:
        return os.readlink("/proc/%d/exe" % pid)
    except OSError:
        return ""


def process_stat(pid):
    try:
        with open("/proc/%d/stat" % pid) as handle:
            fields = handle.read().rsplit(")", 1)[1].split()
        return int(fields[1]), int(fields[19])
    except (OSError, ValueError, IndexError):
        return 0, None


def parent_of(pid):
    return process_stat(pid)[0]


def windowed(pid):
    try:
        with open(os.path.join(WINDOWED_DIR, str(pid))) as handle:
            return int(handle.read()) == process_stat(pid)[1]
    except FileNotFoundError:
        return False
    except (OSError, ValueError):
        return True


def helper_role(pid):
    try:
        with open(os.path.join(HELPERS_DIR, str(pid))) as handle:
            start, role = handle.read().split()
        return role if int(start) == process_stat(pid)[1] else None
    except (OSError, ValueError):
        return None


def service_pid(unit, cache, refresh=True):
    with MAIN_PID_LOCK:
        now = time.monotonic()
        pid = cache["pid"]
        start = cache.get("start")
        current = start is not None and process_stat(pid)[1] == start
        if (refresh or not current) and now - cache["at"] > 1:
            try:
                done = subprocess.run(["systemctl", "show", "-p", "MainPID", "--value", "--", unit], capture_output=True, timeout=0.2, check=True)
                pid = int(done.stdout.strip() or 0)
                cache["pid"] = pid
                cache["start"] = process_stat(pid)[1] if pid > 1 else None
            except (OSError, ValueError, subprocess.SubprocessError):
                cache["pid"] = 0
                cache["start"] = None
            cache["at"] = now
            return cache["pid"] if cache["start"] is not None else 0
        return pid if current else 0


def gateway_pid(refresh=True):
    if not refresh:
        cached = GATEWAY.copy()
        pid = cached["pid"]
        start = cached.get("start")
        if start is not None and process_stat(pid)[1] == start:
            return pid
    return service_pid("hermes-gateway.service", GATEWAY, refresh)


def widget_pid():
    return service_pid("harness-widgets.service", WIDGET)


def pipe_ids(pid, descriptors):
    pipes = set()
    for fd in descriptors:
        try:
            target = os.readlink("/proc/%d/fd/%s" % (pid, fd))
        except OSError:
            continue
        if target.startswith("pipe:["):
            pipes.add(target)
    return pipes


def protected_fds(pid):
    try:
        return os.stat("/proc/%d/fd" % pid).st_uid == 0
    except OSError:
        return False


def trusted_mcp_image(pid, executable):
    if not protected_fds(pid):
        return False
    try:
        with open("/proc/%d/environ" % pid, "rb") as handle:
            for entry in handle.read().split(b"\0"):
                name, _, value = entry.partition(b"=")
                if name in PYTHON_STARTUP or (name.startswith(b"LD_") and (name != b"LD_PRELOAD" or value != os.fsencode(MCP_SHIM))):
                    return False
        with open("/proc/%d/maps" % pid) as handle:
            for line in handle:
                parts = line.split(maxsplit=5)
                if len(parts) < 5:
                    return False
                path = parts[5].strip() if len(parts) == 6 else ""
                if "x" not in parts[1] and ".so" not in os.path.basename(path):
                    continue
                if path in ("[vdso]", "[vsyscall]", "[vectors]", executable, MCP_SHIM):
                    continue
                if not path.startswith("/") or path.endswith(" (deleted)") or not os.path.realpath(path).startswith(SYSTEM_LIBRARY_DIRS):
                    return False
    except (OSError, UnicodeError):
        return False
    return True


def mcp_command(args):
    return args[:3] == ["/usr/bin/python3", "-I", MCP_SCRIPT]


def watchdog_command(pid, gateway, args=None):
    watchdog = (argv_of(pid) if args is None else args)[1:]
    if watchdog[:2] == ["-m", "tools.mcp_stdio_watchdog"]:
        watchdog = watchdog[2:]
    elif (watchdog and os.path.basename(watchdog[0]) == "mcp_stdio_watchdog.py"
          and os.path.realpath(watchdog[0]) == os.path.realpath("/home/hermes/.hermes/hermes-agent/tools/mcp_stdio_watchdog.py")):
        watchdog = watchdog[1:]
    else:
        return []
    if parent_of(pid) != gateway:
        return []
    try:
        command = watchdog.index("--")
        args = watchdog[command + 1:]
        return args if watchdog[:2] == ["--ppid", str(gateway)] and mcp_command(args) else []
    except ValueError:
        return []


def protected_gateway(pid):
    return pid > 1 and in_gateway_cgroup(pid) and parent_of(pid) == 1 and protected_fds(pid) and not windowed(pid)


def gateway_stdio(pid, gateway):
    pipes = pipe_ids(pid, (0, 1))
    if len(pipes) != 2:
        return False
    try:
        return pipes <= pipe_ids(gateway, os.listdir("/proc/%d/fd" % gateway))
    except OSError:
        return False


def gateway_watchdog(pid, gateway):
    return (pid > 1 and helper_role(pid) == "watchdog" and in_gateway_cgroup(pid) and not windowed(pid)
            and bool(watchdog_command(pid, gateway)) and exe_of(pid) == exe_of(gateway)
            and protected_fds(pid) and gateway_stdio(pid, gateway))


def gateway_mcp_parent(pid, gateway):
    if helper_role(pid) != "mcp" or not in_gateway_cgroup(pid) or windowed(pid):
        return None
    args = argv_of(pid)
    python = os.path.realpath("/usr/bin/python3")
    if not mcp_command(args) or exe_of(pid) != python:
        return None
    parent = parent_of(pid)
    if parent != gateway and (not gateway_watchdog(parent, gateway) or watchdog_command(parent, gateway) != args
                              or pipe_ids(parent, (0, 1)) != pipe_ids(pid, (0, 1))):
        return None
    if not gateway_stdio(pid, gateway) or not trusted_mcp_image(pid, python):
        return None
    return parent if parent_of(pid) == parent else None


def legit_gateway_helper(pid, gateway):
    role = helper_role(pid)
    if not role or not protected_gateway(gateway):
        return False
    if role == "watchdog":
        return gateway_watchdog(pid, gateway)
    return role == "mcp" and gateway_mcp_parent(pid, gateway) is not None


def inherited_window(pid):
    for _ in range(16):
        if pid <= 1:
            break
        window = taint_window(pid)
        if window:
            return window
        if windowed(pid):
            return PENDING
        pid = parent_of(pid)
    return None


def widget_handler_or_orphan(pid, main):
    if main <= 1:
        return True
    for _ in range(64):
        if pid == main:
            return False
        if pid <= 1 or argv_of(pid)[:4] == ["/usr/bin/python3", "-I", "-S", HANDLER_WRAPPER]:
            return True
        pid = parent_of(pid)
    return True


def window_of(pid, group=None):
    deadline = time.monotonic() + 0.3
    window = inherited_window(pid)
    if window and window is not PENDING:
        return window
    pending = window is PENDING
    if group is None:
        group = process_cgroup(pid)
    if not pending:
        if not group:
            return AMBIGUOUS
        opened = published_open_windows()
        if in_service_group(group, WIDGET_GROUP):
            main = widget_pid()
            if widget_handler_or_orphan(pid, main):
                return AMBIGUOUS
            return AMBIGUOUS if opened and pid != main else ""
        if not in_service_group(group, GATEWAY_GROUP):
            return AMBIGUOUS if opened else ""
        if not opened:
            return ""
        gateway = gateway_pid(refresh=False)
        if (pid == gateway and protected_gateway(pid)) or legit_gateway_helper(pid, gateway):
            return ""
    while time.monotonic() < deadline:
        time.sleep(0.02)
        window = inherited_window(pid)
        if window and window is not PENDING:
            return window
        pending = pending or window is PENDING
        if not pending:
            if not published_open_windows():
                return ""
            if in_service_group(group, GATEWAY_GROUP) and helper_role(pid) and legit_gateway_helper(pid, gateway_pid(refresh=False)):
                return ""
    return AMBIGUOUS


def caller_window(pid):
    group = process_cgroup(pid)
    window = window_of(pid, group)
    outside = (bool(group) and not in_service_group(group, GATEWAY_GROUP)
               and (not in_service_group(group, WIDGET_GROUP) or pid != widget_pid()))
    return window, outside


GIT_READS = ("fetch", "clone", "pull", "ls-remote")
GIT_HELPERS = ("/usr/lib/git-core/git-remote-https", "/usr/lib/git-core/git-remote-http")
GIT_BINARIES = ("/usr/bin/git", "/usr/lib/git-core/git")
GIT_FLAGS = ("-p", "-P", "--paginate", "--no-pager", "--bare", "--no-replace-objects", "--no-lazy-fetch", "--no-optional-locks", "--no-advice", "--literal-pathspecs", "--glob-pathspecs", "--noglob-pathspecs", "--icase-pathspecs")


def git_subcommand(argv):
    index = 1
    while index < len(argv):
        part = argv[index]
        if part in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--config-env") and index + 1 < len(argv):
            index += 2
            continue
        if part in GIT_FLAGS or (part.startswith("--") and "=" in part):
            index += 1
            continue
        if part.startswith("-"):
            return ""
        return part
    return ""


def git_fetch_only(pid):
    if exe_of(pid) not in GIT_HELPERS:
        return False
    parent = parent_of(pid)
    if not parent or exe_of(parent) not in GIT_BINARIES:
        return False
    return git_subcommand(argv_of(parent)) in GIT_READS


def label(pid):
    parts = argv_of(pid)
    name = comm(pid) or "?"
    if parts:
        name = os.path.basename(parts[0]) or name
        rest = [part for part in parts[1:] if not part.startswith("-")]
        if rest:
            name += " " + os.path.basename(rest[0].split()[0] if rest[0].split() else rest[0])
    return "".join(character if character.isprintable() else "?" for character in name)[:80]
"""#

    public static let service = #"""
#!/usr/bin/env python3
import base64
import json
import os
import signal
import socket
import struct
import subprocess
import threading
import time

{{TRANSPORT}}
{{TAINT}}

STATE_DIR = os.environ.get("HARNESS_GUARDIAN_STATE", "/var/lib/harness-guardian")
SCRIPT = os.environ.get("HARNESS_GUARDIAN_SCRIPT", "/opt/harness-guardian/integrity.py")
HOME_DIR = os.environ.get("HARNESS_HOME", "/home/hermes")
STORE = os.path.join(STATE_DIR, "objects")
STATE = os.path.join(RUNTIME_DIR, "windows.json")
BLOCKED = os.path.join(STATE_DIR, "gateway-blocked")
MODES = ("snapshot", "restore", "window", "clean", "live", "sweep", "thaw", "kill", "block_gateway", "unblock_gateway")
WINDOWS = {}
CLEAN = {"count": 0}
LOCK = threading.Lock()
MOVES_LOCK = threading.Lock()
CONNECTOR_READY = threading.Event()
MANAGERS = ("/usr/lib/systemd/systemd", "/lib/systemd/systemd")
PENDING_FORKS = {}


def log(text):
    try:
        subprocess.run(["/usr/local/bin/harness-log"], input=("guardian: " + text).encode(), timeout=2)
    except Exception:
        pass


def boottime():
    clock = getattr(time, "CLOCK_BOOTTIME", None)
    return time.clock_gettime(clock) if clock is not None else time.monotonic()


def save():
    write_private(STATE, json.dumps(WINDOWS))


def load_windows():
    try:
        with open(STATE) as handle:
            WINDOWS.update(json.load(handle))
    except (OSError, ValueError):
        pass
    publish_open_windows()


def write_private(path, text):
    pending = path + ".new"
    with os.fdopen(os.open(pending, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as handle:
        handle.write(text)
    os.replace(pending, path)


def open_windows_locked():
    opened = (key for key, value in WINDOWS.items() if value.get("close") is None)
    return sorted(opened, key=lambda key: WINDOWS[key]["open"])


def publish_open_windows():
    write_private(OPEN_WINDOWS, "".join(window + "\n" for window in open_windows_locked()))


def cgroup(window, suffix=""):
    if window == AMBIGUOUS:
        return os.path.join(ROOT_CGROUP, AMBIGUOUS)
    return os.path.join(ROOT_CGROUP, "w" + window + suffix)


FIRST_MOVES = set()


def log_first_move(pid, window, how):
    log("window %s: first program moved in (%s, pid %d, by %s)" % (window, label(pid), pid, how))


def move(pid, window, how="fork", suffix=""):
    with MOVES_LOCK:
        start = process_stat(pid)[1]
        if start is None:
            return False
        try:
            os.makedirs(cgroup(window, suffix), exist_ok=True)
            if process_stat(pid)[1] != start:
                return False
            with open(os.path.join(cgroup(window, suffix), "cgroup.procs"), "w") as handle:
                handle.write(str(pid))
            write_private(os.path.join(WINDOWED_DIR, str(pid)), str(start))
        except OSError:
            return False
        first = window not in FIRST_MOVES
        FIRST_MOVES.add(window)
    if first:
        threading.Thread(target=log_first_move, args=(pid, window, how), daemon=True).start()
    return True


def open_windows():
    with LOCK:
        return open_windows_locked()


def start_of(pid):
    ticks = process_stat(pid)[1]
    return ticks / os.sysconf("SC_CLK_TCK") if ticks is not None else None


def window_for_start(start):
    with LOCK:
        for key, value in sorted(WINDOWS.items(), key=lambda item: -item[1]["open"]):
            if value["open"] - 0.5 <= start and (value.get("close") is None or start <= value["close"]):
                return key
    return None


def is_manager(pid):
    return exe_of(pid) in MANAGERS and "--user" in argv_of(pid)


def target_for(window):
    with LOCK:
        clean = CLEAN["count"]
    return window if clean == 0 else AMBIGUOUS


def live_members():
    live = 0
    try:
        names = os.listdir(ROOT_CGROUP)
    except OSError:
        names = []
    for name in names:
        if not name.startswith("w") or name.endswith("-helpers"):
            continue
        try:
            with open(os.path.join(ROOT_CGROUP, name, "cgroup.procs")) as handle:
                live += sum(1 for line in handle if line.strip())
        except OSError:
            continue
    return live


def first_exec_role(pid, parent, gateway):
    args = argv_of(pid)
    if mcp_command(args) and exe_of(pid) == os.path.realpath("/usr/bin/python3"):
        return "mcp"
    if parent == gateway and watchdog_command(pid, gateway, args):
        executable = exe_of(pid)
        if executable and executable == exe_of(gateway):
            return "watchdog"
    return None


def assign(pid, parent=0, fork=False, group=None):
    actual_parent, start = process_stat(pid)
    pending = None if fork else PENDING_FORKS.pop(pid, None)
    if start is None:
        return
    parent = parent or actual_parent
    if not fork and helper_role(pid):
        with MOVES_LOCK:
            try:
                os.unlink(os.path.join(HELPERS_DIR, str(pid)))
            except FileNotFoundError:
                pass
    inherited = inherited_window(parent)
    if inherited:
        move(pid, AMBIGUOUS if inherited is PENDING else inherited)
        return
    if parent <= 1:
        return
    if group is None:
        group = process_cgroup(pid)
    if not in_service_group(group, GATEWAY_GROUP):
        if fork and is_manager(parent) and not is_manager(pid) and live_members() > 0:
            move(pid, AMBIGUOUS, "user manager")
        return
    windows = open_windows()
    window = windows[-1] if windows else None
    gateway = gateway_pid(refresh=False)
    if pid == gateway:
        return
    if fork:
        if (parent == gateway or helper_role(parent) == "watchdog") and actual_parent == parent:
            PENDING_FORKS[pid] = (start, parent, window)
            return
    elif pending and pending[:2] == (start, actual_parent):
        role = first_exec_role(pid, actual_parent, gateway)
        if role:
            try:
                with MOVES_LOCK:
                    if not windowed(pid) and process_stat(pid)[1] == start:
                        write_private(os.path.join(HELPERS_DIR, str(pid)), "%d %s" % (start, role))
                        return
            except OSError:
                pass
        window = pending[2] or window
    if window:
        move(pid, target_for(window), "fork" if fork else "exec")


def connector():
    try:
        sock = socket.socket(socket.AF_NETLINK, socket.SOCK_DGRAM, 11)
        sock.bind((os.getpid(), 1))
        message = struct.pack("=IIIIHHI", 1, 1, 0, 0, 4, 0, 1)
        sock.send(struct.pack("=IHHII", 16 + len(message), 3, 0, 0, os.getpid()) + message)
    except OSError as error:
        CONNECTOR_READY.set()
        log("the kernel's process events aren't available (%s); scanning every second instead" % error)
        return
    CONNECTOR_READY.set()
    threading.Thread(target=log, args=("tracking the agent's new programs from the kernel's process events",), daemon=True).start()
    while True:
        try:
            data = sock.recv(65536)
        except OSError:
            PENDING_FORKS.clear()
            continue
        offset = 0
        while offset + 16 <= len(data):
            length = struct.unpack("=I", data[offset:offset + 4])[0]
            event = data[offset + 16 + 20:offset + length]
            offset += max(length, 16)
            if len(event) < 24:
                continue
            what = struct.unpack("=I", event[:4])[0]
            if what == 1 and len(event) >= 32:
                _, parent, pid, tgid = struct.unpack("=IIII", event[16:32])
            elif what == 2:
                pid, tgid = struct.unpack("=II", event[16:24])
                parent = 0
            elif what == 0x80000000:
                pid, tgid = struct.unpack("=II", event[16:24])
                if pid == tgid:
                    PENDING_FORKS.pop(pid, None)
                continue
            else:
                continue
            if pid != tgid:
                continue
            group = process_cgroup(pid)
            if cgroup_window(group) or (what == 2 and not in_service_group(group, GATEWAY_GROUP)) or not is_agent(pid):
                continue
            assign(pid, parent, fork=what == 1, group=group)


def remove_empty_cgroup(path):
    try:
        os.rmdir(path)
        return True
    except FileNotFoundError:
        return True
    except OSError:
        return False


def prune_windows(now):
    for key, value in list(WINDOWS.items()):
        closed = value.get("close")
        if closed is None or now <= closed + 1:
            continue
        if remove_empty_cgroup(cgroup(key)) and remove_empty_cgroup(cgroup(key, "-helpers")) and now - closed > 6 * 3600:
            WINDOWS.pop(key, None)


def prune_process_records(directory, current):
    for name in os.listdir(directory):
        if not name.isdigit() or current(int(name)):
            continue
        with MOVES_LOCK:
            if not current(int(name)):
                try:
                    os.unlink(os.path.join(directory, name))
                except FileNotFoundError:
                    pass


def scan_gateway_child(pid, gateway):
    inherited = inherited_window(parent_of(pid))
    if inherited:
        move(pid, AMBIGUOUS if inherited is PENDING else inherited, "scan")
        return
    start = start_of(pid)
    if start is None or boottime() - start < 0.3 or legit_gateway_helper(pid, gateway):
        return
    window = window_for_start(start)
    if not window:
        windows = open_windows()
        if windows:
            args = argv_of(pid)
            if mcp_command(args) or watchdog_command(pid, gateway, args):
                window = windows[-1]
    if window:
        move(pid, target_for(window), "scan")


def scanner():
    while True:
        time.sleep(1)
        prune_process_records(WINDOWED_DIR, windowed)
        prune_process_records(HELPERS_DIR, helper_role)
        with LOCK:
            active = bool(WINDOWS)
        if not active:
            continue
        gateway = gateway_pid()
        for name in os.listdir("/proc") if gateway else ():
            if not name.isdigit():
                continue
            pid = int(name)
            if not is_agent(pid):
                continue
            if pid == gateway or taint_window(pid) or not in_gateway_cgroup(pid):
                continue
            scan_gateway_child(pid, gateway)
        with LOCK:
            prune_windows(boottime())
            save()


def members(window, suffix=""):
    try:
        with open(os.path.join(cgroup(window, suffix), "cgroup.procs")) as handle:
            return [int(line) for line in handle if line.strip()]
    except (OSError, ValueError):
        return []


def is_helper(pid, configured, gateway):
    if pid == gateway:
        return True
    exe = exe_of(pid)
    argv = argv_of(pid)
    parent = parent_of(pid)
    if exe in MANAGERS and "--user" in argv:
        return True
    if exe in MANAGERS and argv == ["(sd-pam)"]:
        return True
    if exe.startswith("/usr/") and os.path.basename(exe) in ("dbus-daemon", "dbus-broker", "gpg-agent") and (parent <= 1 or is_manager(parent)):
        return True
    if parent == gateway and any(argv == list(command) for command in configured):
        return True
    if parent == gateway and exe.startswith(os.path.join(HOME_DIR, ".hermes") + "/") and any("agent-browser" in part for part in argv[:3]):
        return True
    return False


def set_freeze(window, value):
    try:
        with open(os.path.join(cgroup(window), "cgroup.freeze"), "w") as handle:
            handle.write(value)
    except OSError:
        return False
    return True


def window_id(params):
    window = str(params.get("id", ""))
    return window if window.isascii() and window.isalnum() else None


def job_window(params):
    window = window_id(params)
    if not window:
        return {"ok": False, "error": "bad window"}
    with LOCK:
        if params.get("open"):
            os.makedirs(cgroup(window), exist_ok=True)
            os.makedirs(cgroup(window, "-helpers"), exist_ok=True)
            WINDOWS.setdefault(window, {"open": boottime() - 2, "close": None})
        elif window in WINDOWS:
            WINDOWS[window]["close"] = boottime()
        save()
        publish_open_windows()
    log("window %s %s" % (window, "opened; its cgroup is %s" % cgroup(window) if params.get("open") else "closed"))
    return {"ok": True, "result": json.dumps({"window": window, "open": bool(params.get("open"))})}


def job_clean(params):
    try:
        count = max(0, int(params.get("count", 0)))
    except (TypeError, ValueError):
        return {"ok": False, "error": "bad count"}
    with LOCK:
        CLEAN["count"] = count
    return {"ok": True, "result": json.dumps({"count": count})}


def job_live(params):
    return {"ok": True, "result": json.dumps({"live": live_members()})}


def is_kernel_runner(pid):
    argv = argv_of(pid)
    return len(argv) >= 2 and os.path.basename(argv[0]).startswith("python") and os.path.basename(argv[1]) == "hermes_kernel_runner.py"


def stop_kernel_runners():
    stopped = 0
    try:
        names = os.listdir("/proc")
    except OSError:
        names = []
    for name in names:
        if not name.isdigit():
            continue
        pid = int(name)
        if is_agent(pid) and is_kernel_runner(pid):
            try:
                os.kill(pid, 15)
                stopped += 1
            except OSError:
                pass
    if stopped:
        log("stopped Hermes's code kernel (%d); it starts fresh on the next code run" % stopped)
    return stopped


def stop_window_mcp(pids, gateway):
    stopping = {}
    watchdogs = set()
    for pid in pids:
        parent, start = process_stat(pid)
        if start is None:
            continue
        if watchdog_command(pid, gateway):
            stopping[pid] = start
            watchdogs.add(pid)
        elif mcp_command(argv_of(pid)):
            stopping[pid] = start
            _, parent_start = process_stat(parent)
            if parent_start is not None and watchdog_command(parent, gateway):
                stopping[parent] = parent_start
    if watchdogs:
        for name in os.listdir("/proc"):
            if not name.isdigit():
                continue
            pid = int(name)
            parent, start = process_stat(pid)
            if parent in watchdogs and start is not None and mcp_command(argv_of(pid)):
                stopping[pid] = start
    stopped = set()
    for pid, start in stopping.items():
        try:
            descriptor = os.pidfd_open(pid)
            try:
                if process_stat(pid)[1] == start:
                    signal.pidfd_send_signal(descriptor, signal.SIGKILL)
                    stopped.add(pid)
            finally:
                os.close(descriptor)
        except OSError:
            pass
    return stopped


def job_sweep(params):
    window = window_id(params)
    if not window:
        return {"ok": False, "error": "bad window"}
    gateway = gateway_pid()
    configured = [[str(part) for part in item] for item in params.get("helpers") or [] if isinstance(item, list) and item]
    stop_kernel_runners()
    with LOCK:
        clean = CLEAN["count"]
    adopted = []
    if clean == 0:
        for pid in members(AMBIGUOUS):
            if move(pid, window, "sweep"):
                adopted.append(pid)
    if adopted:
        log("window %s takes %d program(s) from the ambiguous cgroup for its sweep" % (window, len(adopted)))
    programs = members(window)
    stopped = stop_window_mcp(programs + members(window, "-helpers"), gateway)
    found = []
    for pid in programs:
        if pid in stopped or is_kernel_runner(pid):
            continue
        if is_helper(pid, configured, gateway):
            move(pid, window, "sweep", "-helpers")
        else:
            found.append({"pid": pid, "label": label(pid)})
    if found:
        log("paused %d program(s) left in window %s: %s" % (len(found), window, ", ".join(item["label"] for item in found[:8])))
    if found and set_freeze(window, "1"):
        for _ in range(20):
            try:
                with open(os.path.join(cgroup(window), "cgroup.events")) as handle:
                    if "frozen 1" in handle.read():
                        break
            except OSError:
                break
            time.sleep(0.05)
    return {"ok": True, "result": json.dumps({"programs": found})}


def job_thaw(params):
    window = window_id(params)
    thawed = bool(window) and set_freeze(window, "0")
    log("window %s's programs run on, still tainted" % window if thawed else "couldn't thaw window %s" % window)
    return {"ok": thawed, "result": "{}"}


def job_kill(params):
    window = window_id(params)
    if not window:
        return {"ok": False, "error": "bad window"}
    try:
        with open(os.path.join(cgroup(window), "cgroup.kill"), "w") as handle:
            handle.write("1")
    except OSError:
        for pid in members(window):
            try:
                os.kill(pid, 9)
            except OSError:
                pass
    set_freeze(window, "0")
    log("stopped the programs in window %s" % window)
    return {"ok": True, "result": "{}"}


def job_block(params):
    with open(BLOCKED, "w") as handle:
        handle.write("the Hermes install changed after the agent read others' messages\n")
    log("the Hermes install changed after the agent read others' messages; the gateway won't start until the agent is updated or reinstalled from Dictator")
    return {"ok": True, "result": "{}"}


def job_unblock(params):
    try:
        os.unlink(BLOCKED)
        log("the agent was updated or reinstalled; the gateway may start again")
    except OSError:
        pass
    for command in (["systemctl", "reset-failed", "hermes-gateway.service"], ["systemctl", "start", "--no-block", "hermes-gateway.service"]):
        try:
            subprocess.run(command, capture_output=True, timeout=10)
        except (OSError, subprocess.SubprocessError):
            pass
    return {"ok": True, "result": "{}"}


def job_integrity(mode, params):
    feed = base64.b64decode(params["input"]) if params.get("input") else b""
    environment = {"HARNESS_HOME": HOME_DIR, "HARNESS_STORE": STORE, "PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LANG": "C.UTF-8"}
    try:
        done = subprocess.run(["/usr/bin/python3" if os.path.exists("/usr/bin/python3") else "python3", "-I", "-S", SCRIPT, mode], input=feed, capture_output=True, timeout=60, env=environment, cwd="/")
    except (OSError, subprocess.SubprocessError) as error:
        return {"ok": False, "error": str(error)}
    if done.returncode != 0:
        return {"ok": False, "error": done.stderr.decode(errors="replace")[-300:] or "the check failed"}
    return {"ok": True, "result": done.stdout.decode(errors="replace")}


JOBS = {"window": job_window, "clean": job_clean, "live": job_live, "sweep": job_sweep, "thaw": job_thaw, "kill": job_kill, "block_gateway": job_block, "unblock_gateway": job_unblock}


def work(job):
    params = job.get("params") or {}
    mode = job.get("action")
    if mode not in MODES:
        return {"ok": False, "error": "unknown action"}
    try:
        if mode in JOBS:
            return JOBS[mode](params)
        return job_integrity(mode, params)
    except Exception as error:
        return {"ok": False, "error": str(error)[:300]}


def serve(job):
    reply = work(job)
    reply["id"] = job.get("id")
    try:
        privileged("POST", "/harness/guardian/result", json.dumps(reply).encode(), timeout=20)
    except Exception:
        pass


def main():
    os.makedirs(STORE, mode=0o700, exist_ok=True)
    os.chmod(STATE_DIR, 0o700)
    os.makedirs(ROOT_CGROUP, exist_ok=True)
    os.makedirs(RUNTIME_DIR, mode=0o700, exist_ok=True)
    os.makedirs(WINDOWED_DIR, mode=0o700, exist_ok=True)
    os.makedirs(HELPERS_DIR, mode=0o700, exist_ok=True)
    with LOCK:
        load_windows()
    threading.Thread(target=connector, daemon=True).start()
    CONNECTOR_READY.wait(1)
    threading.Thread(target=scanner, daemon=True).start()
    open("/run/harness-guardian.ready", "w").close()
    log("started as root (pid %d); talking to Dictator from a reserved vsock port" % os.getpid())
    while True:
        try:
            status, data = privileged("GET", "/harness/guardian/next?wait=25", timeout=40)
        except Exception:
            time.sleep(1)
            continue
        if status != 200 or not data:
            if status not in (200, 204):
                time.sleep(1)
            continue
        try:
            job = json.loads(data.decode())
        except ValueError:
            continue
        threading.Thread(target=serve, args=(job,), daemon=True).start()


if __name__ == "__main__":
    main()
"""#

    public static var serviceScript: String {
        return service.replacingOccurrences(of: "{{TRANSPORT}}", with: transport).replacingOccurrences(of: "{{TAINT}}", with: taint)
    }

    public static let unit = """
    [Unit]
    Description=Dictator guardian: checks and restores the agent's startup files and tracks its programs as root
    After=harness-bridge.service
    Before=hermes-gateway.service

    [Service]
    ExecStart=/usr/bin/python3 -I -S /opt/harness-guardian/guardian.py
    Restart=always
    RestartSec=2

    [Install]
    WantedBy=multi-user.target
    """

    public static let gatewayDropIn = """
    [Service]
    ExecStartPre=+/bin/sh -c 'test ! -e /var/lib/harness-guardian/gateway-blocked'
    """

    public static let resolverScript = """
    if systemctl list-unit-files systemd-resolved.service >/dev/null 2>&1 && systemctl cat systemd-resolved.service >/dev/null 2>&1; then
    systemctl disable --now systemd-resolved.service >/dev/null 2>&1 || true
    systemctl mask systemd-resolved.service >/dev/null 2>&1 || true
    \(installResolver)
    fi

    """

    static let resolverHosts = #"""
    /^[[:space:]]*hosts:/ {
      s/[[:space:]]+resolve([[:space:]]+\[[^]]*\])?([[:space:]]|$)/\2/
      /^[^#]*[[:space:]]dns([[:space:]#]|$)/!s/^([^#]*)/\1 dns /
    }
    """#

    static let resolver = """
    #!/bin/bash
    upstream=""
    for attempt in $(seq 1 60); do
      route=$(ip -4 route show default | head -n 1)
      interface=$(echo "$route" | awk '{for (i=1; i<NF; i++) if ($i=="dev") print $(i+1)}')
      if [ -n "$interface" ] && index=$(cat "/sys/class/net/$interface/ifindex" 2>/dev/null); then
        upstream=$(awk '/^DNS=/ {sub(/^DNS=/,""); for (i=1; i<=NF; i++) if ($i !~ /^127\\./ && $i !~ /:/) print $i}' "/run/systemd/netif/leases/$index" 2>/dev/null)
      fi
      [ -n "$upstream" ] || upstream=$(awk '/^nameserver/ && $2 !~ /^127\\./ && $2 !~ /:/ {print $2; exit}' /run/systemd/resolve/resolv.conf 2>/dev/null)
      [ -n "$upstream" ] || upstream=$(echo "$route" | awk '/^default via/ {print $3}')
      [ -n "$upstream" ] && break
      sleep 1
    done
    [ -n "$upstream" ] || exit 1
    set -- $upstream
    if [ -f /etc/systemd/system/harness-egress.service ]; then
      set -- \(GuestNameLookup.systemResolver) "$@"
    fi
    printf 'nameserver %s\\n' "$@" > /etc/resolv.conf.harness
    mv -f /etc/resolv.conf.harness /etc/resolv.conf
    echo "guardian: DNS servers: $*. The egress relay checks the agent's lookups and asks the Mac's resolver first" | /usr/local/bin/harness-log
    """

    static let installResolver = """
    sed -i -E '\(resolverHosts)' /etc/nsswitch.conf
    cat > /usr/local/bin/harness-resolver.new <<'HARNESS_RESOLVER'
    \(resolver)
    HARNESS_RESOLVER
    chmod 755 /usr/local/bin/harness-resolver.new
    mv -f /usr/local/bin/harness-resolver.new /usr/local/bin/harness-resolver
    cat > /etc/systemd/system/harness-resolver.service <<'HARNESS_RESOLVER_UNIT'
    [Unit]
    Description=Dictator resolver for the NAT network
    After=systemd-networkd.service
    StartLimitIntervalSec=0

    [Service]
    Type=simple
    ExecStart=/usr/local/bin/harness-resolver
    Restart=on-failure
    RestartSec=2

    [Install]
    WantedBy=multi-user.target
    HARNESS_RESOLVER_UNIT
    """

    public static func bootScript(internet: Bool) -> String {
        let resolverStart = internet
            ? """
            systemctl enable harness-resolver.service >/dev/null 2>&1 || true
            systemctl start --no-block harness-resolver.service >/dev/null 2>&1 || true
            """
            : "systemctl disable --now harness-resolver.service >/dev/null 2>&1 || true"
        return """
        mkdir -p /opt/harness-guardian /var/lib/harness-guardian /etc/systemd/system/hermes-gateway.service.d
        chmod 700 /opt/harness-guardian /var/lib/harness-guardian
        rm -f /var/lib/harness-guardian/windows.json /run/harness-gateway-blocked
        [ -e /var/lib/harness-guardian/gateway-blocked ] && echo "guardian: the gateway stays off: the Hermes install changed after the agent read others' messages; update or reinstall the agent from Dictator" | /usr/local/bin/harness-log
        cat > /opt/harness-guardian/guardian.py <<'HARNESS_GUARDIAN_SERVICE'
        \(serviceScript)
        HARNESS_GUARDIAN_SERVICE
        cat > /opt/harness-guardian/integrity.py <<'HARNESS_GUARDIAN_INTEGRITY'
        \(IntegrityWatch.script)
        HARNESS_GUARDIAN_INTEGRITY
        chmod 600 /opt/harness-guardian/guardian.py /opt/harness-guardian/integrity.py
        cat > /etc/systemd/system/harness-guardian.service <<'HARNESS_GUARDIAN_UNIT'
        \(unit)
        HARNESS_GUARDIAN_UNIT
        cat > /etc/systemd/system/hermes-gateway.service.d/harness-guardian.conf <<'HARNESS_GUARDIAN_DROPIN'
        \(gatewayDropIn)
        HARNESS_GUARDIAN_DROPIN
        printf 'kernel.yama.ptrace_scope = 1\\n' > /etc/sysctl.d/99-harness-ptrace.conf
        sysctl -q -w kernel.yama.ptrace_scope=1 >/dev/null 2>&1 || echo "guardian: couldn't restrict ptrace" | /usr/local/bin/harness-log
        \(resolverScript)
        \(CallerBridge.bootScript)
        rm -f /run/harness-guardian.ready
        systemctl daemon-reload
        \(resolverStart)
        systemctl enable harness-guardian.service >/dev/null 2>&1 || true
        systemctl restart harness-guardian.service
        for attempt in $(seq 1 50); do [ -f /run/harness-guardian.ready ] && break; sleep 0.2; done
        [ -f /run/harness-guardian.ready ] || echo "guardian: not ready before the agent starts" | /usr/local/bin/harness-log

        """
    }
}
