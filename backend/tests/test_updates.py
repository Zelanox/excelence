"""Client updates served by the server, phase 1 (requirements H): publishing,
the manifest, the command, and the two routes.

The module and the command need no web framework and always run. The route
tests need FastAPI; without it each passes vacuously, like test_save_route.
"""

import contextlib
import io
import json
import os
import tempfile
import zipfile
from pathlib import Path

from backend import service_cli
from backend import service_control as sc
from backend import updates

try:
    from fastapi.testclient import TestClient
    from backend.api import updates as updates_api
    from backend.main import app
    AVAILABLE = True
except ImportError:
    AVAILABLE = False


# ---- helpers ----

def make_zip(path, files=None):
    path = Path(path)

    with zipfile.ZipFile(path, "w") as archive:
        for name, text in (files or {"excelence.exe": "program"}).items():
            archive.writestr(name, text)

    return path


def make_apk(path):
    return make_zip(path, {"AndroidManifest.xml": "x", "classes.dex": "y"})


def publish(folder, source, build=2, version="1.2.0", **extra):
    packages = extra.pop("packages", None) or {
        "windows": make_zip(Path(source) / f"win{build}.zip", {"excelence.exe": f"build {build}"}),
    }
    return updates.publish(Path(folder) / "updates", version=version, build=build, packages=packages, **extra)


def fails(action, fragment=""):
    try:
        action()
    except updates.UpdateError as error:
        assert fragment in str(error), str(error)
        return str(error)

    raise AssertionError("expected UpdateError")


def folder_files(folder):
    return sorted(path.name for path in (Path(folder) / "updates").iterdir())


# ---- publishing: the happy path ----

def test_publish_writes_the_package_and_a_manifest():
    with tempfile.TemporaryDirectory() as folder:
        written = publish(folder, folder, notes="Faster sorting", minimum_build=1)
        entry = written["windows"]

        assert entry["version"] == "1.2.0" and entry["build"] == 2 and entry["notes"] == "Faster sorting"
        assert entry["file"] == "excelence-windows-1.2.0+2.zip"
        assert entry["minimum_build"] == 1

        manifest = updates.read_manifest(Path(folder) / "updates")
        stored = manifest["platforms"]["windows"]
        package = Path(folder) / "updates" / stored["file"]

        assert stored["size"] == package.stat().st_size
        assert stored["sha256"] == updates.sha256_of(package)
        assert len(stored["sha256"]) == 64
        assert folder_files(folder) == ["excelence-windows-1.2.0+2.zip", "manifest.json"]


def test_both_platforms_can_be_published_together():
    with tempfile.TemporaryDirectory() as folder:
        publish(folder, folder, packages={
            "windows": make_zip(Path(folder) / "w.zip"),
            "android": make_apk(Path(folder) / "a.apk"),
        })
        manifest = updates.read_manifest(Path(folder) / "updates")

        assert set(manifest["platforms"]) == {"windows", "android"}
        assert manifest["platforms"]["android"]["file"].endswith(".apk")


def test_publishing_one_platform_leaves_the_other_alone():
    with tempfile.TemporaryDirectory() as folder:
        publish(folder, folder, build=2, packages={"android": make_apk(Path(folder) / "a.apk")})
        publish(folder, folder, build=5, version="1.3.0")
        manifest = updates.read_manifest(Path(folder) / "updates")

        assert manifest["platforms"]["android"]["build"] == 2
        assert manifest["platforms"]["windows"]["build"] == 5


def test_two_updates_in_a_row_the_newer_replaces_and_the_old_package_goes():
    with tempfile.TemporaryDirectory() as folder:
        publish(folder, folder, build=2)
        publish(folder, folder, build=3, version="1.2.1")
        manifest = updates.read_manifest(Path(folder) / "updates")

        assert manifest["platforms"]["windows"]["build"] == 3
        assert folder_files(folder) == ["excelence-windows-1.2.1+3.zip", "manifest.json"]


def test_publishing_never_changes_the_source_package():
    with tempfile.TemporaryDirectory() as folder:
        source = make_zip(Path(folder) / "w.zip")
        before = updates.sha256_of(source)
        updates.publish(Path(folder) / "u", version="1.0.1", build=2, packages={"windows": source})

        assert source.exists() and updates.sha256_of(source) == before


# ---- publishing: refusals leave nothing behind ----

def test_a_build_that_is_not_newer_is_refused_and_changes_nothing():
    with tempfile.TemporaryDirectory() as folder:
        publish(folder, folder, build=5)
        before = (Path(folder) / "updates" / "manifest.json").read_text()

        for build in (5, 4, 1):
            fails(lambda: publish(folder, folder, build=build, version="9.9.9"), "not newer")

        assert (Path(folder) / "updates" / "manifest.json").read_text() == before
        assert folder_files(folder) == ["excelence-windows-1.2.0+5.zip", "manifest.json"]


