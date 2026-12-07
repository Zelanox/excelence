"""Run the Excelence server in the background and control it.

The server normally runs in a terminal window and stops when that window is
closed. This module lets it run on its own instead:

    excelence-server start      start it in the background and return
    excelence-server stop       stop it (unsaved work is saved first)
    excelence-server restart
    excelence-server status
    excelence-server logs
    excelence-server autostart on|off|status    start at Windows log-on
    excelence-server config     create the settings file

Only the standard library is used, so it works inside the packaged exe.

How it works
------------
* ``start`` launches the server as a detached process (no terminal, output to
  ``logs/server.out``) and waits until it answers.
* The running server writes ``run/server.pid`` itself and removes it when it
  exits. A second server refuses to start while one is running.
* ``stop`` asks the server to stop by creating ``run/server.stop``; the
  server notices, shuts down properly (saving every open document) and exits.
  Only if it does not exit in time is the process ended by force.
* Settings that must survive closing the terminal live in ``excelence.env``
  next to the program (``KEY=value`` lines); they never override a variable
  that is already set.
"""

from __future__ import annotations

import json
import os
import re
import secrets
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from collections.abc import Callable, Mapping, MutableMapping
from dataclasses import dataclass
from pathlib import Path

EXIT_OK = 0
EXIT_NOT_RUNNING = 1
EXIT_USAGE = 2
EXIT_FAILED = 3

START_TIMEOUT = 20.0
STOP_TIMEOUT = 20.0
MAX_OUT_BYTES = 5 * 1024 * 1024

AUTOSTART_NAME = "ExcelenceServer"
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"

CONFIG_TEMPLATE = """\
# Excelence server settings.
# Lines starting with # are ignored. Remove the # to use a line.
# Restart the server after changing this file:  excelence-server restart

# The server accepts connections from other devices on the network by default
# (0.0.0.0). Change this only to restrict it to one network address.
#EXCELENCE_HOST=0.0.0.0

#EXCELENCE_PORT=8000

# Devices on the network can ask "where is the server?" (UDP) and find it
# without typing its address. Set to off to stop answering.
#EXCELENCE_DISCOVERY=on
#EXCELENCE_DISCOVERY_PORT=8765

# Required: the server will not start without it. Use at least 12 characters
# and type the same value into the app (Settings > Connection) on every
# device. "excelence-server setup" creates one for you.
#EXCELENCE_ACCESS_TOKEN=choose-a-long-secret-here

# Where the workbooks are kept.
#EXCELENCE_DOCUMENTS_DIR=D:\\Excelence\\documents
"""


@dataclass(frozen=True)
class Outcome:
    """What a command did: an exit code and a message for the user."""

    code: int
    message: str


@dataclass(frozen=True)
class ServicePaths:
    root: Path
    logs_dir: Path

    @property
    def env_file(self) -> Path:
        return self.root / "excelence.env"

    @property
    def run_dir(self) -> Path:
        return self.root / "run"

    @property
    def pid_file(self) -> Path:
        return self.run_dir / "server.pid"

    @property
    def stop_file(self) -> Path:
        return self.run_dir / "server.stop"

    @property
    def out_file(self) -> Path:
        return self.logs_dir / "server.out"

    @property
    def log_file(self) -> Path:
        return self.logs_dir / "backend.log"


def default_paths() -> ServicePaths:
    """Next to the exe when packaged, otherwise the project folder."""
    if getattr(sys, "frozen", False):
        root = Path(sys.executable).resolve().parent
        return ServicePaths(root=root, logs_dir=root / "logs")

    root = Path(__file__).resolve().parent.parent
    return ServicePaths(root=root, logs_dir=root / "backend" / "logs")


# ----------------------------------------------------------------------
# The settings file
# ----------------------------------------------------------------------

_KEY = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def parse_env_text(text: str) -> tuple[dict[str, str], list[int]]:
    """Parse ``KEY=value`` lines. Returns the values and the numbers of lines
    that could not be understood (blank lines and # comments are fine)."""
    values: dict[str, str] = {}
    bad: list[int] = []

    for number, raw in enumerate(text.splitlines(), start=1):
        line = raw.strip()

        if not line or line.startswith("#"):
            continue

        if line.lower().startswith("export "):
            line = line[7:].strip()

        key, separator, value = line.partition("=")
        key = key.strip()
        value = value.strip()

        if not separator or not _KEY.match(key):
            bad.append(number)
            continue

        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]

        values[key] = value

    return values, bad


def load_env_file(path: Path, environ: MutableMapping[str, str] | None = None) -> dict[str, str]:
    """Apply ``path`` to ``environ`` without overriding anything already set.

    Returns the values that were applied. A missing or unreadable file is not
    an error (it is optional).
    """
    target = os.environ if environ is None else environ

    try:
        text = Path(path).read_text(encoding="utf-8-sig")
    except OSError:
        return {}

    values, _ = parse_env_text(text)
    applied: dict[str, str] = {}

    for key, value in values.items():
        if key not in target:
            target[key] = value
            applied[key] = value

    return applied


