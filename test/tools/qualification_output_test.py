import io
import os
import sqlite3
from pathlib import Path
import tempfile
import unittest
import zipfile
from unittest.mock import patch

from tools import qualification_output as outputs
from tools.ipados import consent_fixture, missing_original, profile_summary


class QualificationTest(unittest.TestCase):
    def test_interrupted_locate_recovers_only_the_verified_missing_fixture(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'BB3-epub2.epub'
            backup = Path(folder) / 'original.epub'
            fixture = consent_fixture.SOURCE.read_bytes()
            backup.write_bytes(b'unrelated')
            with self.assertRaises(ValueError):
                missing_original.restore_fixture(path, backup, fixture)
            self.assertFalse(path.exists())
            backup.write_bytes(fixture)
            missing_original.restore_fixture(path, backup, fixture)
            self.assertEqual(path.read_bytes(), fixture)
            path.write_bytes(b'replacement')
            with self.assertRaises(ValueError):
                missing_original.restore_fixture(path, backup, fixture)
            self.assertEqual(path.read_bytes(), b'replacement')
            self.assertEqual(backup.read_bytes(), fixture)

    def test_recovery_inventory_requires_the_noted_fixture_and_tracks_its_regions(self):
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.execute('CREATE TABLE records(id TEXT, kind TEXT, book_id TEXT, json TEXT)')
        db.execute("INSERT INTO records VALUES ('r','annotation','epub','{}')")
        with self.assertRaises(ValueError):
            missing_original.fixture_annotations(db, 'epub')
        db.execute("INSERT INTO records VALUES ('h','annotation','epub',?)",
                   ('{"annotationKind":"highlight","text":"chapter","note":"café"}',))
        before = missing_original.fixture_annotations(db, 'epub')
        self.assertEqual([item[0] for item in before], ['h', 'r'])
        db.execute("DELETE FROM records WHERE id='r'")
        self.assertNotEqual(missing_original.fixture_annotations(db, 'epub'), before)
        db.execute("INSERT INTO records VALUES ('other','book',NULL,'{}')")
        with self.assertRaises(ValueError):
            missing_original.fixture_annotations(db, 'epub')

    def test_frame_overlaps_use_whole_intervals_and_unordered_batches(self):
        rows = [
            dict(event='commit', time_us=310000, value=20000),
            dict(event='edit', time_us=150000, value=0),
            dict(event='transport-search', time_us=99999, value=100),
            dict(event='frame', time_us=300000, value=4, total_us=200000,
                 vsync_overhead_us=198000),
            dict(event='frame', time_us=450000, value=5, total_us=100000),
        ]
        self.assertEqual(profile_summary.long_frames(rows), [
            dict(frame=4, total_us=200000, vsync_overhead_us=198000,
                 overlaps={'edit': 1, 'commit': 1})])

    def test_vm_capture_matches_frame_and_thread_and_merges_nested_dispatch(self):
        def event(name, stamp, phase='B', thread=2, **args):
            return dict(name=name, ts=stamp, ph=phase, pid=4, tid=thread, args=args)

        message = 'RuntimeController::DispatchPlatformMessage'
        stream = [
            event(message, 900), event(message, 1100), event(message, 1150, 'E'),
            event(message, 1300, 'E'), event('Reader.edit', 1150, 'i'),
            event('Reader.query', 1200, 'i', thread=3),
            event('VsyncProcessCallback', 201000, StartTime='1000000'),
            event('Animator::BeginFrame', 201002, frame_number='12'),
        ]
        frames = [dict(frame=12, vsync_overhead_us=200000)]
        self.assertEqual(profile_summary.input_timeline(frames, reversed(stream)), [
            dict(frame=12, pre_build_us=200002, dispatch_us=300,
                 inputs=[dict(event='Reader.edit', offset_us=150)])])
        self.assertFalse(profile_summary.input_timeline(frames, stream[:-2] + stream[-1:]))
        self.assertFalse(profile_summary.input_timeline(
            [dict(frame=12, vsync_overhead_us=90000)], stream))

    def test_consent_variant_changes_only_the_title_identity_and_link(self):
        data = consent_fixture.publication()
        self.assertEqual(data, consent_fixture.publication())
        with zipfile.ZipFile(consent_fixture.SOURCE) as original, zipfile.ZipFile(io.BytesIO(data)) as copy:
            self.assertEqual(original.namelist(), copy.namelist())
            self.assertEqual(copy.getinfo('mimetype').compress_type, zipfile.ZIP_STORED)
            changed = {name for name in copy.namelist() if copy.read(name) != original.read(name)}
            self.assertEqual(changed, {'OPS/book.opf', 'OPS/first.xhtml'})
            self.assertIn(b'Consent Fixture', copy.read('OPS/book.opf'))
            self.assertIn(b'https://example.org/busybooks', copy.read('OPS/first.xhtml'))

    def test_output_cannot_alias_the_checkout(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder).resolve()
            root = base / 'checkout'
            root.mkdir()
            self.assertEqual(outputs.external(base / 'logs', root), base / 'logs')
            with self.assertRaises(ValueError):
                outputs.external(root / 'out' / '..', root)
            if os.name != 'nt':
                (base / 'link').symlink_to(root, target_is_directory=True)
                with self.assertRaises(ValueError):
                    outputs.external(base / 'link' / 'evidence', root)

    def test_local_component_uses_external_override(self):
        with tempfile.TemporaryDirectory() as folder:
            with patch.dict(os.environ, {'BUSYBOOKS_QUALIFICATION_DIR': folder,
                                         'GITHUB_ACTIONS': 'false'}):
                self.assertEqual(outputs.output('linux'), Path(folder).resolve() / 'linux')

    def test_generated_and_maintained_files(self):
        for name in ['docs/development/example-results.json', 'tools/ipados/run.log',
                     'ios/Results.xcresult/data/0', 'evidence/foo.json', 'X.trace/data',
                     'docs/review.png', 'ios/My.mobileprovision']:
            self.assertTrue(outputs.generated(name), name)
        for name in ['docs/development/desktop-control-contracts.json',
                     'test/fixtures/a.png', 'assets/icon.png', 'ios/Runner/Info.plist']:
            self.assertFalse(outputs.generated(name), name)
