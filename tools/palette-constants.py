"""Expose the browser's palette preset as compile-time constants in x2c."""
import json
import sys
from pathlib import Path

preset = json.loads(Path(sys.argv[1]).read_text())
constants = [f"  DEFAULT_{name.upper()} = {value}" for name, value in preset.items()]
Path(sys.argv[2]).write_text("enum {\n" + ",\n".join(constants) + "\n};\n")
