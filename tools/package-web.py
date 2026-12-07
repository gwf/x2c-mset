"""Archive only runtime assets, the local launcher, and dependency notices."""
import sys
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

viewer, notices, output = map(Path, sys.argv[1:])
with ZipFile(output, "w", ZIP_DEFLATED) as archive:
    for asset in sorted(viewer.iterdir()):
        if asset.is_file():
            archive.write(asset, "mset-web/" + asset.name)
    for notice in sorted(notices.rglob("*")):
        if notice.is_file():
            archive.write(notice, "mset-web/licenses/" + notice.relative_to(notices).as_posix())
    archive.write(Path(__file__).with_name("serve.py"), "mset-web/serve.py")
