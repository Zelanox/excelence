"""Command-line front end for running the server in the background.

    excelence-server               run in this window (as before)
    excelence-server run           same
    excelence-server start         run in the background
    excelence-server stop
    excelence-server restart
    excelence-server status        exit code 0 when running, 1 when not
    excelence-server logs [--lines N]
    excelence-server autostart on | off | status [--at-boot]
    excelence-server setup         set the access token and port (start here)
    excelence-server discover      look for servers on the network (tests "Find server")
    excelence-server publish-update --version 1.2.0 --build 7 [--notes TEXT]
                                    [--minimum-build N] [--windows ZIP] [--android APK]
    excelence-server update-status show what clients would be offered
    excelence-server config        create the settings file
    excelence-server config show   show the settings and the address for the app
    excelence-server config set <token|port|host|documents> <value>
    excelence-server config unset <name>
    excelence-server config token  make a new random access token

During development the same commands work as
``python server_entry.py <command>``.
"""

from __future__ import annotations

import sys
from collections.abc import Callable

from backend import service_control as control

USAGE = """\
Usage: excelence-server [command]

  (none), run         run the server in this window
  start               run the server in the background
  stop                stop the background server (open documents are saved)
  restart             stop, then start
  status              show whether it is running (exit code 0 = running)
  logs [--lines N]    show the end of the server log (default 40 lines)
  autostart on|off|status
                      start the server when you log in to Windows
  autostart on|off --at-boot
                      start it when Windows starts, before anyone signs in
                      (needs an administrator PowerShell)
  discover            look for servers on the network the way the app's Find server does
  publish-update      publish a new client for the apps to install (see docs/UPDATES.md)
  update-status       show which update the apps are offered
  setup               ask for the access token and port, save them, and show
                      what to type into the app (run this first)
  config              create the settings file (excelence.env)
  config show         show the settings and the address for the app
  config set NAME VALUE   change one setting: token, port, host, documents, updates
  config unset NAME   remove one setting
  config token        replace the access token with a new random one
  help                show this text
"""


def _foreground() -> int:
    from backend.run_server import main as run_main

    return run_main([])


def _emit(outcome: control.Outcome) -> int:
    stream = sys.stdout if outcome.code in (control.EXIT_OK, control.EXIT_NOT_RUNNING) else sys.stderr
    print(outcome.message, file=stream)
    return outcome.code


def _publish_update(rest: list[str], where: control.ServicePaths) -> int:
    """``excelence-server publish-update``: see docs/UPDATES.md."""
    import argparse
    from pathlib import Path

    from backend import updates

    class _Quiet(argparse.ArgumentParser):
        def error(self, message):  # report through our own exit code, never exit()
            raise ValueError(message)

    parser = _Quiet(prog="excelence-server publish-update", add_help=False)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--notes", default="")
    parser.add_argument("--minimum-build", dest="minimum_build", default=None)
    parser.add_argument("--windows", default=None)
    parser.add_argument("--android", default=None)

    try:
        options = parser.parse_args(rest)
    except ValueError as error:
        print(f"{error}\nUsage: excelence-server publish-update --version 1.2.0 --build 7 "
              "[--notes TEXT] [--minimum-build N] [--windows ZIP] [--android APK]", file=sys.stderr)
        return control.EXIT_USAGE

    folder = updates.updates_dir(where.root)
    packages = {
        "windows": Path(options.windows) if options.windows else None,
        "android": Path(options.android) if options.android else None,
    }

    try:
        written = updates.publish(
            folder,
            version=options.version,
            build=options.build,
            notes=options.notes,
            packages=packages,
            minimum_build=options.minimum_build,
        )
    except updates.UpdateError as error:
        print(f"Nothing was published. {error}", file=sys.stderr)
        return control.EXIT_FAILED

    for platform, entry in written.items():
        print(f"Published {platform}: version {entry['version']} (build {entry['build']}), "
              f"{entry['size']:,} bytes, SHA-256 {entry['sha256']}")

    print(f"Folder: {folder}\nThe apps offer it the next time they check. The server does not need a restart.")
    return control.EXIT_OK