def init_config(paths: ServicePaths) -> Outcome:
    """Create the settings file with every option commented out."""
    if paths.env_file.exists():
        return Outcome(EXIT_OK, f"The settings file already exists: {paths.env_file}")

    try:
        paths.env_file.write_text(CONFIG_TEMPLATE, encoding="utf-8")
    except OSError as error:
        return Outcome(EXIT_FAILED, f"Could not create {paths.env_file}: {error}")

    return Outcome(EXIT_OK, f"Created {paths.env_file}\nEdit it, then run: excelence-server restart")


# ----------------------------------------------------------------------
# Changing the settings from the command line
# ----------------------------------------------------------------------

CONFIG_KEYS = {
    "host": "EXCELENCE_HOST",
    "port": "EXCELENCE_PORT",
    "token": "EXCELENCE_ACCESS_TOKEN",
    "documents": "EXCELENCE_DOCUMENTS_DIR",
    "updates": "EXCELENCE_UPDATES_DIR",
    "discovery": "EXCELENCE_DISCOVERY",
    "discovery-port": "EXCELENCE_DISCOVERY_PORT",
}

RESTART_HINT = "Restart the server for this to take effect: excelence-server restart"


def firewall_rule_command(discovery_port: int) -> str:
    """The Windows command that lets discovery questions reach the server."""
    return (
        'netsh advfirewall firewall add rule name="Excelence discovery" '
        f"dir=in action=allow protocol=UDP localport={discovery_port} profile=private"
    )


def generate_token() -> str:
    """A random access token (16 characters, letters/digits/-/_)."""
    return secrets.token_urlsafe(12)


def resolve_key(name: str) -> str | None:
    """``token`` -> ``EXCELENCE_ACCESS_TOKEN``; a full EXCELENCE_ name is kept."""
    short = name.strip().lower()

    if short in CONFIG_KEYS:
        return CONFIG_KEYS[short]

    full = name.strip().upper()
    return full if full.startswith("EXCELENCE_") and _KEY.match(full) else None


def _read_file_values(paths: ServicePaths) -> dict[str, str]:
    try:
        text = paths.env_file.read_text(encoding="utf-8-sig")
    except OSError:
        return {}

    return parse_env_text(text)[0]


def _write_setting(paths: ServicePaths, key: str, value: str | None) -> None:
    """Set (or, with None, remove) one KEY=value line, keeping everything else."""
    try:
        text = paths.env_file.read_text(encoding="utf-8-sig")
    except OSError:
        text = CONFIG_TEMPLATE

    lines = text.splitlines()
    active = re.compile(rf"^\s*(export\s+)?{re.escape(key)}\s*=")
    commented = re.compile(rf"^\s*#\s*{re.escape(key)}\s*=")

    if value is None:
        lines = [line for line in lines if not active.match(line)]
    else:
        new_line = f"{key}={value}"
        index = next((i for i, line in enumerate(lines) if active.match(line)), None)

        if index is None:
            index = next((i for i, line in enumerate(lines) if commented.match(line)), None)

        if index is None:
            lines.append(new_line)
        else:
            lines[index] = new_line

            # Any later duplicate of the same setting would override this one.
            lines = lines[: index + 1] + [l for l in lines[index + 1 :] if not active.match(l)]

    paths.env_file.write_text("\n".join(lines) + "\n", encoding="utf-8")


def set_config_value(paths: ServicePaths, name: str, value: str | None) -> Outcome:
    """``excelence-server config set token <value>`` (value None = unset)."""
    from backend.utils.settings import load_settings

    key = resolve_key(name)

    if key is None:
        known = ", ".join(CONFIG_KEYS)
        return Outcome(EXIT_USAGE, f"Unknown setting {name!r}. Use one of: {known} (or a full EXCELENCE_ name).")

    if value is not None:
        value = value.strip()

        if not value:
            return Outcome(EXIT_USAGE, f"Give a value for {name}, or use: excelence-server config unset {name}")

        candidate = {**_read_file_values(paths), key: value}

        try:
            load_settings(candidate)
        except ValueError as error:
            return Outcome(EXIT_USAGE, f"Not saved: {error}")

    try:
        _write_setting(paths, key, value)
    except OSError as error:
        return Outcome(EXIT_FAILED, f"Could not write {paths.env_file}: {error}")

    action = "Removed" if value is None else "Saved"
    return Outcome(EXIT_OK, f"{action} {key} in {paths.env_file}\n{RESTART_HINT}")


def new_token(paths: ServicePaths, token: str | None = None) -> Outcome:
    """Replace the access token with a random one and show it."""
    token = token or generate_token()
    outcome = set_config_value(paths, "token", token)

    if outcome.code != EXIT_OK:
        return outcome

    return Outcome(
        EXIT_OK,
        f"New access token: {token}\n"
        "Enter it in the app (Settings > Connection) on every device.\n"
        f"{RESTART_HINT}",
    )


