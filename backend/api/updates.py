"""Routes that serve client updates (requirements H). Both sit behind the
usual access token. The logic lives in backend/updates.py."""

import logging

from fastapi import APIRouter, HTTPException
from fastapi.responses import FileResponse

from backend import service_control, updates

router = APIRouter(prefix="/updates", tags=["updates"])
logger = logging.getLogger("excelence.updates")

MEDIA_TYPES = {
    ".zip": "application/zip",
    ".apk": "application/vnd.android.package-archive",
}


def get_updates_dir():
    """Where the published updates are. A function so tests can point it elsewhere."""
    return updates.updates_dir(service_control.default_paths().root)


@router.get("/manifest")
def manifest():
    folder = get_updates_dir()

    try:
        data = updates.read_manifest(folder)
    except updates.UpdateError as error:
        logger.error("Update manifest problem: %s", error)
        raise HTTPException(status_code=503, detail="The update information on the server is damaged.") from None

    if data is None or not data["platforms"]:
        raise HTTPException(status_code=404, detail="No update has been published.")

    return data


@router.get("/files/{name}")
def package(name: str):
    folder = get_updates_dir()

    try:
        path = updates.package_path(folder, name)
    except FileNotFoundError as error:
        raise HTTPException(status_code=404, detail=str(error)) from None
    except updates.UpdateError as error:
        logger.error("Update file problem for %s: %s", name, error)
        raise HTTPException(status_code=503, detail="The update file on the server is not available.") from None

    return FileResponse(
        path,
        media_type=MEDIA_TYPES.get(path.suffix.lower(), "application/octet-stream"),
        filename=path.name,
    )
