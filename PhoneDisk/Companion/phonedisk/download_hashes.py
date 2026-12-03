"""Prepare download checksums once per unchanged file version."""

from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
from threading import RLock

from .storage import TransferError, file_info, hash_file, version


class DownloadHashes:
    def __init__(self):
        self.pending = {}
        self.completed = OrderedDict()
        self.lock = RLock()
        self.executor = ThreadPoolExecutor(max_workers=2, thread_name_prefix="phonedisk-hash")

    def get(self, path, info, *, wait):
        key = version(info)
        with self.lock:
            if key in self.completed:
                self.completed.move_to_end(key)
                future = self.completed[key]
            elif key in self.pending:
                future = self.pending[key]
            else:
                if len(self.pending) >= 24:
                    raise TransferError(429, "busy")
                future = self.executor.submit(self.checked_hash, path, key)
                self.pending[key] = future
                # A small file may complete before its callback is registered.
                future.add_done_callback(lambda completed: self.finish(key, completed))

        if not wait and not future.done():
            return None
        try:
            return future.result()
        except Exception:
            with self.lock:
                if self.completed.get(key) is future:
                    del self.completed[key]
            raise

    @staticmethod
    def checked_hash(path, key):
        digest = hash_file(path)
        if version(file_info(path)) != key:
            raise TransferError(409, "file-changed")
        return digest

    def finish(self, key, future):
        with self.lock:
            self.pending.pop(key, None)
            if future.cancelled():
                return
            self.completed[key] = future
            if len(self.completed) > 1024:
                self.completed.popitem(last=False)

    def close(self):
        self.executor.shutdown(wait=False, cancel_futures=True)
