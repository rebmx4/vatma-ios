"""Stage a diagnostics receiver for the already installed PhoneDisk v2 service."""

import argparse
import shutil
from pathlib import Path


def stage(installed, output):
    source = (installed / "http_service.py").read_text(encoding="utf-8-sig")
    replacements = {
        "from .video_folders import VideoFolders\n":
            "from .video_folders import VideoFolders\nfrom .diagnostics import DiagnosticJournal\n",
        '        if route == "/api/v2/file" and method in ("GET", "HEAD"):\n':
            '        if route == "/api/v2/uploads/diagnostics" and method == "POST":\n'
            '            access.from_token(self.headers)\n'
            '            self.server.diagnostics.append(self.body())\n'
            '            return self.respond(204, 0)\n'
            '        if route == "/api/v2/file" and method in ("GET", "HEAD"):\n',
        "        server.serve_forever()\n":
            '        server.diagnostics = DiagnosticJournal(root / "logs" / "iphone-diagnostics.jsonl")\n'
            "        server.serve_forever()\n",
    }
    for old, new in replacements.items():
        if source.count(old) != 1:
            raise ValueError("Installed transfer service differs from the supported version")
        source = source.replace(old, new, 1)
    compile(source, "http_service.py", "exec")
    output.mkdir(parents=True, exist_ok=True)
    (output / "http_service.py").write_text(source, encoding="utf-8", newline="\n")
    companion = Path(__file__).resolve().parents[1] / "Companion" / "phonedisk" / "diagnostics.py"
    shutil.copyfile(companion, output / "diagnostics.py")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("installed", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if args.installed.resolve() == args.output.resolve():
        parser.error("stage into a different directory from the installed service")
    stage(args.installed, args.output)