def test_bad_versions_and_builds_are_refused():
    with tempfile.TemporaryDirectory() as folder:
        for version in ("", "1.2", "v1.2.0", "1.2.0-beta", "1.2.x", "1.2.0.1", " "):
            fails(lambda: publish(folder, folder, version=version), "version")

        for build in (0, -1, "abc", "", "1.5", True, 3_000_000_000):
            fails(lambda: publish(folder, folder, build=build), "build")

        assert not (Path(folder) / "updates").exists() or folder_files(folder) == []


def test_minimum_build_cannot_exceed_the_build():
    with tempfile.TemporaryDirectory() as folder:
        fails(lambda: publish(folder, folder, build=3, minimum_build=4), "minimum build")
        fails(lambda: publish(folder, folder, build=3, minimum_build=0), "minimum build")


def test_notes_have_a_length_limit():
    with tempfile.TemporaryDirectory() as folder:
        fails(lambda: publish(folder, folder, notes="x" * 2001), "too long")
        assert publish(folder, folder, notes="x" * 2000)["windows"]["notes"] == "x" * 2000


def test_a_publish_needs_at_least_one_package():
    with tempfile.TemporaryDirectory() as folder:
        fails(lambda: publish(folder, folder, packages={"windows": None, "android": None}), "at least one")
        fails(lambda: publish(folder, folder, packages={"linux": Path(folder)}), "Unknown platform")


def test_bad_packages_are_refused():
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        missing = root / "nope.zip"
        empty = root / "empty.zip"
        empty.write_bytes(b"")
        fake = root / "fake.zip"
        fake.write_bytes(b"this is not a zip file")
        wrong_kind = make_zip(root / "app.apk")  # a zip, but no AndroidManifest.xml
        renamed = make_zip(root / "w.exe")

        fails(lambda: publish(folder, folder, packages={"windows": missing}), "not found")
        fails(lambda: publish(folder, folder, packages={"windows": empty}), "empty")
        fails(lambda: publish(folder, folder, packages={"windows": fake}), "not a valid")
        fails(lambda: publish(folder, folder, packages={"android": wrong_kind}), "Android")
        fails(lambda: publish(folder, folder, packages={"windows": renamed}), ".zip")
        fails(lambda: publish(folder, folder, packages={"android": make_zip(root / "x.zip")}), ".apk")
        fails(lambda: publish(folder, folder, packages={"windows": root}), "not found")  # a folder

        assert not (root / "updates").exists() or folder_files(folder) == []


def test_one_bad_package_stops_the_whole_publish():
    with tempfile.TemporaryDirectory() as folder:
        good = make_zip(Path(folder) / "w.zip")
        bad = Path(folder) / "a.apk"
        bad.write_bytes(b"junk")
        fails(lambda: updates.publish(Path(folder) / "u", version="1.0.0", build=1,
                                      packages={"windows": good, "android": bad}))

        assert not (Path(folder) / "u").exists()


def test_a_failed_copy_leaves_no_partial_file_and_keeps_the_old_update():
    with tempfile.TemporaryDirectory() as folder:
        publish(folder, folder, build=2)
        before = (Path(folder) / "updates" / "manifest.json").read_text()
        real = updates._write_manifest

        def broken(*args, **kwargs):
            raise OSError("disk full")

        updates._write_manifest = broken

        try:
            fails(lambda: publish(folder, folder, build=3, version="1.2.1"), "Nothing was published")
        finally:
            updates._write_manifest = real

        assert (Path(folder) / "updates" / "manifest.json").read_text() == before
        assert folder_files(folder) == ["excelence-windows-1.2.0+2.zip", "manifest.json"]
        assert updates.read_manifest(Path(folder) / "updates")["platforms"]["windows"]["build"] == 2


# ---- reading the manifest ----

def test_no_manifest_means_nothing_published():
    with tempfile.TemporaryDirectory() as folder:
        assert updates.read_manifest(Path(folder)) is None
        assert updates.read_manifest(Path(folder) / "does-not-exist") is None
        assert "No update is published" in updates.describe(Path(folder))


def test_a_damaged_manifest_is_reported_not_ignored():
    with tempfile.TemporaryDirectory() as folder:
        manifest = Path(folder) / "manifest.json"

        for text in ("not json", "[]", '{"schema": 2, "platforms": {}}', '{"schema": 1}', ""):
            manifest.write_text(text)
            fails(lambda: updates.read_manifest(Path(folder)), "manifest")


