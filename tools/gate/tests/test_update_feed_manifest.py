"""Offline unit tests for tools/release/update_feed_manifest.py."""
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'release'))

import integrity_manifest as manifest  # noqa: E402
import update_feed_manifest as feed  # noqa: E402


class UpdateFeedManifestTest(unittest.TestCase):
    def _write_artifact(self, directory: Path, version: str, build: int, payload: bytes) -> tuple[str, Path, str]:
        for child in directory.iterdir():
            child.unlink()
        name = f'PureLive-{version}-{build}-android-arm64-v8a-release.apk'
        (directory / name).write_bytes(payload)
        digest = hashlib.sha256(payload).hexdigest()
        sums = directory / 'SHA256SUMS.txt'
        sums.write_text(f'{digest}  {name}\n', encoding='utf-8')
        return name, sums, digest

    def test_fresh_prerelease_generation_and_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            artifacts = root / 'dist'
            artifacts.mkdir()
            version_out = root / 'assets' / 'version.json'
            releases_out = root / 'assets' / 'releases.json'
            notes_file = root / 'notes.md'
            notes_file.write_text('- 首个测试版\n', encoding='utf-8')
            payload = b'apk-bytes-0.1.0-build-1'
            apk_name, sums, digest = self._write_artifact(artifacts, '0.1.0', 1, payload)

            rc = feed.main([
                '--repo', 'ChingLQasim/PureLive-TV',
                '--version', '0.1.0',
                '--build', '1',
                '--tag', 'v0.1.0+1',
                '--prerelease', 'true',
                '--artifacts', str(artifacts),
                '--sums', str(sums),
                '--version-out', str(version_out),
                '--releases-out', str(releases_out),
                '--date', '2026-12-23',
                '--author', 'ChingLQasim',
                '--notes-file', str(notes_file),
            ])
            self.assertEqual(rc, 0)

            pointer = json.loads(version_out.read_text(encoding='utf-8'))
            releases = json.loads(releases_out.read_text(encoding='utf-8'))

            self.assertEqual(pointer['version'], '0.1.0')
            self.assertEqual(pointer['build_number'], 1)
            self.assertEqual(pointer['version_num'], 1_000_001)
            self.assertTrue(pointer['prerelease'])
            self.assertEqual(pointer['android_abis'], ['arm64-v8a'])
            self.assertEqual(list(pointer['platforms']), ['android'])
            self.assertEqual(pointer['version_desc'], '- 首个测试版')
            self.assertFalse(pointer['windows_msix_available'])

            self.assertEqual(len(releases), 1)
            entry = releases[0]
            self.assertEqual(entry['version'], '0.1.0')
            self.assertEqual(entry['build_number'], 1)
            self.assertEqual(entry['title'], 'PureLive TV v0.1.0+1')
            self.assertEqual(entry['date'], '2026-12-23')
            self.assertEqual(entry['files'][0]['name'], 'SHA256SUMS.txt')
            self.assertNotIn('sha256', entry['files'][0])
            self.assertNotIn('size_bytes', entry['files'][0])
            self.assertEqual(entry['files'][1]['name'], apk_name)
            self.assertEqual(entry['files'][1]['size_bytes'], len(payload))
            self.assertEqual(entry['files'][1]['sha256'], digest)

            manifest.prepare_manifest(releases, pointer, artifacts, sums, 'v0.1.0+1', generate=False)

    def test_append_newer_release_preserves_history_sorted_newest_first(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            artifacts = root / 'dist'
            artifacts.mkdir()
            version_out = root / 'assets' / 'version.json'
            releases_out = root / 'assets' / 'releases.json'

            _, sums1, _ = self._write_artifact(artifacts, '0.1.0', 1, b'first')
            self.assertEqual(feed.main([
                '--repo', 'ChingLQasim/PureLive-TV',
                '--version', '0.1.0',
                '--build', '1',
                '--tag', 'v0.1.0+1',
                '--prerelease', 'true',
                '--artifacts', str(artifacts),
                '--sums', str(sums1),
                '--version-out', str(version_out),
                '--releases-out', str(releases_out),
                '--date', '2026-12-23',
                '--author', 'ChingLQasim',
            ]), 0)

            _, sums2, _ = self._write_artifact(artifacts, '0.2.0', 2, b'second')
            self.assertEqual(feed.main([
                '--repo', 'ChingLQasim/PureLive-TV',
                '--version', '0.2.0',
                '--build', '2',
                '--tag', 'v0.2.0+2',
                '--prerelease', 'true',
                '--artifacts', str(artifacts),
                '--sums', str(sums2),
                '--version-out', str(version_out),
                '--releases-out', str(releases_out),
                '--date', '2026-12-24',
                '--author', 'ChingLQasim',
            ]), 0)

            releases = json.loads(releases_out.read_text(encoding='utf-8'))
            self.assertEqual([item['version'] for item in releases], ['0.2.0', '0.1.0'])
            pointer = json.loads(version_out.read_text(encoding='utf-8'))
            manifest.prepare_manifest(releases, pointer, artifacts, sums2, 'v0.2.0+2', generate=False)

    def test_rerelease_same_version_replaces_without_duplicates(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            artifacts = root / 'dist'
            artifacts.mkdir()
            version_out = root / 'assets' / 'version.json'
            releases_out = root / 'assets' / 'releases.json'

            _, sums1, _ = self._write_artifact(artifacts, '0.1.0', 1, b'old-build')
            self.assertEqual(feed.main([
                '--repo', 'ChingLQasim/PureLive-TV',
                '--version', '0.1.0',
                '--build', '1',
                '--tag', 'v0.1.0+1',
                '--prerelease', 'true',
                '--artifacts', str(artifacts),
                '--sums', str(sums1),
                '--version-out', str(version_out),
                '--releases-out', str(releases_out),
                '--date', '2026-12-23',
                '--author', 'ChingLQasim',
            ]), 0)

            new_payload = b'rebuilt-payload-bytes'
            _, sums2, new_digest = self._write_artifact(artifacts, '0.1.0', 1, new_payload)
            self.assertEqual(feed.main([
                '--repo', 'ChingLQasim/PureLive-TV',
                '--version', '0.1.0',
                '--build', '1',
                '--tag', 'v0.1.0+1',
                '--prerelease', 'true',
                '--artifacts', str(artifacts),
                '--sums', str(sums2),
                '--version-out', str(version_out),
                '--releases-out', str(releases_out),
                '--date', '2026-12-23',
                '--author', 'ChingLQasim',
            ]), 0)

            releases = json.loads(releases_out.read_text(encoding='utf-8'))
            self.assertEqual(len(releases), 1)
            self.assertEqual(releases[0]['files'][1]['sha256'], new_digest)
            self.assertEqual(releases[0]['files'][1]['size_bytes'], len(new_payload))

    def test_stable_release_sets_prerelease_false(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            artifacts = root / 'dist'
            artifacts.mkdir()
            version_out = root / 'assets' / 'version.json'
            releases_out = root / 'assets' / 'releases.json'

            _, sums, _ = self._write_artifact(artifacts, '1.0.0', 10, b'stable-release')
            self.assertEqual(feed.main([
                '--repo', 'ChingLQasim/PureLive-TV',
                '--version', '1.0.0',
                '--build', '10',
                '--tag', 'v1.0.0+10',
                '--prerelease', 'false',
                '--artifacts', str(artifacts),
                '--sums', str(sums),
                '--version-out', str(version_out),
                '--releases-out', str(releases_out),
                '--date', '2027-01-01',
                '--author', 'ChingLQasim',
            ]), 0)

            pointer = json.loads(version_out.read_text(encoding='utf-8'))
            self.assertFalse(pointer['prerelease'])
            self.assertEqual(pointer['version_num'], 100_000_010)
            self.assertFalse(pointer['platforms']['android']['prerelease'])


if __name__ == '__main__':
    unittest.main()
