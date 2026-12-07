"""Start when Windows starts, before anyone signs in (requirements I).

The scheduled-task program (schtasks) and the administrator check are faked,
so the logic is tested on any system; the real task is checked by hand with
the list in docs/BACKGROUND_SERVER.md.
"""

import contextlib
import io
import os
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

from backend import service_cli
from backend import service_control as sc

NAMESPACE = {"t": "http://schemas.microsoft.com/windows/2004/02/mit/task"}


def paths_in(folder):
    root = Path(folder)
    return sc.ServicePaths(root=root, logs_dir=root / "logs")


class FakeSchtasks:
    """Remembers the task like Task Scheduler would, and what it was asked."""

    def __init__(self, exists=False, fail_create=False):
        self.exists = exists
        self.fail_create = fail_create
        self.calls = []
        self.created_xml = None

    def __call__(self, arguments):
        self.calls.append(list(arguments))
        verb = arguments[0]

        if verb == "/Query":
            return (0, "TaskName ...") if self.exists else (1, "ERROR: not found")

        if verb == "/Create":
            if self.fail_create:
                return 1, "ERROR: Access is denied."

            xml_path = arguments[arguments.index("/XML") + 1]
            self.created_xml = Path(xml_path).read_text(encoding="utf-16")
            self.xml_path = xml_path
            self.exists = True
            return 0, "SUCCESS"

        if verb == "/Delete":
            self.exists = False
            return 0, "SUCCESS"

        raise AssertionError(arguments)


# ---- the task definition ----

def test_the_task_runs_the_packaged_server_at_boot_with_no_time_limit():
    with tempfile.TemporaryDirectory() as folder:
        paths = paths_in(folder)
        xml = sc.boot_task_xml(paths, frozen=True, executable=r"C:\Excel & Co\excelence-server.exe")
        root = ET.fromstring(xml.split("?>", 1)[1])

        assert root.find(".//t:BootTrigger/t:Enabled", NAMESPACE).text == "true"
        assert root.find(".//t:BootTrigger/t:Delay", NAMESPACE).text == "PT30S"
        assert root.find(".//t:Principal/t:UserId", NAMESPACE).text == "S-1-5-18"
        assert root.find(".//t:Settings/t:ExecutionTimeLimit", NAMESPACE).text == "PT0S"
        assert root.find(".//t:Settings/t:StopIfGoingOnBatteries", NAMESPACE).text == "false"
        assert root.find(".//t:Settings/t:DisallowStartIfOnBatteries", NAMESPACE).text == "false"
        assert root.find(".//t:Settings/t:MultipleInstancesPolicy", NAMESPACE).text == "IgnoreNew"
        assert root.find(".//t:Exec/t:Command", NAMESPACE).text == r"C:\Excel & Co\excelence-server.exe"
        assert root.find(".//t:Exec/t:Arguments", NAMESPACE).text == "run"
        assert root.find(".//t:Exec/t:WorkingDirectory", NAMESPACE).text == str(paths.root)


def test_in_development_the_task_runs_server_entry_through_python():
    with tempfile.TemporaryDirectory() as folder:
        paths = paths_in(folder)
        xml = sc.boot_task_xml(paths, frozen=False, executable=r"C:\Python\python.exe")
        root = ET.fromstring(xml.split("?>", 1)[1])
        arguments = root.find(".//t:Exec/t:Arguments", NAMESPACE).text

        assert arguments.startswith('"') and arguments.endswith('server_entry.py" run')


# ---- turning it on ----

def test_on_creates_the_task_from_a_temporary_file_that_is_then_removed():
    with tempfile.TemporaryDirectory() as folder:
        fake = FakeSchtasks()
        outcome = sc.autostart_boot_enable(paths_in(folder), run=fake, admin=True, windows=True)

        assert outcome.code == sc.EXIT_OK
        assert "before anyone signs in" in outcome.message
        assert fake.calls[0][:4] == ["/Create", "/TN", sc.BOOT_TASK_NAME, "/XML"]
        assert fake.calls[0][-1] == "/F"
        assert "BootTrigger" in fake.created_xml
        assert not Path(fake.xml_path).exists()


def test_on_twice_replaces_the_task_instead_of_adding_a_second():
    with tempfile.TemporaryDirectory() as folder:
        fake = FakeSchtasks()
        sc.autostart_boot_enable(paths_in(folder), run=fake, admin=True, windows=True)
        sc.autostart_boot_enable(paths_in(folder), run=fake, admin=True, windows=True)

        assert [call for call in fake.calls if call[0] == "/Create"].__len__() == 2
        assert all("/F" in call for call in fake.calls if call[0] == "/Create")  # /F overwrites the same name
        assert fake.exists


def test_on_without_administrator_rights_changes_nothing_and_says_how():
    with tempfile.TemporaryDirectory() as folder:
        fake = FakeSchtasks()
        outcome = sc.autostart_boot_enable(paths_in(folder), run=fake, admin=False, windows=True)

        assert outcome.code == sc.EXIT_FAILED
        assert "administrator" in outcome.message
        assert fake.calls == []


