"""Compare the committed spike and its checkpoint through the real offscreen frame loop."""
import io
from pathlib import Path
import subprocess
import tarfile
import tempfile

root = Path(__file__).resolve().parents[1]
fixture = (root / "tests/native-frames.x.in").read_text()


def build(directory, revision, shared):
    directory.mkdir()
    tree = subprocess.check_output(["git", "archive", revision], cwd=root)
    with tarfile.open(fileobj=io.BytesIO(tree)) as archive:
        archive.extractall(directory, filter="data")
    source = directory / "native/main.x"
    app = source.read_text().replace("with App, Ui;", 'with App, Ui, Offscreen;\n#include <unistd.h>')
    start = app.index("int main(void) {")
    end = app.index("static bool _draw_frame", start)
    probe = fixture.replace("NAV", "e.nav" if shared else "e")
    probe = probe.replace("INIT", ".nav = home_navigation()" if shared else
                          ".zoom = 1, .real = -.5, .deep_zoom = 1, .deep_real = -.5")
    probe = probe.replace("CLOSE", "defer e.workers.close();" if shared else "")
    source.write_text(app[:start] + probe + "\n" + app[end:])
    subprocess.run(["make", "native"], cwd=directory, check=True)


with tempfile.TemporaryDirectory(prefix="mset-native-frames-") as temp:
    base = Path(temp) / "checkpoint"
    spike = Path(temp) / "spike"
    build(base, "054abc5", False)
    build(spike, "HEAD", True)
    for i in range(3):
        for directory in ((base, spike) if i % 2 == 0 else (spike, base)):
            print(directory.name, i + 1, flush=True)
            subprocess.run(["builds/mset"], cwd=directory, check=True)
