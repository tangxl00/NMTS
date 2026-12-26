"""Exercise the entire publication sequence without cloud credentials or network access."""
import io
import tempfile
import unittest
from contextlib import redirect_stdout
from hashlib import sha256
from pathlib import Path
from unittest.mock import patch

from prepare_tingshu_download import APK, RELEASES, prepare
from publish_tingshu import ENTRY, landing, publish
from tingshu_hosting import Hosting


class TestHosting:
    url = 'https://example.invalid/'

    def __init__(self):
        self.data = {}
        self.events = []
        self.fail = None

    def snapshot(self):
        return {key: sha256(value).digest() for key, value in self.data.items()}

    def event(self, action, key):
        self.events.append((action, key))
        if self.fail == (action, key):
            self.fail = None
            raise RuntimeError('injected failure')

    def read(self, key):
        return self.data[key + 'index.html' if key.endswith('/') else key]

    def put(self, files):
        for key, file in files.items():
            self.event('put', key)
            self.data[key] = file.read_bytes()

    def check(self, key, digest):
        self.event('check', key)
        if sha256(self.read(key)).digest() != digest:
            raise RuntimeError('checksum mismatch')

    def delete(self, key):
        self.event('delete', key)
        del self.data[key]


class PublicationTests(unittest.TestCase):
    tag = 'v2.7.10'
    old = 'download/v2.7.9/'
    new = 'download/v2.7.10/'

    def release(self, tag):
        assets = []
        for name in (APK, f'TingYou-unsigned-{tag[1:]}-140.ipa'):
            data = (tag + name).encode()
            (self.root / name).write_bytes(data)
            assets.append(dict(name=name, state='uploaded', size=len(data),
                               digest='sha256:' + sha256(data).hexdigest(),
                               browser_download_url=f'{RELEASES}/download/{tag}/{name}'))
        return dict(tag_name=tag, html_url=f'{RELEASES}/tag/{tag}', assets=assets,
                    draft=False, prerelease=False, published_at='2026-05-01T00:00:00Z')

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.host = TestHosting()
        first = self.root / 'old'
        prepare(self.release('v2.7.9'), self.root, first)
        self.host.data = {self.old + path.name: path.read_bytes() for path in first.iterdir()}
        self.host.data[ENTRY] = landing('v2.7.9')
        self.before = self.host.data.copy()
        self.folder = self.root / 'new'
        prepare(self.release(self.tag), self.root, self.folder)

    def deploy(self, apply=True):
        with redirect_stdout(io.StringIO()):
            publish(self.host, self.tag, self.folder, apply)

    def test_only_known_files_removed_after_both_entry_checks(self):
        keep = dict.fromkeys(['index.html', 'cloud-admin/index.html', 'download/v2.7.3/index.html',
                              self.old + 'notes.txt', self.old + 'custom.ipa', self.old + 'bak/logo.png',
                              'download/v2.6.1/SHA256SUMS.txt', 'download/v2.7.9-preview/' + APK,
                              'download/v2.7.9-old/index.html'], b'untouched')
        self.host.data.update(keep)
        self.deploy()
        events = self.host.events
        deletes = [k for action, k in events if action == 'delete']
        self.assertEqual(set(deletes), self.before.keys() - {ENTRY})
        self.assertEqual(deletes[-1], self.old + 'SHA256SUMS.txt')
        for key in (self.new, ENTRY, 'download/'):
            self.assertLess(events.index(('check', key)), events.index(('delete', deletes[0])))
        for file in self.folder.iterdir():
            check = events.index(('check', self.new + file.name))
            self.assertLess(check, events.index(('put', ENTRY)))
            if file.name != 'index.html':
                self.assertLess(check, events.index(('put', self.new + 'index.html')))
        self.assertEqual(self.host.data[ENTRY], landing(self.tag))
        self.assertTrue(keep.items() <= self.host.data.items())
        self.host.events.clear()
        self.deploy()
        self.assertFalse(any(a != 'check' for a, k in self.host.events))

    def test_preflight_never_writes(self):
        self.deploy(False)
        self.assertEqual(self.before, self.host.data)
        self.assertFalse(self.host.events)

    def test_multiple_obsolete_releases_and_unchanged_current_version(self):
        other = self.root / 'another'
        prepare(self.release('v2.6.11'), self.root, other)
        self.host.data.update({'download/v2.6.11/' + f.name: f.read_bytes() for f in other.iterdir()})
        self.deploy()
        self.assertEqual(set(self.host.data), {ENTRY} | {self.new + f.name for f in self.folder.iterdir()})
        self.assertEqual(sum(a == 'delete' for a, k in self.host.events), 10)

    def test_deletion_uses_exact_object_path_and_never_a_folder(self):
        client = Hosting(None, 'test')
        with patch.object(client, '_tool') as tool, patch('tingshu_hosting.time.sleep'):
            for key in ['index.html', 'cloud-admin/index.html', 'download/', ENTRY, self.old,
                        self.old + 'note.txt', self.old + 'TingYou-unsigned-2.7.10-99.ipa']:
                with self.assertRaises(ValueError):
                    client.delete(key)
            tool.assert_not_called()
            for key in self.before.keys() - {ENTRY}:
                client.delete(key)
                tool.assert_called_with('manageHosting', action='delete', cloudPath=key,
                                        isDir=False, confirm=True)

    def test_failure_at_each_stage_preserves_old_download_and_allows_retry(self):
        for failure in [('put', self.new + APK), ('check', self.new + 'index.html'),
                        ('check', self.new), ('put', ENTRY), ('check', ENTRY), ('check', 'download/')]:
            with self.subTest(failure=failure):
                self.host = TestHosting()
                self.host.data = self.before.copy()
                self.host.fail = failure
                with self.assertRaises(RuntimeError):
                    self.deploy()
                self.assertTrue(self.before.items() <= self.host.data.items())
                self.assertFalse(any(a == 'delete' for a, k in self.host.events))
                self.deploy()
                self.assertEqual(self.host.data[ENTRY], landing(self.tag))

    def test_interrupted_cleanup_is_resumable(self):
        self.host.fail = ('delete', self.old + 'logo.png')
        with self.assertRaises(RuntimeError):
            self.deploy()
        self.assertEqual(self.host.data[ENTRY], landing(self.tag))
        self.assertIn(self.old + 'SHA256SUMS.txt', self.host.data)
        self.deploy()
        self.assertFalse(any(key.startswith(self.old) for key in self.host.data))

    def test_unknown_entry_newer_version_and_mixed_build_are_refused(self):
        for key, value in [(ENTRY, b'other website'), (ENTRY, landing('v2.8.0')),
                           ('download/v2.7.11/logo.png', b'x'), (self.new + APK, b'wrong'),
                           (self.new + 'TingYou-unsigned-2.7.10-139.ipa', b'other')]:
            with self.subTest(key=key):
                self.host.data = {**self.before, key: value}
                before = self.host.data.copy()
                with self.assertRaises((RuntimeError, ValueError)):
                    self.deploy()
                self.assertEqual(self.host.data, before)

    def test_unrecognized_page_or_manifest_is_preserved(self):
        for name in ('index.html', 'SHA256SUMS.txt'):
            self.host.data = {**self.before, self.old + name: b'unrelated'}
            self.deploy()
            self.assertTrue((self.before.keys() - {ENTRY}) <= self.host.data.keys())

    def test_concurrent_replacement_aborts_cleanup(self):
        check = self.host.check

        def replace_after_check(key, digest):
            check(key, digest)
            if key == 'download/':
                self.host.data[self.old + APK] = b'replacement'
        self.host.check = replace_after_check
        with self.assertRaises(RuntimeError):
            self.deploy()
        self.assertFalse(any(a == 'delete' for a, k in self.host.events))

    def test_no_preview_incomplete_or_unverified_release(self):
        for field in ('prerelease', 'draft', 'missing', 'digest', 'source'):
            with self.subTest(field=field):
                release = self.release(self.tag)
                if field in ('prerelease', 'draft'):
                    release[field] = True
                elif field == 'missing':
                    release['assets'].pop()
                elif field == 'digest':
                    release['assets'][0]['digest'] = 'sha256:' + '0' * 64
                else:
                    release['assets'][1]['browser_download_url'] = 'https://example.invalid/x'
                with self.assertRaises(ValueError):
                    prepare(release, self.root, self.root / 'invalid')


if __name__ == '__main__':
    unittest.main()