def test_on_reports_a_failure_from_windows_without_claiming_success():
    with tempfile.TemporaryDirectory() as folder:
        fake = FakeSchtasks(fail_create=True)
        outcome = sc.autostart_boot_enable(paths_in(folder), run=fake, admin=True, windows=True)

        assert outcome.code == sc.EXIT_FAILED
        assert "Access is denied" in outcome.message
        assert not fake.exists


def test_on_warns_when_there_is_no_settings_file_yet():
    with tempfile.TemporaryDirectory() as folder:
        paths = paths_in(folder)
        warned = sc.autostart_boot_enable(paths, run=FakeSchtasks(), admin=True, windows=True)
        paths.env_file.write_text("EXCELENCE_ACCESS_TOKEN=abc\n")
        quiet = sc.autostart_boot_enable(paths, run=FakeSchtasks(), admin=True, windows=True)

        assert warned.code == sc.EXIT_OK and "setup" in warned.message
        assert "Warning" not in quiet.message


# ---- turning it off and status ----

def test_off_removes_the_task_and_off_again_is_not_an_error():
    with tempfile.TemporaryDirectory() as folder:
        paths = paths_in(folder)
        fake = FakeSchtasks(exists=True)

        assert sc.autostart_boot_disable(paths, run=fake, admin=True, windows=True).code == sc.EXIT_OK
        assert not fake.exists

        again = sc.autostart_boot_disable(paths, run=fake, admin=False, windows=True)
        assert again.code == sc.EXIT_OK and "already off" in again.message


def test_off_without_administrator_rights_leaves_the_task():
    with tempfile.TemporaryDirectory() as folder:
        fake = FakeSchtasks(exists=True)
        outcome = sc.autostart_boot_disable(paths_in(folder), run=fake, admin=False, windows=True)

        assert outcome.code == sc.EXIT_FAILED and "administrator" in outcome.message
        assert fake.exists


def test_status_says_on_or_off():
    with tempfile.TemporaryDirectory() as folder:
        paths = paths_in(folder)

        on = sc.autostart_boot_status(paths, run=FakeSchtasks(exists=True), windows=True)
        off = sc.autostart_boot_status(paths, run=FakeSchtasks(exists=False), windows=True)

        assert on.code == sc.EXIT_OK and "is on" in on.message
        assert off.code == sc.EXIT_NOT_RUNNING and "is off" in off.message


def test_everything_refuses_politely_off_windows():
    with tempfile.TemporaryDirectory() as folder:
        paths = paths_in(folder)
        fake = FakeSchtasks()

        for outcome in (
            sc.autostart_boot_enable(paths, run=fake, admin=True, windows=False),
            sc.autostart_boot_disable(paths, run=fake, admin=True, windows=False),
            sc.autostart_boot_status(paths, run=fake, windows=False),
        ):
            assert outcome.code == sc.EXIT_USAGE and "Windows" in outcome.message

        assert fake.calls == []


# ---- the command line ----

def run_cli(arguments, folder):
    out, err = io.StringIO(), io.StringIO()

    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        code = service_cli.main(arguments, paths=paths_in(folder))

    return code, out.getvalue(), err.getvalue()


def test_autostart_options_are_checked():
    with tempfile.TemporaryDirectory() as folder:
        for arguments in (["autostart"], ["autostart", "maybe"], ["autostart", "on", "--now"],
                          ["autostart", "on", "--at-boot", "x"], ["autostart", "status", "--at-boot"]):
            code, _, err = run_cli(arguments, folder)

            assert code == sc.EXIT_USAGE and "Usage" in err, arguments


def test_autostart_at_boot_is_routed_to_the_boot_task():
    calls = []
    real = (sc.autostart_boot_enable, sc.autostart_boot_disable, sc.autostart_enable, sc.autostart_disable)

    sc.autostart_boot_enable = lambda where: (calls.append("boot-on"), sc.Outcome(0, "x"))[1]
    sc.autostart_boot_disable = lambda where: (calls.append("boot-off"), sc.Outcome(0, "x"))[1]
    sc.autostart_enable = lambda where: (calls.append("logon-on"), sc.Outcome(0, "x"))[1]
    sc.autostart_disable = lambda where: (calls.append("logon-off"), sc.Outcome(0, "x"))[1]

    try:
        with tempfile.TemporaryDirectory() as folder:
            for arguments in (["autostart", "on", "--at-boot"], ["autostart", "off", "--at-boot"],
                              ["autostart", "on"], ["autostart", "off"]):
                assert run_cli(arguments, folder)[0] == 0
    finally:
        (sc.autostart_boot_enable, sc.autostart_boot_disable, sc.autostart_enable, sc.autostart_disable) = real

    assert calls == ["boot-on", "boot-off", "logon-on", "logon-off"]


def test_autostart_status_reports_both_kinds():
    real = (sc.autostart_status, sc.autostart_boot_status)
    sc.autostart_status = lambda where: sc.Outcome(sc.EXIT_NOT_RUNNING, "Starting at log-on is off.")
    sc.autostart_boot_status = lambda where: sc.Outcome(sc.EXIT_OK, "Starting at boot is on.")

    try:
        with tempfile.TemporaryDirectory() as folder:
            code, out, _ = run_cli(["autostart", "status"], folder)
    finally:
        sc.autostart_status, sc.autostart_boot_status = real

    assert code == 0 and "log-on is off" in out and "boot is on" in out
