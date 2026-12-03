"""Stage iPhone diagnostics and download preparation for an installed v2 service."""

import argparse
import shutil
from pathlib import Path


def stage(installed, output):
    source = (installed / "http_service.py").read_text(encoding="utf-8-sig")
    replacements = {} if "from .diagnostics import DiagnosticJournal" in source else {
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
    if "from .download_hashes import DownloadHashes" not in source:
        replacements = {
            "from collections import OrderedDict\n": "",
            "from .diagnostics import DiagnosticJournal\n":
                "from .diagnostics import DiagnosticJournal\nfrom .download_hashes import DownloadHashes\n",
            "file_info, hash_file, parts, version": "file_info, parts, version",
            "        self.hash_cache = OrderedDict()\n        self.hash_lock = threading.Lock()\n":
                "        self.download_hashes = DownloadHashes()\n",
            "        sha = self.server.file_hash(path, info)\n":
                '        preparing = self.command == "HEAD" and self.headers.get("X-PhoneDisk-Prepare") == "1"\n'
                '        sha = self.server.download_hashes.get(path, info, wait=not preparing)\n'
                '        if sha is None:\n'
                '            return self.respond(202, 0, {"X-File-Size": str(info.st_size), "Retry-After": "2"})\n',
        }
        for old, new in replacements.items():
            if source.count(old) != 1:
                raise ValueError("Installed transfer service differs from the supported version")
            source = source.replace(old, new, 1)
        start = source.index("    def file_hash(self, path, info):\n")
        end = source.index("\n\n\nclass Handler", start)
        source = source[:start] + (
            "    def server_close(self):\n"
            "        self.download_hashes.close()\n"
            "        super().server_close()\n"
        ) + source[end:]
    compile(source, "http_service.py", "exec")
    output.mkdir(parents=True, exist_ok=True)
    (output / "http_service.py").write_text(source, encoding="utf-8", newline="\n")
    companion = Path(__file__).resolve().parents[1] / "Companion" / "phonedisk"
    for module in ("diagnostics.py", "download_hashes.py"):
        shutil.copyfile(companion / module, output / module)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("installed", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if args.installed.resolve() == args.output.resolve():
        parser.error("stage into a different directory from the installed service")
    stage(args.installed, args.output)
