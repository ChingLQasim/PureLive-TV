#!/usr/bin/env python3
"""Generate and verify assets/version.json and assets/releases.json for Android TV releases.

Validates outputs with integrity_manifest.prepare_manifest(..., generate=False) before writing,
so malformed or mismatched artifact/checksum metadata fails fast without touching the feed.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import integrity_manifest as manifest  # noqa: E402

REPO_PATTERN = re.compile(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')
DATE_PATTERN = re.compile(r'^\d{4}-\d{2}-\d{2}$')
AUTHOR_PATTERN = re.compile(r'^[A-Za-z0-9-]+$')


def _parse_bool(value: str) -> bool:
    lowered = value.strip().lower()
    if lowered == 'true':
        return True
    if lowered == 'false':
        return False
    raise argparse.ArgumentTypeError(f'expected true or false, got: {value!r}')


def _version_tuple(version: str) -> tuple[int, ...]:
    normalized = manifest.version_name(version, 'version')
    return tuple(int(part) for part in normalized.split('.'))


def _version_num(version: str, build: int) -> int:
    parts = list(_version_tuple(version))
    while len(parts) < 3:
        parts.append(0)
    major, minor, patch = parts[0], parts[1], parts[2]
    return major * 100_000_000 + minor * 1_000_000 + patch * 10_000 + build


def _sha256_and_size(path: Path) -> tuple[int, str]:
    if path.is_symlink() or not path.is_file():
        raise manifest.ManifestError(f'安装包必须是普通文件：{path}')
    digest = hashlib.sha256()
    size = 0
    with path.open('rb') as handle:
        while chunk := handle.read(1024 * 1024):
            size += len(chunk)
            digest.update(chunk)
    return manifest.exact_integer(size, f'{path.name}.size_bytes'), digest.hexdigest()


def _load_existing_releases(path: Path) -> list[dict]:
    if not path.exists():
        return []
    raw = manifest.read_json(path)
    if not isinstance(raw, list):
        raise manifest.ManifestError(f'{path} 根节点必须是列表')
    return [entry for entry in raw if isinstance(entry, dict)]


def _write_json(path: Path, data: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f'.{path.name}.tmp')
    try:
        with tmp.open('w', encoding='utf-8') as handle:
            json.dump(data, handle, ensure_ascii=False, indent=2, allow_nan=False)
            handle.write('\n')
            handle.flush()
            os.fsync(handle.fileno())
        tmp.replace(path)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def build_feed(
    *,
    repo: str,
    version: str,
    build: int,
    tag: str,
    prerelease: bool,
    artifacts: Path,
    sums: Path,
    existing_releases: list[dict],
    date: str,
    author: str,
    notes: str,
) -> tuple[dict, list[dict]]:
    if not REPO_PATTERN.fullmatch(repo):
        raise manifest.ManifestError(f'无效仓库名：{repo}')
    if not DATE_PATTERN.fullmatch(date):
        raise manifest.ManifestError(f'无效日期格式（需要 YYYY-MM-DD）：{date}')
    if not AUTHOR_PATTERN.fullmatch(author):
        raise manifest.ManifestError(f'无效 GitHub 作者名：{author}')

    clean_version = manifest.version_name(version, 'version')
    valid_build = manifest.exact_integer(build, 'build')
    apk_name = f'PureLive-{clean_version}-{valid_build}-android-arm64-v8a-release.apk'
    apk_path = artifacts / apk_name
    size_bytes, sha256 = _sha256_and_size(apk_path)

    if sums.is_symlink() or not sums.is_file():
        raise manifest.ManifestError(f'校验文件不存在：{sums}')
    parsed_sums = manifest.parse_sums(sums.read_text(encoding='utf-8'))
    if parsed_sums.get(apk_name) != sha256:
        raise manifest.ManifestError(f'SHA256SUMS 与安装包摘要不一致：{apk_name}')

    download_url = f'https://github.com/{repo}/releases/tag/{tag}'
    release_base = f'https://github.com/{repo}/releases/download/{tag}/'
    version_num = _version_num(clean_version, valid_build)
    changelog = notes.strip() or f'PureLive TV {tag}'

    android_block = {
        'version': clean_version,
        'build_number': valid_build,
        'version_num': version_num,
        'version_desc': changelog,
        'prerelease': prerelease,
        'download_url': download_url,
        'android_abis': ['arm64-v8a'],
    }
    pointer = {
        **android_block,
        'platforms': {
            'android': dict(android_block),
        },
        'windows_msix_available': False,
    }

    size_display = f'{size_bytes / (1024 * 1024):.2f}mb'
    new_entry = {
        'version': clean_version,
        'build_number': valid_build,
        'title': f'PureLive TV {tag}',
        'date': date,
        'github': download_url,
        'author': {
            'name': author,
            'avatar': f'https://github.com/{author}.png',
            'profile': f'https://github.com/{author}',
        },
        'changelog': changelog,
        'files': [
            {
                'name': 'SHA256SUMS.txt',
                'size': '0.00mb',
                'downloads': 0,
                'url': f'{release_base}SHA256SUMS.txt',
            },
            {
                'name': apk_name,
                'size': size_display,
                'downloads': 0,
                'url': f'{release_base}{apk_name}',
                'size_bytes': size_bytes,
                'sha256': sha256,
            },
        ],
    }

    kept = [
        entry
        for entry in existing_releases
        if isinstance(entry.get('version'), str)
        and manifest.version_name(entry['version'], 'existing.version') != clean_version
    ]
    releases = [new_entry, *kept]
    releases.sort(
        key=lambda item: (str(item.get('date', '')), _version_tuple(str(item['version']))),
        reverse=True,
    )

    verified = manifest.prepare_manifest(releases, pointer, artifacts, sums, tag, generate=False)
    return pointer, verified


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='生成并校验 PureLive TV 自动更新元数据')
    parser.add_argument('--repo', required=True)
    parser.add_argument('--version', required=True)
    parser.add_argument('--build', required=True, type=int)
    parser.add_argument('--tag', required=True)
    parser.add_argument('--prerelease', required=True, type=_parse_bool)
    parser.add_argument('--artifacts', required=True, type=Path)
    parser.add_argument('--sums', required=True, type=Path)
    parser.add_argument('--version-out', required=True, type=Path)
    parser.add_argument('--releases-out', required=True, type=Path)
    parser.add_argument('--date', default=dt.datetime.now(dt.UTC).strftime('%Y-%m-%d'))
    parser.add_argument('--author', required=True)
    parser.add_argument('--notes-file', type=Path)
    args = parser.parse_args(argv)

    notes = ''
    if args.notes_file is not None and args.notes_file.is_file():
        notes = args.notes_file.read_text(encoding='utf-8')

    try:
        existing = _load_existing_releases(args.releases_out)
        pointer, releases = build_feed(
            repo=args.repo,
            version=args.version,
            build=args.build,
            tag=args.tag,
            prerelease=args.prerelease,
            artifacts=args.artifacts,
            sums=args.sums,
            existing_releases=existing,
            date=args.date,
            author=args.author,
            notes=notes,
        )
        _write_json(args.version_out, pointer)
        _write_json(args.releases_out, releases)
        print(f'update-feed: updated {args.version_out} and {args.releases_out} for {args.tag}')
        return 0
    except (OSError, ValueError) as error:
        print(f'update-feed: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