def test_a_manifest_entry_with_unsafe_or_wrong_values_is_rejected():
    good = {"version": "1.0.0", "build": 1, "notes": "", "file": "a.zip", "size": 5,
            "sha256": "0" * 64, "minimum_build": None}
    bad_values = [
        {"file": "../secret.zip"}, {"file": "..\\secret.zip"}, {"file": "/etc/passwd"},
        {"file": "a..zip"}, {"file": ""}, {"size": 0}, {"size": "5"}, {"size": True},
        {"sha256": "xyz"}, {"sha256": "A" * 64}, {"build": 0}, {"version": "1"},
        {"minimum_build": 9}, {"notes": 5},
    ]

    with tempfile.TemporaryDirectory() as folder:
        for change in bad_values:
            entry = {**good, **change}
            (Path(folder) / "manifest.json").write_text(json.dumps({"schema": 1, "platforms": {"windows": entry}}))
            fails(lambda: updates.read_manifest(Path(folder)), "damaged")

        (Path(folder) / "manifest.json").write_text(json.dumps({"schema": 1, "platforms": {"windows": good}}))
        assert updates.read_manifest(Path(folder))["platforms"]["windows"]["build"] == 1


def test_an_unknown_platform_in_the_manifest_is_ignored():
    with tempfile.TemporaryDirectory() as folder:
        entry = {"version": "1.0.0", "build": 1, "file": "a.zip", "size": 5, "sha256": "0" * 64}
        (Path(folder) / "manifest.json").write_text(json.dumps({"schema": 1, "platforms": {"linux": entry}}))

        assert updates.read_manifest(Path(folder))["platforms"] == {}


# ---- serving a package ----

def test_only_files_named_in_the_manifest_can_be_served():
    with tempfile.TemporaryDirectory() as folder:
        publish(folder, folder, build=2)
        updates_folder = Path(folder) / "updates"
        (updates_folder / "secret.txt").write_text("private")
        name = "excelence-windows-1.2.0+2.zip"

        assert updates.package_path(updates_folder, name).name == name

        for other in ("secret.txt", "../updates/" + name, "..\\x", "manifest.json", "", "%2e%2e", "excelence-windows-1.2.0+1.zip"):
            try:
                updates.package_path(updates_folder, other)
            except FileNotFoundError:
                continue

            raise AssertionError(f"{other!r} must not be served")


def test_a_listed_file_that_is_missing_or_changed_is_a_server_problem():
    with tempfile.TemporaryDirectory() as folder:
        publish(folder, folder, build=2)
        updates_folder = Path(folder) / "updates"
        package = updates_folder / "excelence-windows-1.2.0+2.zip"

        package.write_bytes(package.read_bytes()[:-10])
        fails(lambda: updates.package_path(updates_folder, package.name), "does not match")

        package.unlink()
        fails(lambda: updates.package_path(updates_folder, package.name), "missing")


def test_serving_with_nothing_published_is_not_found():
    with tempfile.TemporaryDirectory() as folder:
        try:
            updates.package_path(Path(folder), "a.zip")
        except FileNotFoundError:
            return

        raise AssertionError("expected FileNotFoundError")


# ---- where the folder is ----

def test_the_updates_folder_defaults_next_to_the_server_and_can_be_moved():
    assert updates.updates_dir(Path("/srv/ex"), {}) == Path("/srv/ex/updates")
    assert updates.updates_dir(Path("/srv/ex"), {"EXCELENCE_UPDATES_DIR": " /data/up "}) == Path("/data/up")
    assert updates.updates_dir(Path("/srv/ex"), {"EXCELENCE_UPDATES_DIR": "  "}) == Path("/srv/ex/updates")


# ---- the command ----

def run_command(arguments, root):
    paths = sc.ServicePaths(root=Path(root), logs_dir=Path(root) / "logs")
    saved = os.environ.pop(updates.UPDATES_DIR_ENV, None)
    out, err = io.StringIO(), io.StringIO()

    try:
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = service_cli.main(arguments, paths=paths)
    finally:
        if saved is not None:
            os.environ[updates.UPDATES_DIR_ENV] = saved

    return code, out.getvalue(), err.getvalue()


def test_publish_update_command_publishes_and_update_status_shows_it():
    with tempfile.TemporaryDirectory() as folder:
        windows = make_zip(Path(folder) / "w.zip")
        apk = make_apk(Path(folder) / "a.apk")
        code, out, err = run_command(
            ["publish-update", "--version", "1.2.0", "--build", "7", "--notes", "Hello world",
             "--windows", str(windows), "--android", str(apk), "--minimum-build", "5"], folder)

        assert code == 0, err
        assert "Published windows" in out and "Published android" in out and "SHA-256" in out

        code, out, _ = run_command(["update-status"], folder)
        assert code == 0
        assert "windows: version 1.2.0 (build 7, required below build 5)" in out
        assert "android: version 1.2.0" in out