def show_config(
    paths: ServicePaths,
    environ: Mapping[str, str] | None = None,
    lan_ip: Callable[[], str | None] | None = None,
) -> Outcome:
    """What the server will use, and what to type into the app."""
    from backend.utils.settings import load_settings, startup_problem

    lan_ip = lan_ip or guess_lan_ip

    env: dict[str, str] = dict(os.environ if environ is None else environ)
    load_env_file(paths.env_file, env)

    try:
        settings = load_settings(env)
    except ValueError as error:
        return Outcome(EXIT_USAGE, f"Configuration error: {error}")

    lines = [
        f"Settings file:  {paths.env_file}" + ("" if paths.env_file.exists() else "  (not created yet)"),
        f"Host:           {settings.host}",
        f"Port:           {settings.port}",
        f"Access token:   {settings.access_token or 'NOT SET'}",
        f"Documents:      {settings.documents_dir or 'default folder'}",
        "Discovery:      "
        + (f"on (UDP {settings.discovery_port})" if settings.discovery_enabled else "off"),
        "",
        _addresses(settings.host, settings.port, lan_ip),
    ]

    problem = startup_problem(settings)

    if problem:
        lines += ["", f"The server will not start: {problem}"]

    return Outcome(EXIT_OK, "\n".join(lines))


def run_discover(
    paths: ServicePaths,
    environ: Mapping[str, str] | None = None,
    finder: Callable[..., list[dict[str, str]]] | None = None,
) -> Outcome:
    """``excelence-server discover``: look for servers the way the app's
    "Find server" button does, from this PC. Tells apart "the network or the
    firewall blocks discovery" from "the app has a problem"."""
    from backend import discovery
    from backend.utils.settings import load_settings

    env: dict[str, str] = dict(os.environ if environ is None else environ)
    load_env_file(paths.env_file, env)

    try:
        settings = load_settings(env)
    except ValueError as error:
        return Outcome(EXIT_USAGE, f"Configuration error: {error}")

    if settings.access_token is None:
        return Outcome(EXIT_USAGE, "There is no access token yet. Run: excelence-server setup")

    found = (finder or discovery.find_servers)(settings.access_token, port=settings.discovery_port)

    if found:
        lines = ["Found:"] + [f"  {server['name']}  {server['address']}" for server in found]
        lines.append("Discovery works from this PC. If the app still cannot find the server, the app's own PC or the network blocks it.")

        return Outcome(EXIT_OK, "\n".join(lines))

    return Outcome(
        EXIT_FAILED,
        "No server answered.\n"
        "Check that the server is running (excelence-server status), that discovery is on "
        "(excelence-server config show), and that the Windows firewall allows UDP "
        f"{settings.discovery_port} (the netsh command printed by 'excelence-server setup'; "
        "the network must be set to Private).",
    )


def run_setup(
    paths: ServicePaths,
    *,
    input_fn: Callable[[str], str] = input,
    print_fn: Callable[[str], None] = print,
    lan_ip: Callable[[], str | None] | None = None,
    make_token: Callable[[], str] = generate_token,
) -> Outcome:
    """Ask for the access token and port, save them, and say what to type
    into the app. Safe to run again at any time."""
    from backend.utils.settings import MIN_TOKEN_LENGTH, load_settings

    lan_ip = lan_ip or guess_lan_ip

    if not paths.env_file.exists():
        created = init_config(paths)

        if created.code != EXIT_OK:
            return created

    current = _read_file_values(paths)
    suggested = current.get("EXCELENCE_ACCESS_TOKEN") or make_token()

    try:
        print_fn("Excelence server setup\n")

        token = None

        for _ in range(3):
            answer = input_fn(
                f"Access token [{suggested}]\n(press Enter to use it, or type your own, at least {MIN_TOKEN_LENGTH} characters): "
            ).strip()
            candidate = answer or suggested

            if len(candidate) >= MIN_TOKEN_LENGTH:
                token = candidate
                break

            print_fn(f"That token is too short ({len(candidate)} characters). Use at least {MIN_TOKEN_LENGTH}.")

        if token is None:
            return Outcome(EXIT_USAGE, "Setup stopped: no valid access token was given. Nothing was changed.")

        port_text = None
        current_port = current.get("EXCELENCE_PORT", "8000")

        for _ in range(3):
            answer = input_fn(f"Port [{current_port}] (press Enter to keep): ").strip()

            if not answer:
                break

            try:
                load_settings({"EXCELENCE_PORT": answer})
            except ValueError as error:
                print_fn(str(error))
                continue

            port_text = answer
            break
        else:
            return Outcome(EXIT_USAGE, "Setup stopped: no valid port was given. Nothing was changed.")
    except (EOFError, KeyboardInterrupt):
        return Outcome(EXIT_FAILED, "Setup cancelled. Nothing was changed.")

    for key, value in (("token", token), ("port", port_text)):
        if value is None:
            continue

        saved = set_config_value(paths, key, value)

        if saved.code != EXIT_OK:
            return saved

    saved_settings = load_settings(_read_file_values(paths))
    address = _addresses(saved_settings.host, saved_settings.port, lan_ip).replace("Address for the app: ", "")

    return Outcome(
        EXIT_OK,
        f"Saved to {paths.env_file}\n\n"
        "To connect a phone or another PC, open the app and enter:\n"
        f"  Server address:  {address}\n"
        f"  Access token:    {token}\n\n"
        "Then start the server (or restart it if it is running):\n"
        "  excelence-server restart\n\n"
        "So that devices can also FIND the server by themselves (\"Find server\" in the app),\n"
        "allow discovery through the Windows firewall once, in a terminal run as administrator:\n"
        f"  {firewall_rule_command(saved_settings.discovery_port)}\n\n"
        "To see these again later: excelence-server config show",
    )


