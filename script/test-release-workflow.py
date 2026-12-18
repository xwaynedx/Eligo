#!/usr/bin/env python3
"""Exercise release commands in disposable checkouts without contacting GitHub."""

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parent


class ReleaseTagTests(unittest.TestCase):
    def check_tag(self, tag, version):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'script').mkdir()
            script = shutil.copy(SCRIPTS / 'check-release-tag.py', root / 'script')
            (root / 'VERSION').write_bytes(version)
            return subprocess.run([sys.executable, script, tag], cwd=root, text=True, capture_output=True)

    def test_accepts_exact_two_and_three_component_versions(self):
        for tag, version in [('v0.3', b'0.3\n'), ('v0.3.0', b'0.3.0\n'), ('v02.03', b'02.03')]:
            with self.subTest(tag=tag):
                result = self.check_tag(tag, version)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, tag[1:] + '\n')

    def test_rejects_different_spelling_even_for_equal_versions(self):
        for tag, version in [('v0.3', b'0.3.0'), ('v0.3.0', b'0.3'), ('v0.3', b'0.03'),
                             ('v0.3', b'0.4'), ('0.3', b'0.3'), ('V0.3', b'0.3')]:
            with self.subTest(tag=tag, version=version):
                self.assertNotEqual(self.check_tag(tag, version).returncode, 0)

    def test_rejects_invalid_components_and_extra_file_content(self):
        for version in ['', '1', '1.2.3.4', '1..2', '1.2-rc1', '١.٢', 'v1.2']:
            with self.subTest(version=version):
                self.assertNotEqual(self.check_tag('v' + version, version.encode()).returncode, 0)
        for data in [b' 1.2', b'1. 2', b'1.2 \n', b'1.2\n\n', b'1.2\n3.4\n']:
            with self.subTest(data=data):
                self.assertNotEqual(self.check_tag('v1.2', data).returncode, 0)


GH = r'''#!/usr/bin/env python3
import json
from pathlib import Path
import sys

args = sys.argv[1:]
state = Path('releases.json')
releases = json.loads(state.read_text())
base = 'repos/example/Eligo/releases'


def draft():
    return next(release for release in releases if release['id'] == 42)


if args[0] == 'release' or '--method' in args:
    with Path('writes').open('a') as log:
        log.write((args[1] if args[0] == 'release' else args[args.index('--method') + 1]) + '\n')
if args[:2] == ['release', 'create']:
    assert '--draft' in args and '--verify-tag' in args and args[2] == 'v0.3'
    assert args[args.index('--notes-file') + 1] == '-'
    Path('notes').write_text(sys.stdin.read())
    releases.append(dict(tag_name='v0.3', draft=True, id=42, assets=[]))
elif args[0] == 'api' and 'repos/example/Eligo/commits/tags/v0.3' in args:
    sys.exit('HTTP 422: No commit found for SHA: tags/v0.3')
elif args[0] == 'api' and 'repos/example/Eligo/commits/refs/tags/v0.3' in args:
    print(json.dumps(dict(sha='original')))
elif args[0] == 'api' and base + '?per_page=100' in args:
    assert '--paginate' in args and '--slurp' in args
    if Path('query-error').exists():
        print('[[]]')
        sys.exit(1)
    if releases and Path('hide-draft-once').exists():
        Path('hide-draft-once').unlink()
        print('[[]]')
    else:
        print(json.dumps([[dict(tag_name='v0.2', draft=False, id=1)], releases]))
elif args[0] == 'api' and base + '/42' in args:
    stale = Path('stale-assets.json')
    if stale.exists():
        print(json.dumps(dict(draft(), assets=json.loads(stale.read_text()))))
        if not Path('persistent').exists():
            stale.unlink()
    else:
        print(json.dumps(draft()))
elif 'DELETE' in args:
    assets = draft()['assets']
    asset = next(a for a in assets if base + '/assets/' + str(a['id']) in args)
    assets.remove(asset)
elif '--input' in args:
    path = Path(args[args.index('--input') + 1])
    assert 'https://uploads.github.com/' + base + '/42/assets?name=' + path.name in args
    if path.suffix == '.sha256' and Path('interrupt').exists():
        sys.exit(1)
    assets = draft()['assets']
    assert all(a['name'] != path.name for a in assets)
    size = 0 if Path('empty').exists() else path.stat().st_size
    (Path('remote') / path.name).write_bytes(path.read_bytes())
    asset = dict(id=len(Path('writes').read_text().splitlines()), name=path.name, size=size, state='uploaded')
    assets.append(asset)
    print(json.dumps(asset))
    if path.suffix == '.sha256' and Path('previous-assets.json').exists():
        Path('previous-assets.json').rename('stale-assets.json')
else:
    sys.exit('Unexpected gh command: ' + repr(args))
state.write_text(json.dumps(releases))
'''


class ReleaseDraftTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        (self.root / 'gh').write_text(GH)
        (self.root / 'gh').chmod(0o755)
        (self.root / '.github').mkdir()
        shutil.copy(SCRIPTS.parent / '.github/release-notes.md', self.root / '.github')
        (self.root / 'remote').mkdir()
        self.archive = self.root / 'dist/release/Eligo-0.3-macos-universal.zip'
        self.archive.parent.mkdir(parents=True)
        self.checksum = self.archive.with_suffix('.zip.sha256')
        self.write_package(b'first build')
        self.state = self.root / 'releases.json'
        self.state.write_text('[]')
        self.writes = self.root / 'writes'

    def write_package(self, data):
        self.archive.write_bytes(data)
        self.checksum.write_text(f'{hashlib.sha256(data).hexdigest()}  {self.archive.name}\n')

    def run_draft(self, mode='upload', sha='original'):
        return subprocess.run([sys.executable, SCRIPTS / 'release-draft.py', mode], cwd=self.root,
                              env={'PATH': f'{self.root}:/usr/bin:/bin', 'GITHUB_REPOSITORY': 'example/Eligo',
                                   'GITHUB_REF_NAME': 'v0.3', 'GITHUB_SHA': sha},
                              capture_output=True, text=True)

    def test_interrupted_upload_resumes_on_the_same_draft_and_replaces_both_assets(self):
        (self.root / 'interrupt').touch()
        self.assertNotEqual(self.run_draft().returncode, 0)
        self.assertEqual(len(json.loads(self.state.read_text())[0]['assets']), 1)
        self.assertIn(self.archive.name, (self.root / 'notes').read_text())
        (self.root / 'interrupt').unlink()
        for data in (b'first build', b'fresh build'):
            self.write_package(data)
            result = self.run_draft()
            self.assertEqual(result.returncode, 0, result.stderr)
            draft, = json.loads(self.state.read_text())
            self.assertTrue(draft['draft'])
            self.assertCountEqual([a['name'] for a in draft['assets']],
                                  [self.archive.name, self.archive.name + '.sha256'])
            for path in (self.archive, self.checksum):
                self.assertEqual((self.root / 'remote' / path.name).read_bytes(), path.read_bytes())

    def test_delayed_draft_and_assets_are_read_again_without_repeating_writes(self):
        (self.root / 'hide-draft-once').touch()
        (self.root / 'previous-assets.json').write_text('[]')
        result = self.run_draft()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.writes.read_text().splitlines(), ['create', 'POST', 'POST'])

    def test_old_same_size_assets_do_not_confirm_a_replacement(self):
        initial = self.run_draft()
        self.assertEqual(initial.returncode, 0, initial.stderr)
        old = json.loads(self.state.read_text())[0]['assets']
        (self.root / 'previous-assets.json').write_text(json.dumps(old))
        (self.root / 'persistent').touch()
        self.write_package(b'fresh build')
        result = self.run_draft()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('not visible', result.stderr)
        self.assertEqual(self.writes.read_text().splitlines(),
                         ['create', 'POST', 'POST', 'DELETE', 'POST', 'DELETE', 'POST'])

    def test_published_release_stops_both_checks_without_writes(self):
        public = [dict(tag_name='v0.3', draft=False, id=42, assets=[])]
        self.state.write_text(json.dumps(public))
        for mode in ('check', 'upload'):
            self.assertNotEqual(self.run_draft(mode).returncode, 0)
            self.assertEqual(json.loads(self.state.read_text()), public)
            self.assertFalse(self.writes.exists())

    def test_untagged_draft_allows_creation_and_reuse_of_the_target(self):
        unrelated = dict(tag_name='', draft=True, id=7, assets=[])
        self.state.write_text(json.dumps([unrelated]))
        for mode in ('check', 'upload', 'upload'):
            result = self.run_draft(mode)
            self.assertEqual(result.returncode, 0, result.stderr)
        preserved, target = json.loads(self.state.read_text())
        self.assertEqual(preserved, unrelated)
        self.assertEqual(target['tag_name'], 'v0.3')
        self.assertEqual(len(target['assets']), 2)

    def test_malformed_release_data_or_ambiguous_drafts_prevent_writes(self):
        draft = dict(tag_name='v0.3', draft=True, id=42, assets=[])
        for releases in [[dict(draft, id=None)], [dict(draft, tag_name=None)], [dict(draft, draft=False, tag_name='')],
                         [draft, dict(draft, id=43)]]:
            with self.subTest(releases=releases):
                self.writes.unlink(missing_ok=True)
                self.state.write_text(json.dumps(releases))
                self.assertNotEqual(self.run_draft().returncode, 0)
                self.assertFalse(self.writes.exists())

    def test_query_failure_or_moved_tag_never_creates_a_draft(self):
        self.assertNotEqual(self.run_draft(sha='moved').returncode, 0)
        (self.root / 'query-error').touch()
        self.assertNotEqual(self.run_draft().returncode, 0)
        self.assertEqual(json.loads(self.state.read_text()), [])
        self.assertFalse(self.writes.exists())

    def test_remote_empty_assets_fail_verification(self):
        (self.root / 'empty').touch()
        self.assertNotEqual(self.run_draft().returncode, 0)
        self.assertEqual(len(json.loads(self.state.read_text())[0]['assets']), 2)


if __name__ == '__main__':
    unittest.main(verbosity=2)