def test_publish_update_command_reports_problems_with_the_right_exit_code():
    with tempfile.TemporaryDirectory() as folder:
        windows = make_zip(Path(folder) / "w.zip")

        code, _, err = run_command(["publish-update", "--version", "1.2.0"], folder)  # no --build
        assert code == 2 and "Usage" in err

        code, _, err = run_command(["publish-update", "--version", "1.2.0", "--build", "1"], folder)  # no package
        assert code == 3 and "Nothing was published" in err and "at least one" in err

        code, _, err = run_command(["publish-update", "--version", "x", "--build", "1", "--windows", str(windows)], folder)
        assert code == 3 and "version" in err

        code, _, _ = run_command(["publish-update", "--version", "1.0.0", "--build", "1", "--windows", str(windows)], folder)
        assert code == 0

        code, _, err = run_command(["publish-update", "--version", "1.0.0", "--build", "1", "--windows", str(windows)], folder)
        assert code == 3 and "not newer" in err


def test_update_status_with_nothing_published():
    with tempfile.TemporaryDirectory() as folder:
        code, out, _ = run_command(["update-status"], folder)
        assert code == 0 and "No update is published" in out


def test_the_updates_setting_can_be_set_from_the_command_line():
    assert sc.CONFIG_KEYS["updates"] == "EXCELENCE_UPDATES_DIR"


# ---- the routes (need FastAPI) ----

def with_route_folder(folder, action):
    real = updates_api.get_updates_dir
    updates_api.get_updates_dir = lambda: Path(folder) / "updates"

    try:
        return action()
    finally:
        updates_api.get_updates_dir = real


def authorised_client():
    from backend import main as main_module

    token = main_module.settings.access_token
    client = TestClient(app)
    headers = {"Authorization": f"Bearer {token}"} if token else {}
    return client, headers


def test_route_manifest_and_download_round_trip():
    if not AVAILABLE: return

    with tempfile.TemporaryDirectory() as folder:
        written = publish(folder, folder, build=2, notes="Hi")["windows"]
        client, headers = authorised_client()

        def run():
            answer = client.get("/updates/manifest", headers=headers)
            assert answer.status_code == 200
            entry = answer.json()["platforms"]["windows"]
            assert entry["build"] == 2 and entry["sha256"] == written["sha256"]

            download = client.get(f"/updates/files/{entry['file']}", headers=headers)
            assert download.status_code == 200
            assert len(download.content) == entry["size"]

            import hashlib
            assert hashlib.sha256(download.content).hexdigest() == entry["sha256"]

        with_route_folder(folder, run)


def test_route_with_nothing_published_is_404():
    if not AVAILABLE: return

    with tempfile.TemporaryDirectory() as folder:
        client, headers = authorised_client()

        def run():
            assert client.get("/updates/manifest", headers=headers).status_code == 404
            assert client.get("/updates/files/a.zip", headers=headers).status_code == 404

        with_route_folder(folder, run)


def test_route_only_serves_listed_files_and_never_leaks_paths():
    if not AVAILABLE: return

    with tempfile.TemporaryDirectory() as folder:
        publish(folder, folder, build=2)
        (Path(folder) / "updates" / "secret.txt").write_text("private")
        client, headers = authorised_client()

        def run():
            for name in ("secret.txt", "manifest.json", "..%2fsecret.txt", "%2e%2e%2fmain.py"):
                answer = client.get(f"/updates/files/{name}", headers=headers)
                assert answer.status_code == 404 and "private" not in answer.text

        with_route_folder(folder, run)


def test_route_damaged_manifest_is_503_with_a_friendly_message():
    if not AVAILABLE: return

    with tempfile.TemporaryDirectory() as folder:
        (Path(folder) / "updates").mkdir()
        (Path(folder) / "updates" / "manifest.json").write_text("not json")
        client, headers = authorised_client()

        def run():
            answer = client.get("/updates/manifest", headers=headers)
            assert answer.status_code == 503
            assert "damaged" in answer.json()["detail"] and "Traceback" not in answer.text

        with_route_folder(folder, run)


def test_routes_need_the_access_token():
    if not AVAILABLE: return

    from backend import main as main_module

    if not main_module.settings.access_token:
        return  # no token configured here: nothing to refuse

    client = TestClient(app)

    assert client.get("/updates/manifest").status_code == 401
    assert client.get("/updates/files/a.zip").status_code == 401
