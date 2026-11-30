"""Client updates served by the server (requirements H, phase 1).

The person who runs the server publishes a new client ONCE; every Windows PC
and Android phone then fetches it. This module is the pure part: it writes and
reads the *update folder* and its manifest. It needs no web framework, so it
is tested without one. The routes (backend/api/updates.py) and the command
``excelence-server publish-update`` are thin layers on top of it.

The update folder holds the packages and one ``manifest.json``:

    {
      "schema": 1,
      "platforms": {
        "windows": {"version": "1.2.0", "build": 7, "notes": "...",
                    "file": "excelence-windows-1.2.0+7.zip", "size": 123,
                    "sha256": "...", "minimum_build": null,
                    "published_at": "2026-12-03T10:00:00+00:00"},
        "android": {...}
      }
    }

Every platform has its own entry, so publishing for one platform leaves the
other untouched. A client with no entry for its platform sees "no update".

Rules that keep a half-finished publish from ever reaching a client:

* the package is copied under a temporary name and renamed into place;
* the manifest is written LAST, also by rename - until it is replaced, clients
  keep seeing the previous, complete update;
* a build number must be higher than the one already published for that
  platform (an update is never replaced by an older one, nor republished);
* what is downloaded is chosen only from the manifest, never from a path the
  client sends, so a file name cannot reach outside the folder.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import time
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Mapping

SCHEMA = 1
PLATFORMS = ("windows", "android")
PACKAGE_SUFFIX = {"windows": ".zip", "android": ".apk"}
MANIFEST_NAME = "manifest.json"
UPDATES_DIR_ENV = "EXCELENCE_UPDATES_DIR"
MAX_NOTES_LENGTH = 2000

_VERSION = re.compile(r"^\d{1,4}\.\d{1,4}\.\d{1,4}$")
_SAFE_FILE_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]*$")
_SHA256 = re.compile(r"^[0-9a-f]{64}$")


class UpdateError(Exception):
    """Something the person can fix. The message says what and how."""


# ----------------------------------------------------------------------
# Where the folder is
# ----------------------------------------------------------------------

def updates_dir(root: Path, environ: Mapping[str, str] | None = None) -> Path:
    """``EXCELENCE_UPDATES_DIR`` if set, otherwise ``<root>/updates``."""
    env = os.environ if environ is None else environ
    custom = (env.get(UPDATES_DIR_ENV) or "").strip()
    return Path(custom) if custom else Path(root) / "updates"


# ----------------------------------------------------------------------
# Checking what was typed
# ----------------------------------------------------------------------

def check_version(version: str) -> str:
    text = (version or "").strip()

    if not _VERSION.match(text):
        raise UpdateError(f"The version must look like 1.2.0 (three numbers), not \"{version}\".")

    return text


def check_build(build: Any, name: str = "build") -> int:
    if isinstance(build, bool):
        raise UpdateError(f"The {name} number must be a whole number of 1 or more.")

    try:
        number = int(str(build).strip())
    except (TypeError, ValueError):
        raise UpdateError(f"The {name} number must be a whole number of 1 or more, not \"{build}\".") from None

    if number < 1 or number > 2_000_000_000:
        raise UpdateError(f"The {name} number must be a whole number of 1 or more, not \"{build}\".")

    return number


def check_notes(notes: str | None) -> str:
    text = (notes or "").strip()

    if len(text) > MAX_NOTES_LENGTH:
        raise UpdateError(f"The notes are too long ({len(text)} characters; the limit is {MAX_NOTES_LENGTH}).")

    return text


def check_package(platform: str, path: Path) -> Path:
    """The package must exist, not be empty, and be the right kind of file."""
    path = Path(path)

    if not path.is_file():
        raise UpdateError(f"The {platform} package was not found: {path}")

    if path.suffix.lower() != PACKAGE_SUFFIX[platform]:
        raise UpdateError(
            f"The {platform} package must be a {PACKAGE_SUFFIX[platform]} file, not \"{path.name}\"."
        )

    if path.stat().st_size == 0:
        raise UpdateError(f"The {platform} package is empty: {path}")

    if not zipfile.is_zipfile(path):
        raise UpdateError(f"The {platform} package is not a valid {PACKAGE_SUFFIX[platform]} (it cannot be opened as an archive): {path}")

    if platform == "android":
        with zipfile.ZipFile(path) as archive:
            if "AndroidManifest.xml" not in archive.namelist():
                raise UpdateError(f"That file does not look like an Android app (no AndroidManifest.xml inside): {path}")

    return path


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()

    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)

    return digest.hexdigest()


# ----------------------------------------------------------------------
# The manifest
# ----------------------------------------------------------------------

def _validate_entry(platform: str, entry: Any) -> dict:
    if not isinstance(entry, dict):
        raise UpdateError(f"The {platform} entry is not an object.")

    try:
        version = check_version(entry.get("version"))
        build = check_build(entry.get("build"))
        file_name = entry.get("file")
        size = entry.get("size")
        sha = entry.get("sha256")
        minimum = entry.get("minimum_build")
        notes = entry.get("notes", "")

        if not isinstance(file_name, str) or not _SAFE_FILE_NAME.match(file_name) or ".." in file_name:
            raise UpdateError("unsafe file name")

        if isinstance(size, bool) or not isinstance(size, int) or size <= 0:
            raise UpdateError("bad size")

        if not isinstance(sha, str) or not _SHA256.match(sha):
            raise UpdateError("bad SHA-256")

        if minimum is not None:
            minimum = check_build(minimum, "minimum build")

            if minimum > build:
                raise UpdateError("minimum build above build")

        if not isinstance(notes, str):
            raise UpdateError("bad notes")
    except UpdateError as error:
        raise UpdateError(f"The {platform} entry of the update manifest is damaged ({error}).") from None

    return {
        "version": version,
        "build": build,
        "notes": notes,
        "file": file_name,
        "size": size,
        "sha256": sha,
        "minimum_build": minimum,
        "published_at": str(entry.get("published_at", "")),
    }


def read_manifest(folder: Path) -> dict | None:
    """The manifest, or None when nothing has been published.

    A manifest that is there but cannot be understood raises UpdateError
    (a damaged one is never silently treated as "no update" by the publisher).
    """
    path = Path(folder) / MANIFEST_NAME

    if not path.is_file():
        return None

    try:
        data = json.loads(path.read_text(encoding="utf-8-sig"))
    except (OSError, ValueError) as error:
        raise UpdateError(
            f"The update manifest cannot be read ({error}). Publish the update again."
        ) from None

    if not isinstance(data, dict) or data.get("schema") != SCHEMA or not isinstance(data.get("platforms"), dict):
        raise UpdateError("The update manifest is in a format this server does not understand. Publish the update again.")

    platforms = {}

    for platform, entry in data["platforms"].items():
        if platform not in PLATFORMS:
            continue  # a platform this server does not know: ignore, never serve

        platforms[platform] = _validate_entry(platform, entry)

    return {"schema": SCHEMA, "platforms": platforms}


def _replace_with_retry(source: Path, target: Path) -> None:
    """os.replace, retrying briefly: on Windows a file another process has
    open for a moment cannot be replaced."""
    for attempt in range(10):
        try:
            os.replace(source, target)
            return
        except PermissionError:
            if attempt == 9:
                raise

            time.sleep(0.1)


def _write_manifest(folder: Path, manifest: dict) -> None:
    temp = folder / (MANIFEST_NAME + ".tmp")
    temp.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    _replace_with_retry(temp, folder / MANIFEST_NAME)


# ----------------------------------------------------------------------
# Publishing
# ----------------------------------------------------------------------

def publish(
    folder: Path,
    *,
    version: str,
    build: Any,
    notes: str | None = None,
    packages: Mapping[str, Path],
    minimum_build: Any = None,
    now: datetime | None = None,
) -> dict:
    """Publish the given packages; returns the manifest entries just written.

    Nothing is changed unless every check passes. The old package of a
    platform is removed only after the new manifest is in place.
    """
    version = check_version(version)
    build = check_build(build)
    notes = check_notes(notes)
    minimum = None if minimum_build in (None, "") else check_build(minimum_build, "minimum build")

    if minimum is not None and minimum > build:
        raise UpdateError(f"The minimum build ({minimum}) cannot be higher than the build being published ({build}).")

    given = {platform: path for platform, path in packages.items() if path is not None}

    unknown = [name for name in given if name not in PLATFORMS]

    if unknown:
        raise UpdateError(f"Unknown platform: {', '.join(unknown)}. Use windows or android.")

    if not given:
        raise UpdateError("Give at least one package: --windows <zip> and/or --android <apk>.")

    for platform, path in given.items():
        check_package(platform, path)

    folder = Path(folder)
    existing = read_manifest(folder) or {"schema": SCHEMA, "platforms": {}}

    for platform in given:
        current = existing["platforms"].get(platform)

        if current is not None and build <= current["build"]:
            raise UpdateError(
                f"Build {build} is not newer than the published {platform} build {current['build']} "
                f"(version {current['version']}). Use a higher build number."
            )

    try:
        folder.mkdir(parents=True, exist_ok=True)
    except OSError as error:
        raise UpdateError(f"The updates folder cannot be created ({folder}): {error}") from None

    stamp = (now or datetime.now(timezone.utc)).isoformat(timespec="seconds")
    written: dict[str, dict] = {}
    replaced: list[Path] = []
    placed: list[Path] = []

    try:
        for platform, source in given.items():
            name = f"excelence-{platform}-{version}+{build}{PACKAGE_SUFFIX[platform]}"
            target = folder / name
            temp = folder / (name + ".part")
            shutil.copyfile(source, temp)

            size = temp.stat().st_size
            digest = sha256_of(temp)

            if size != Path(source).stat().st_size or digest != sha256_of(source):
                raise UpdateError(f"The {platform} package was not copied correctly. Nothing was published.")

            _replace_with_retry(temp, target)
            placed.append(target)

            previous = existing["platforms"].get(platform)

            if previous is not None and previous["file"] != name:
                replaced.append(folder / previous["file"])

            entry = {
                "version": version,
                "build": build,
                "notes": notes,
                "file": name,
                "size": size,
                "sha256": digest,
                "minimum_build": minimum,
                "published_at": stamp,
            }
            existing["platforms"][platform] = entry
            written[platform] = entry

        _write_manifest(folder, existing)
    except UpdateError:
        _clean_up(folder, placed)
        raise
    except OSError as error:
        _clean_up(folder, placed)
        raise UpdateError(f"The update could not be written to {folder} ({error}). Nothing was published.") from None

    for path in replaced:
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass  # an old package left behind is harmless

    return written


def _clean_up(folder: Path, placed: list[Path]) -> None:
    for path in placed:
        try:
            path.unlink(missing_ok=True)
        except OSError:
            pass

    for leftover in Path(folder).glob("*.part"):
        try:
            leftover.unlink(missing_ok=True)
        except OSError:
            pass

    try:
        (Path(folder) / (MANIFEST_NAME + ".tmp")).unlink(missing_ok=True)
    except OSError:
        pass


# ----------------------------------------------------------------------
# Serving
# ----------------------------------------------------------------------

def package_path(folder: Path, name: str) -> Path:
    """The file for ``name``, which must be one the manifest lists.

    Anything else - another file in the folder, a path with ``..``, an old
    package - is "not published". A listed file that is missing or has the
    wrong size is a server problem and is reported as one.
    """
    manifest = read_manifest(folder)

    if manifest is None:
        raise FileNotFoundError("No update has been published.")

    for entry in manifest["platforms"].values():
        if entry["file"] == name:
            path = Path(folder) / name

            if not path.is_file():
                raise UpdateError("The update file is missing on the server. Publish the update again.")

            if path.stat().st_size != entry["size"]:
                raise UpdateError("The update file on the server does not match its description. Publish the update again.")

            return path

    raise FileNotFoundError("That file is not part of the published update.")


def describe(folder: Path) -> str:
    """Text for ``excelence-server update-status``."""
    manifest = read_manifest(folder)

    if manifest is None or not manifest["platforms"]:
        return f"No update is published. Folder: {folder}"

    lines = [f"Published updates (folder: {folder}):"]

    for platform in PLATFORMS:
        entry = manifest["platforms"].get(platform)

        if entry is None:
            lines.append(f"  {platform}: none")
            continue

        required = f", required below build {entry['minimum_build']}" if entry["minimum_build"] else ""
        lines.append(
            f"  {platform}: version {entry['version']} (build {entry['build']}{required}), "
            f"{entry['size']:,} bytes, {entry['file']}"
        )

    return "\n".join(lines)
