"""Temporarily withdraw a disposable simulator EPUB for testMissingOriginal."""
import argparse
import hashlib
from pathlib import Path
import signal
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


def fixture_annotations(db, book):
    # Reviewing a region leaves another annotation in the test profile.
    # Require the exact noted highlight and compare every row on recovery.
    rows = db.execute("""SELECT id, json, book_id FROM records
                         WHERE kind='annotation' ORDER BY id""").fetchall()
    notes = db.execute("""SELECT count(*) FROM records
        WHERE kind='annotation' AND book_id=? AND json_extract(json,'$.text')='chapter'
        AND json_extract(json,'$.annotationKind')='highlight'
        AND length(json_extract(json,'$.note')) > 0""", (book,)).fetchone()[0]
    if notes != 1 or any(owner != book for _, _, owner in rows) or db.execute(
            "SELECT 1 FROM records WHERE kind='book' AND id<>?", (book,)).fetchone():
        raise ValueError('expected the single disposable book and noted chapter')
    return rows


def restore_fixture(path, backup, fixture):
    if backup.read_bytes() != fixture:
        raise ValueError('backup differs from the disposable fixture')
    if not path.exists():
        with path.open('xb') as file:
            file.write(fixture)
    if path.read_bytes() != fixture:
        raise ValueError('file was replaced, original remains in the output directory')
    print('Verified original restored')


def check(simulator, log, db, *, restore_only=False):
    locations = db.execute('SELECT path,book_id FROM locations').fetchall()
    if len(locations) != 1:
        raise ValueError('requires a single disposable EPUB Two location')
    name, book = locations[0]
    path = Path(name).resolve(strict=not restore_only)
    fixture = (ROOT / 'test/fixtures/formats/epub2.epub').read_bytes()
    if ('CoreSimulator' not in path.parts or simulator not in path.parts
            or path.parts[-2:] != ('BB3-Tests', 'BB3-epub2.epub')
            or hashlib.sha256(fixture).hexdigest() != book):
        raise ValueError('not the dedicated local simulator fixture')

    before = fixture_annotations(db, book)
    backup = log.parent / 'original.epub'
    if restore_only:
        restore_fixture(path, backup, fixture)
        return
    if path.read_bytes() != fixture:
        raise ValueError('expected the unchanged fixture')
    print('READY', flush=True)
    wait(log, 'MISSING_SIM')
    # Keep an independent verified copy outside the simulator. Exclusive
    # creation protects any replacement that might appear while it is absent.
    with backup.open('xb') as file:
        file.write(fixture)
    if backup.read_bytes() != fixture or path.read_bytes() != fixture:
        raise ValueError('original or backup changed')
    try:
        path.unlink()
        wait(log, 'CAPTURE missing-file')
    finally:
        restore_fixture(path, backup, fixture)
    wait(log, 'CAPTURE relocated-note')
    if fixture_annotations(db, book) != before or db.execute('PRAGMA integrity_check').fetchall() != [('ok',)] or (
            db.execute('PRAGMA foreign_key_check').fetchall()):
        raise ValueError('annotation or storage check failed')
    print(len(before), 'original annotation rows, note and SQLite integrity verified')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('simulator', type=UUID)
    parser.add_argument('run_log', type=Path)
    parser.add_argument('--restore-only', action='store_true',
                        help='recover an interrupted run using its verified external copy')
    args = parser.parse_args()
    log = args.run_log.resolve()
    if ROOT in log.parents or (not args.restore_only and log.exists()):
        parser.error('start before the runner with a new external log path')
    simulator = str(args.simulator).upper()
    container = Path(subprocess.check_output(
        ['xcrun', 'simctl', 'get_app_container', simulator, 'io.busystack.busybooks', 'data'],
        text=True).strip()).resolve()
    database = container / 'Library/Application Support/reading-data.sqlite'
    db = sqlite3.connect(database.as_uri() + '?mode=ro', uri=True, isolation_level=None)

    def stop(signum, frame):
        # Allow the withdrawal's finally block to run on runner cancellation.
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGHUP, stop)
    try:
        check(simulator, log, db, restore_only=args.restore_only)
    finally:
        db.close()


if __name__ == '__main__':
    main()
