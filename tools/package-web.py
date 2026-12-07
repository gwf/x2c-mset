"""Archive only runtime assets, the local launcher, and dependency notices."""
import subprocess
import sys
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

viewer, notices, output = map(Path, sys.argv[1:])
emscripten = Path(subprocess.check_output(["em-config", "EMSCRIPTEN_ROOT"], text=True).strip())
license_dir = emscripten if (emscripten / "LICENSE").is_file() else emscripten.parent
with ZipFile(output, "w", ZIP_DEFLATED) as archive:
    for asset in sorted(viewer.iterdir()):
        if asset.is_file():
            archive.write(asset, "mset-web/" + asset.name)
    for notice in sorted(notices.rglob("*")):
        if notice.is_file():
            archive.write(notice, "mset-web/licenses/" + notice.relative_to(notices).as_posix())
    for notice in ["LICENSE", "AUTHORS"]:
        archive.write(license_dir / notice, "mset-web/licenses/emscripten/" + notice)
    for notice in ["compiler-rt/LICENSE.TXT", "libc/musl/COPYRIGHT", "llvm-libc/LICENSE.TXT"]:
        archive.write(emscripten / "system/lib" / notice, "mset-web/licenses/" + notice)
    archive.write(Path(__file__).with_name("serve.py"), "mset-web/serve.py")