# ----------------------------------------------------------------------
# Process helpers
# ----------------------------------------------------------------------

def is_process_alive(pid: int) -> bool:
    if pid <= 0:
        return False

    if os.name == "nt":
        import ctypes

        kernel32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
        handle = kernel32.OpenProcess(0x1000, False, pid)  # QUERY_LIMITED_INFORMATION

        if not handle:
            return False

        try:
            code = ctypes.c_ulong()

            if not kernel32.GetExitCodeProcess(handle, ctypes.byref(code)):
                return False

            return code.value == 259  # STILL_ACTIVE
        finally:
            kernel32.CloseHandle(handle)

    try:
        # A finished child of this process stays a zombie until it is
        # collected; collect it so it does not look alive.
        done, _ = os.waitpid(pid, os.WNOHANG)

        if done == pid:
            return False
    except ChildProcessError:
        pass
    except OSError:
        pass

    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False

    return True


def force_kill(pid: int) -> None:
    """End a process immediately (last resort)."""
    if os.name == "nt":
        subprocess.run(
            ["taskkill", "/PID", str(pid), "/T", "/F"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        return

    try:
        os.kill(pid, signal.SIGKILL)
    except OSError:
        pass


def _connect_host(host: str) -> str:
    if host in ("", "0.0.0.0"):
        return "127.0.0.1"

    if host == "::":
        return "[::1]"

    return f"[{host}]" if ":" in host else host


def probe(host: str, port: int, timeout: float = 1.0) -> bool:
    """True if an Excelence server answers on this address.

    A reply that says "unauthorized" counts: the server is there, it just
    wants the access token.
    """
    url = f"http://{_connect_host(host)}:{port}/"

    try:
        with urllib.request.urlopen(url, timeout=timeout) as response:
            return "Excelence" in response.read(2000).decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        return error.code in (401, 403)
    except (urllib.error.URLError, OSError, ValueError):
        return False


def port_in_use(host: str, port: int) -> bool:
    """True if something is already listening on host:port."""
    bind_host = host if host not in ("",) else "0.0.0.0"
    family = socket.AF_INET6 if ":" in bind_host else socket.AF_INET

    with socket.socket(family, socket.SOCK_STREAM) as candidate:
        if os.name != "nt":
            # Like the server itself: a socket in TIME_WAIT is not "in use".
            candidate.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)

        try:
            candidate.bind((bind_host, port))
        except OSError:
            return True

    return False


def guess_lan_ip() -> str | None:
    """This machine's address on the local network (best guess, no traffic)."""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe_socket:
            probe_socket.connect(("10.255.255.255", 1))
            address = probe_socket.getsockname()[0]
    except OSError:
        return None

    return None if address.startswith("127.") else address


# ----------------------------------------------------------------------
# The PID file (written by the running server)
# ----------------------------------------------------------------------

@dataclass(frozen=True)
class PidInfo:
    pid: int
    host: str
    port: int
    started: float


def write_pid_file(paths: ServicePaths, host: str, port: int, pid: int | None = None) -> None:
    paths.run_dir.mkdir(parents=True, exist_ok=True)
    data = {"pid": os.getpid() if pid is None else pid, "host": host, "port": port, "started": time.time()}
    paths.pid_file.write_text(json.dumps(data), encoding="utf-8")


def read_pid_file(paths: ServicePaths) -> PidInfo | None:
    """The PID file's content, or None if it is missing or damaged."""
    try:
        data = json.loads(paths.pid_file.read_text(encoding="utf-8"))
        return PidInfo(
            pid=int(data["pid"]),
            host=str(data["host"]),
            port=int(data["port"]),
            started=float(data.get("started", 0.0)),
        )
    except (OSError, ValueError, KeyError, TypeError):
        return None


def remove_pid_file(paths: ServicePaths, only_pid: int | None = None) -> None:
    """Delete the PID file (only if it names ``only_pid``, when given)."""
    if only_pid is not None:
        info = read_pid_file(paths)

        if info is not None and info.pid != only_pid:
            return

    try:
        paths.pid_file.unlink()
    except OSError:
        pass


def claim_pid_file(
    paths: ServicePaths,
    host: str,
    port: int,
    *,
    is_alive: Callable[[int], bool] = is_process_alive,
    probe_fn: Callable[[str, int], bool] = probe,
) -> str | None:
    """Called by the server as it starts. Returns a message if another server
    is already running (and does not write the file), otherwise writes it."""
    info = read_pid_file(paths)

    if info is not None and info.pid != os.getpid() and is_alive(info.pid) and probe_fn(info.host, info.port):
        return (
            f"The Excelence server is already running (PID {info.pid}) at "
            f"http://{_connect_host(info.host)}:{info.port}. "
            "Stop it first with: excelence-server stop"
        )

    write_pid_file(paths, host, port)
    return None


class StopWatcher:
    """Watches for the stop file and then calls ``on_stop`` once.

    Runs inside the server. It is how ``stop`` asks the server to shut down
    properly on every platform (Windows has no gentle signal for a process
    without a console).
    """

    def __init__(self, stop_file: Path, on_stop: Callable[[], None], interval: float = 0.5):
        self._stop_file = Path(stop_file)
        self._on_stop = on_stop
        self._interval = interval
        self._closed = threading.Event()
        self._thread = threading.Thread(target=self._run, name="stop-watcher", daemon=True)

    def start(self) -> None:
        self._thread.start()

    def close(self) -> None:
        self._closed.set()

    def _run(self) -> None:
        while not self._closed.wait(self._interval):
            if self._stop_file.exists():
                try:
                    self._stop_file.unlink()
                except OSError:
                    pass

                self._on_stop()
                return


# ----------------------------------------------------------------------
# status
# ----------------------------------------------------------------------

@dataclass(frozen=True)
class Status:
    kind: str  # "running", "stopped", "stale" or "unresponsive"
    pid: int | None
    host: str
    port: int
    started: float | None


def _settings(environ: Mapping[str, str]):
    from backend.utils.settings import load_settings

    return load_settings(environ)


def get_status(
    paths: ServicePaths,
    environ: Mapping[str, str] | None = None,
    *,
    is_alive: Callable[[int], bool] = is_process_alive,
    probe_fn: Callable[[str, int], bool] = probe,
) -> Status:
    env = os.environ if environ is None else environ
    info = read_pid_file(paths)

    if info is None:
        settings = _settings(env)
        return Status("stopped", None, settings.host, settings.port, None)

    if not is_alive(info.pid):
        return Status("stale", info.pid, info.host, info.port, info.started)

    if probe_fn(info.host, info.port):
        return Status("running", info.pid, info.host, info.port, info.started)

    return Status("unresponsive", info.pid, info.host, info.port, info.started)


def _duration(seconds: float) -> str:
    seconds = max(0, int(seconds))
    days, rest = divmod(seconds, 86400)
    hours, rest = divmod(rest, 3600)
    minutes = rest // 60

    if days:
        return f"{days}d {hours}h"

    if hours:
        return f"{hours}h {minutes}m"

    return f"{minutes}m"


def _addresses(host: str, port: int, lan_ip: Callable[[], str | None]) -> str:
    """The address to type into the app. Never a localhost address when the
    server listens on the network: that would only work on this PC."""
    if host in ("", "0.0.0.0", "::"):
        address = lan_ip()

        if address:
            return f"Address for the app: http://{address}:{port}"

        return (
            f"Address for the app: http://<this PC's network address>:{port} "
            "(find the address with: ipconfig)"
        )

    return f"Address for the app: http://{_connect_host(host)}:{port}"


def format_status(
    status: Status,
    paths: ServicePaths,
    *,
    lan_ip: Callable[[], str | None] = guess_lan_ip,
    now: float | None = None,
) -> str:
    current = time.time() if now is None else now

    if status.kind == "running":
        up = _duration(current - status.started) if status.started else "unknown"
        return (
            f"The Excelence server is running (PID {status.pid}, up {up}).\n"
            f"{_addresses(status.host, status.port, lan_ip)}\n"
            f"Log: {paths.log_file}"
        )

    if status.kind == "unresponsive":
        return (
            f"The Excelence server process exists (PID {status.pid}) but is not answering "
            f"on port {status.port}. It may still be starting. If it stays like this, run: "
            "excelence-server stop"
        )

    if status.kind == "stale":
        return "The Excelence server is not running (a leftover PID file from an earlier run will be cleaned up)."

    return "The Excelence server is not running."


# ----------------------------------------------------------------------
# start / stop / restart
# ----------------------------------------------------------------------

def build_command(frozen: bool, executable: str, root: Path) -> list[str]:
    """The command that runs the server in the foreground (what start launches)."""
    if frozen:
        return [executable, "run"]

    return [executable, str(root / "server_entry.py"), "run"]


def spawn_flags() -> dict:
    """Options that detach the child from this terminal."""
    if os.name == "nt":
        detached = 0x00000008  # DETACHED_PROCESS
        new_group = 0x00000200  # CREATE_NEW_PROCESS_GROUP
        return {"creationflags": detached | new_group}

    return {"start_new_session": True}


def tail_lines(path: Path, count: int) -> list[str]:
    """The last ``count`` lines of a text file (without reading all of it)."""
    try:
        with open(path, "rb") as handle:
            handle.seek(0, os.SEEK_END)
            end = handle.tell()
            block = 8192
            data = b""
            position = end

            while position > 0 and data.count(b"\n") <= count:
                step = min(block, position)
                position -= step
                handle.seek(position)
                data = handle.read(step) + data
    except OSError:
        return []

    lines = data.decode("utf-8", "replace").splitlines()
    return lines[-count:] if count > 0 else []


def _rotate_out_file(paths: ServicePaths) -> None:
    try:
        if paths.out_file.exists() and paths.out_file.stat().st_size > MAX_OUT_BYTES:
            old = paths.out_file.with_suffix(".old")
            old.unlink(missing_ok=True)
            paths.out_file.rename(old)
    except OSError:
        pass


def start(
    paths: ServicePaths,
    environ: MutableMapping[str, str] | None = None,
    *,
    command: list[str] | None = None,
    popen: Callable = subprocess.Popen,
    is_alive: Callable[[int], bool] = is_process_alive,
    probe_fn: Callable[[str, int], bool] = probe,
    port_busy: Callable[[str, int], bool] = port_in_use,
    lan_ip: Callable[[], str | None] = guess_lan_ip,
    sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
    timeout: float = START_TIMEOUT,
) -> Outcome:
    env = os.environ if environ is None else environ
    load_env_file(paths.env_file, env)

    try:
        settings = _settings(env)
    except ValueError as error:
        return Outcome(EXIT_USAGE, f"Configuration error: {error}")

    from backend.utils.settings import startup_problem

    problem = startup_problem(settings)

    if problem is not None:
        return Outcome(EXIT_USAGE, f"Configuration error: {problem}")

    state = get_status(paths, env, is_alive=is_alive, probe_fn=probe_fn)

    if state.kind == "running":
        return Outcome(
            EXIT_OK,
            f"The Excelence server is already running (PID {state.pid}).\n"
            f"{_addresses(state.host, state.port, lan_ip)}",
        )

    if state.kind == "unresponsive":
        return Outcome(
            EXIT_FAILED,
            f"A server process (PID {state.pid}) exists but is not answering. "
            "If it is not just starting, run: excelence-server stop",
        )

    if state.kind == "stale":
        remove_pid_file(paths)

    if port_busy(settings.host, settings.port):
        return Outcome(
            EXIT_FAILED,
            f"Port {settings.port} is already in use by another program. Choose another port "
            f"(EXCELENCE_PORT in {paths.env_file}) or close the program that uses it.",
        )

    try:
        paths.run_dir.mkdir(parents=True, exist_ok=True)
        paths.logs_dir.mkdir(parents=True, exist_ok=True)
        paths.stop_file.unlink(missing_ok=True)
        _rotate_out_file(paths)
        out = open(paths.out_file, "ab")
    except OSError as error:
        return Outcome(EXIT_FAILED, f"Could not prepare the server's folders: {error}")

    cmd = command or build_command(bool(getattr(sys, "frozen", False)), sys.executable, paths.root)
    child_env = {**os.environ, **env}

    try:
        process = popen(
            cmd,
            cwd=str(paths.root),
            stdin=subprocess.DEVNULL,
            stdout=out,
            stderr=subprocess.STDOUT,
            env=child_env,
            close_fds=True,
            **spawn_flags(),
        )
    except OSError as error:
        return Outcome(EXIT_FAILED, f"Could not start the server: {error}")
    finally:
        out.close()

    deadline = clock() + timeout

    while clock() < deadline:
        code = process.poll()

        if code is not None:
            lines = tail_lines(paths.out_file, 15)
            detail = ("\n" + "\n".join(lines)) if lines else ""
            return Outcome(EXIT_FAILED, f"The server stopped right after starting (exit code {code}).{detail}")

        info = read_pid_file(paths)

        if info is not None and probe_fn(settings.host, settings.port):
            return Outcome(
                EXIT_OK,
                f"The Excelence server is running in the background (PID {info.pid}).\n"
                f"{_addresses(settings.host, settings.port, lan_ip)}\n"
                f"Log: {paths.log_file}\n"
                "It keeps running if you close this window. Stop it with: excelence-server stop",
            )

        sleep(0.25)

    return Outcome(
        EXIT_FAILED,
        f"The server did not answer within {int(timeout)} seconds. It may still be starting: run "
        f"'excelence-server status' in a moment, or read {paths.log_file}",
    )


def stop(
    paths: ServicePaths,
    *,
    is_alive: Callable[[int], bool] = is_process_alive,
    kill: Callable[[int], None] = force_kill,
    sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
    timeout: float = STOP_TIMEOUT,
) -> Outcome:
    info = read_pid_file(paths)

    if info is None:
        return Outcome(EXIT_OK, "The Excelence server is not running.")

    if not is_alive(info.pid):
        remove_pid_file(paths)
        paths.stop_file.unlink(missing_ok=True)
        return Outcome(EXIT_OK, "The Excelence server was not running (removed a leftover PID file).")

    try:
        paths.run_dir.mkdir(parents=True, exist_ok=True)
        paths.stop_file.write_text("stop", encoding="utf-8")
    except OSError as error:
        return Outcome(EXIT_FAILED, f"Could not ask the server to stop: {error}")

    def wait_until_gone(seconds: float) -> bool:
        deadline = clock() + seconds

        while clock() < deadline:
            if not is_alive(info.pid):
                return True

            sleep(0.2)

        return not is_alive(info.pid)

    if wait_until_gone(timeout):
        paths.stop_file.unlink(missing_ok=True)
        remove_pid_file(paths)
        return Outcome(EXIT_OK, "The Excelence server stopped. Open documents were saved first.")

    kill(info.pid)
    gone = wait_until_gone(5.0)
    paths.stop_file.unlink(missing_ok=True)

    if gone:
        remove_pid_file(paths)
        return Outcome(
            EXIT_OK,
            f"The server did not stop in {int(timeout)} seconds and was ended by force. "
            "Changes made since the last save may be lost.",
        )

    return Outcome(EXIT_FAILED, f"Could not stop the server (PID {info.pid}). End it in Task Manager.")


def restart(paths: ServicePaths, environ: MutableMapping[str, str] | None = None, **options) -> Outcome:
    stopped = stop(paths)

    if stopped.code != EXIT_OK:
        return stopped

    started = start(paths, environ, **options)
    return Outcome(started.code, f"{stopped.message}\n{started.message}")


# ----------------------------------------------------------------------
# Start at Windows log-on
# ----------------------------------------------------------------------

def autostart_command(paths: ServicePaths, frozen: bool | None = None, executable: str | None = None) -> str:
    is_frozen = bool(getattr(sys, "frozen", False)) if frozen is None else frozen
    exe = sys.executable if executable is None else executable

    if is_frozen:
        return f'"{exe}" start'

    return f'"{exe}" "{paths.root / "server_entry.py"}" start'


def _registry(winreg_module):
    if winreg_module is not None:
        return winreg_module

    if os.name != "nt":
        return None

    import winreg

    return winreg


_NOT_WINDOWS = "Starting at log-on is only available on Windows."


def autostart_enable(paths: ServicePaths, winreg_module=None, command: str | None = None) -> Outcome:
    registry = _registry(winreg_module)

    if registry is None:
        return Outcome(EXIT_USAGE, _NOT_WINDOWS)

    value = command or autostart_command(paths)

    try:
        with registry.OpenKey(registry.HKEY_CURRENT_USER, RUN_KEY, 0, registry.KEY_SET_VALUE) as key:
            registry.SetValueEx(key, AUTOSTART_NAME, 0, registry.REG_SZ, value)
    except OSError as error:
        return Outcome(EXIT_FAILED, f"Could not turn on starting at log-on: {error}")

    return Outcome(
        EXIT_OK,
        "The server will start in the background when you log in to Windows.\n"
        f"Settings are read from {paths.env_file}.",
    )


def autostart_disable(paths: ServicePaths, winreg_module=None) -> Outcome:
    registry = _registry(winreg_module)

    if registry is None:
        return Outcome(EXIT_USAGE, _NOT_WINDOWS)

    try:
        with registry.OpenKey(registry.HKEY_CURRENT_USER, RUN_KEY, 0, registry.KEY_SET_VALUE) as key:
            registry.DeleteValue(key, AUTOSTART_NAME)
    except FileNotFoundError:
        return Outcome(EXIT_OK, "Starting at log-on was already off.")
    except OSError as error:
        return Outcome(EXIT_FAILED, f"Could not turn off starting at log-on: {error}")

    return Outcome(EXIT_OK, "The server will no longer start when you log in.")


def autostart_status(paths: ServicePaths, winreg_module=None) -> Outcome:
    registry = _registry(winreg_module)

    if registry is None:
        return Outcome(EXIT_USAGE, _NOT_WINDOWS)

    try:
        with registry.OpenKey(registry.HKEY_CURRENT_USER, RUN_KEY, 0, registry.KEY_READ) as key:
            value, _ = registry.QueryValueEx(key, AUTOSTART_NAME)
    except FileNotFoundError:
        return Outcome(EXIT_NOT_RUNNING, "Starting at log-on is off.")
    except OSError as error:
        return Outcome(EXIT_FAILED, f"Could not read the log-on setting: {error}")

    return Outcome(EXIT_OK, f"Starting at log-on is on: {value}")


# ----------------------------------------------------------------------
# Start when Windows starts (before anyone signs in)
# ----------------------------------------------------------------------

BOOT_TASK_NAME = "Excelence Server"


def _is_admin() -> bool:
    try:
        import ctypes

        return bool(ctypes.windll.shell32.IsUserAnAdmin())  # type: ignore[attr-defined]
    except Exception:
        return False


def _run_schtasks(arguments: list[str]) -> tuple[int, str]:
    import subprocess

    flags = 0x08000000 if os.name == "nt" else 0  # CREATE_NO_WINDOW

    try:
        result = subprocess.run(
            ["schtasks", *arguments],
            capture_output=True,
            text=True,
            timeout=30,
            creationflags=flags,
        )
    except (OSError, subprocess.SubprocessError) as error:
        return 1, str(error)

    return result.returncode, ((result.stdout or "") + (result.stderr or "")).strip()


def boot_task_xml(paths: ServicePaths, frozen: bool | None = None, executable: str | None = None) -> str:
    """The scheduled task that runs the server at boot.

    It runs ``run`` (the server itself) as the SYSTEM account, with no time
    limit (the default of 72 hours would end the server), not stopped on
    battery, and restarted up to 3 times if it fails. A 30 second delay lets
    the network come up first.
    """
    from xml.sax.saxutils import escape

    is_frozen = bool(getattr(sys, "frozen", False)) if frozen is None else frozen
    exe = sys.executable if executable is None else executable

    if is_frozen:
        command, arguments = exe, "run"
    else:
        command, arguments = exe, f'"{paths.root / "server_entry.py"}" run'

    return (
        '<?xml version="1.0" encoding="UTF-16"?>\n'
        '<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">\n'
        "  <RegistrationInfo><Description>Starts the Excelence server when Windows starts.</Description></RegistrationInfo>\n"
        "  <Triggers><BootTrigger><Enabled>true</Enabled><Delay>PT30S</Delay></BootTrigger></Triggers>\n"
        '  <Principals><Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>\n'
        "  <Settings>\n"
        "    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>\n"
        "    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>\n"
        "    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>\n"
        "    <StartWhenAvailable>true</StartWhenAvailable>\n"
        "    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>\n"
        "    <RestartOnFailure><Interval>PT1M</Interval><Count>3</Count></RestartOnFailure>\n"
        "    <Enabled>true</Enabled>\n"
        "  </Settings>\n"
        '  <Actions Context="Author"><Exec>'
        f"<Command>{escape(str(command))}</Command>"
        f"<Arguments>{escape(arguments)}</Arguments>"
        f"<WorkingDirectory>{escape(str(paths.root))}</WorkingDirectory>"
        "</Exec></Actions>\n"
        "</Task>\n"
    )


_NOT_WINDOWS_BOOT = "Starting at boot is only available on Windows."
_NEEDS_ADMIN = (
    "This needs administrator rights. Open PowerShell with \"Run as administrator\" "
    "and run the same command again."
)


def autostart_boot_enable(
    paths: ServicePaths,
    run: Callable[[list[str]], tuple[int, str]] | None = None,
    admin: bool | None = None,
    windows: bool | None = None,
    xml: str | None = None,
) -> Outcome:
    if not (os.name == "nt" if windows is None else windows):
        return Outcome(EXIT_USAGE, _NOT_WINDOWS_BOOT)

    if not (_is_admin() if admin is None else admin):
        return Outcome(EXIT_FAILED, _NEEDS_ADMIN)

    runner = run or _run_schtasks
    definition = xml or boot_task_xml(paths)

    import tempfile

    handle = tempfile.NamedTemporaryFile("w", suffix=".xml", delete=False, encoding="utf-16")

    try:
        with handle:
            handle.write(definition)

        code, output = runner(["/Create", "/TN", BOOT_TASK_NAME, "/XML", handle.name, "/F"])
    finally:
        try:
            Path(handle.name).unlink()
        except OSError:
            pass

    if code != 0:
        return Outcome(EXIT_FAILED, f"Could not turn on starting at boot: {output or 'schtasks failed'}")

    message = (
        "The server will start when Windows starts, before anyone signs in "
        f'(task "{BOOT_TASK_NAME}", running as the SYSTEM account).\n'
        f"Settings are read from {paths.env_file}."
    )

    if not paths.env_file.exists():
        message += "\nWarning: that settings file does not exist yet, and the server will not start without an access token. Run: excelence-server setup"

    return Outcome(EXIT_OK, message)


def autostart_boot_disable(
    paths: ServicePaths,
    run: Callable[[list[str]], tuple[int, str]] | None = None,
    admin: bool | None = None,
    windows: bool | None = None,
) -> Outcome:
    if not (os.name == "nt" if windows is None else windows):
        return Outcome(EXIT_USAGE, _NOT_WINDOWS_BOOT)

    runner = run or _run_schtasks
    code, _ = runner(["/Query", "/TN", BOOT_TASK_NAME])

    if code != 0:
        return Outcome(EXIT_OK, "Starting at boot was already off.")

    if not (_is_admin() if admin is None else admin):
        return Outcome(EXIT_FAILED, _NEEDS_ADMIN)

    code, output = runner(["/Delete", "/TN", BOOT_TASK_NAME, "/F"])

    if code != 0:
        return Outcome(EXIT_FAILED, f"Could not turn off starting at boot: {output or 'schtasks failed'}")

    return Outcome(EXIT_OK, "The server will no longer start when Windows starts.")


def autostart_boot_status(
    paths: ServicePaths,
    run: Callable[[list[str]], tuple[int, str]] | None = None,
    windows: bool | None = None,
) -> Outcome:
    if not (os.name == "nt" if windows is None else windows):
        return Outcome(EXIT_USAGE, _NOT_WINDOWS_BOOT)

    code, _ = (run or _run_schtasks)(["/Query", "/TN", BOOT_TASK_NAME])

    if code == 0:
        return Outcome(EXIT_OK, f'Starting at boot is on (task "{BOOT_TASK_NAME}").')

    return Outcome(EXIT_NOT_RUNNING, "Starting at boot is off (or this account cannot see the task).")
