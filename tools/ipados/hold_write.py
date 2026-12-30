"""Drive testWriteLock on a disposable simulator. Only take and roll back a lock."""
import argparse
import hashlib
from pathlib import Path
import sqlite3
import subprocess
import time

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('simulator')
parser.add_argument('run_log', type=Path)
args = parser.parse_args()
if args.run_log.exists():
    parser.error('start before the runner with a new log path')
container = Path(subprocess.check_output(
    ['xcrun', 'simctl', 'get_app_container', args.simulator, 'io.busystack.busybooks', 'data'],
    text=True).strip()).resolve()
db = (container / 'Library/Application Support/reading-data.sqlite').resolve(strict=True)
if 'CoreSimulator' not in container.parts or container not in db.parents:
    parser.error('only a local simulator data container is supported')
book = hashlib.sha256((ROOT / 'test/fixtures/formats/epub2.epub').read_bytes()).hexdigest()
conn = sqlite3.connect(db.as_uri() + '?mode=rw', uri=True, timeout=1, isolation_level=None)


def note():
    values = conn.execute("""SELECT json_extract(json,'$.note') FROM records
        WHERE kind='annotation' AND book_id=? AND json_extract(json,'$.text')='chapter'""",
                          (book,)).fetchall()
    if len(values) != 1 or not values[0][0]:
        raise ValueError('expected the disposable chapter annotation')
    return values[0][0]


def wait(marker):
    deadline = time.monotonic() + 100
    while time.monotonic() < deadline:
        if args.run_log.exists() and marker in args.run_log.read_text():
            return
        time.sleep(.1)
    raise TimeoutError(marker)


try:
    if conn.execute("SELECT count(*) FROM records WHERE kind='book' AND id<>?", (book,)).fetchone()[0]:
        raise ValueError('use a dedicated simulator profile with only the EPUB Two fixture')
    initial = note()
    print('READY', flush=True)
    for cycle in (1, 2):
        wait(f'LOCK_REQUEST {cycle}')
        conn.execute('BEGIN IMMEDIATE')
        try:
            print('locked', cycle, flush=True)
            wait(f'CAPTURE protected-{cycle}')
        finally:
            conn.rollback()
        wait(f'CAPTURE restored-{cycle}')
        if note() != initial + 'R':
            raise ValueError('unexpected persisted note after retry or discard')
        print('verified', cycle, flush=True)
    if conn.execute('PRAGMA integrity_check').fetchall() != [('ok',)] or conn.execute(
            'PRAGMA foreign_key_check').fetchall():
        raise ValueError('database check failed')
finally:
    conn.close()
