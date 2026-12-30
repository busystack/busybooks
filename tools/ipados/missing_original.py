"""Temporarily withdraw a disposable simulator EPUB for testMissingOriginal."""
import argparse
import hashlib
from pathlib import Path
import sqlite3
import subprocess
import time
from uuid import UUID

ROOT = Path(__file__).resolve().parents[2]


def wait(log, marker):
    deadline = time.monotonic() + 100
    while time.monotonic() < deadline:
        if log.exists() and marker in log.read_text():
            return
        time.sleep(.1)
    raise TimeoutError(marker)


def check(simulator, log, db):
    locations = db.execute('SELECT path,book_id FROM locations').fetchall()
    if len(locations) != 1:
        raise ValueError('requires a single disposable EPUB Two location')
    name, book = locations[0]
    path = Path(name).resolve(strict=True)
    fixture = (ROOT / 'test/fixtures/formats/epub2.epub').read_bytes()
    if ('CoreSimulator' not in path.parts or simulator not in path.parts
            or path.parts[-2:] != ('BB3-Tests', 'BB3-epub2.epub')
            or hashlib.sha256(fixture).hexdigest() != book):
        raise ValueError('not the dedicated local simulator fixture')

    def notes():
        return db.execute("SELECT id,json FROM records WHERE kind='annotation'").fetchall()

    before = notes()
    if len(before) != 1 or path.read_bytes() != fixture:
        raise ValueError('expected the unchanged fixture with one test note')
    print('READY', flush=True)
    wait(log, 'MISSING_SIM')
    # Keep an independent verified copy outside the simulator. Exclusive
    # creation protects any replacement that might appear while it is absent.
    backup = log.parent / 'original.epub'
    with backup.open('xb') as file:
        file.write(fixture)
    if backup.read_bytes() != fixture or path.read_bytes() != fixture:
        raise ValueError('original or backup changed')
    try:
        path.unlink()
        wait(log, 'CAPTURE missing-file')
    finally:
        if not path.exists():
            with path.open('xb') as file:
                file.write(fixture)
        if path.read_bytes() != fixture:
            raise ValueError('file was replaced, original remains in the output directory')
        print('Verified original restored')
    wait(log, 'CAPTURE relocated-note')
    if notes() != before or db.execute('PRAGMA integrity_check').fetchall() != [('ok',)] or (
            db.execute('PRAGMA foreign_key_check').fetchall()):
        raise ValueError('annotation or storage check failed')
    print('Original annotation, note and SQLite integrity verified')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('simulator', type=UUID)
    parser.add_argument('run_log', type=Path)
    args = parser.parse_args()
    log = args.run_log.resolve()
    if log.exists() or ROOT in log.parents:
        parser.error('start before the runner with a new external log path')
    simulator = str(args.simulator).upper()
    container = Path(subprocess.check_output(
        ['xcrun', 'simctl', 'get_app_container', simulator, 'io.busystack.busybooks', 'data'],
        text=True).strip()).resolve()
    database = container / 'Library/Application Support/reading-data.sqlite'
    db = sqlite3.connect(database.as_uri() + '?mode=ro', uri=True, isolation_level=None)
    try:
        check(simulator, log, db)
    finally:
        db.close()


if __name__ == '__main__':
    main()