def _update_status(where: control.ServicePaths) -> int:
    from backend import updates

    try:
        print(updates.describe(updates.updates_dir(where.root)))
    except updates.UpdateError as error:
        print(error, file=sys.stderr)
        return control.EXIT_FAILED

    return control.EXIT_OK


def main(
    argv: list[str] | None = None,
    *,
    paths: control.ServicePaths | None = None,
    foreground: Callable[[], int] = _foreground,
) -> int:
    arguments = list(sys.argv[1:] if argv is None else argv)
    command = arguments[0].lower() if arguments else "run"
    rest = arguments[1:]
    where = paths or control.default_paths()

    if command in ("help", "-h", "--help"):
        print(USAGE)
        return control.EXIT_OK

    if command == "run":
        return foreground()

    if command == "start":
        return _emit(control.start(where))

    if command == "stop":
        return _emit(control.stop(where))

    if command == "restart":
        return _emit(control.restart(where))

    if command == "status":
        try:
            state = control.get_status(where)
        except ValueError as error:
            print(f"Configuration error: {error}", file=sys.stderr)
            return control.EXIT_USAGE

        print(control.format_status(state, where))
        return control.EXIT_OK if state.kind == "running" else control.EXIT_NOT_RUNNING

    if command == "logs":
        count = 40

        if rest:
            if len(rest) == 2 and rest[0] == "--lines" and rest[1].isdigit():
                count = int(rest[1])
            else:
                print("Usage: excelence-server logs [--lines N]", file=sys.stderr)
                return control.EXIT_USAGE

        lines = control.tail_lines(where.log_file, count)

        if not lines:
            print(f"No log yet: {where.log_file}")
            return control.EXIT_OK

        print("\n".join(lines))
        return control.EXIT_OK

    if command == "autostart":
        choice = rest[0].lower() if rest else ""
        flags = [item.lower() for item in rest[1:]]
        at_boot = flags == ["--at-boot"]

        if choice in ("on", "off", "status") and (flags and not at_boot):
            choice = ""

        if choice == "on":
            return _emit(control.autostart_boot_enable(where) if at_boot else control.autostart_enable(where))

        if choice == "off":
            return _emit(control.autostart_boot_disable(where) if at_boot else control.autostart_disable(where))

        if choice == "status" and not at_boot:
            logon = control.autostart_status(where)
            boot = control.autostart_boot_status(where)
            if logon.code == control.EXIT_USAGE and boot.code == control.EXIT_USAGE:
                return _emit(logon)

            on = control.EXIT_OK in (logon.code, boot.code)
            return _emit(control.Outcome(control.EXIT_OK if on else control.EXIT_NOT_RUNNING,
                                         f"{logon.message}\n{boot.message}"))

        print("Usage: excelence-server autostart on|off [--at-boot]  or  autostart status", file=sys.stderr)
        return control.EXIT_USAGE

    if command == "discover":
        return _emit(control.run_discover(where))

    if command == "publish-update":
        return _publish_update(rest, where)

    if command == "update-status":
        return _update_status(where)

    if command == "setup":
        return _emit(control.run_setup(where))

    if command == "config":
        action = rest[0].lower() if rest else ""

        if not rest:
            return _emit(control.init_config(where))

        if action == "show" and len(rest) == 1:
            return _emit(control.show_config(where))

        if action == "token" and len(rest) == 1:
            return _emit(control.new_token(where))

        if action == "set" and len(rest) >= 3:
            return _emit(control.set_config_value(where, rest[1], " ".join(rest[2:])))

        if action == "unset" and len(rest) == 2:
            return _emit(control.set_config_value(where, rest[1], None))

        print("Usage: excelence-server config [show | token | set NAME VALUE | unset NAME]", file=sys.stderr)
        return control.EXIT_USAGE

    print(f"Unknown command: {arguments[0]}\n", file=sys.stderr)
    print(USAGE, file=sys.stderr)
    return control.EXIT_USAGE


if __name__ == "__main__":
    raise SystemExit(main())
