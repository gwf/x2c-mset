"""Serve the static viewer on loopback until interrupted."""
import argparse
import functools
import sys
import webbrowser
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("directory", type=Path, nargs="?", default=Path(__file__).resolve().parent)
parser.add_argument("--port", type=int, default=4416)
parser.add_argument("--open", action="store_true")
parser.add_argument("--page", default="")
args = parser.parse_args()
if not (args.directory / "index.html").is_file():
    parser.error("Build the viewer with make web-build first.")


class ViewerHandler(SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


handler = functools.partial(ViewerHandler, directory=str(args.directory.resolve()))
try:
    server = ThreadingHTTPServer(("127.0.0.1", args.port), handler)
except OSError as error:
    sys.exit(f"Cannot serve on port {args.port}: {error}. Select another with PORT=<port>.")
with server:
    url = f"http://127.0.0.1:{server.server_port}/"
    print(url, flush=True)
    if args.open:
        webbrowser.open_new_tab(url + args.page)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
