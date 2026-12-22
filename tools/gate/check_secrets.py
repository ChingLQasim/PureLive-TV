#!/usr/bin/env python3
"""Secret and sensitive-file audit for tracked repository files.

Never prints matched secret contents; reports only `<path>:<line>: <rule>` or
`<path>: forbidden filename`. Runs in `.git/hooks/pre-push`, `tools/gate/gate.sh`,
and GitHub Actions workflows. Standard library only.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SELF = 'tools/gate/check_secrets.py'

ALLOWED_ENV_FILES = frozenset({'toolchain.env'})
ALLOWED_PEM_FILES = frozenset({'apps/pure_live/assets/certificates/mozilla-ca-bundle.pem'})

FORBIDDEN_BASENAMES = frozenset({
    'key.properties',
    'id_rsa',
    'id_ed25519',
})

FORBIDDEN_SUFFIXES = (
    '.jks',
    '.keystore',
    '.p12',
    '.pfx',
    '.key',
    '.csr',
    '.p8',
    '.mobileprovision',
    '.provisionprofile',
)

# (rule_name, compiled_regex, path_skip_predicate)
RULES: list[tuple[str, re.Pattern[str], str]] = [
    (
        'private-key-header',
        re.compile(r'BEGIN (?:RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY'),
        'all',
    ),
    (
        'github-or-cloud-token',
        re.compile(r'(?:ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|ghs_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16})'),
        'all',
    ),
    (
        'session-cookie',
        re.compile(r'(?:SESSDATA=[A-Za-z0-9%_,.-]{16,}|acf_auth=[A-Za-z0-9%_,.-]{16,}|bili_jct=[A-Za-z0-9]{16,})'),
        'non_test_fixture',
    ),
    (
        'local-lan-ip',
        re.compile(r'192\.168\.31\.'),
        'all',
    ),
    (
        'hardcoded-keystore-password',
        re.compile(r'^\s*(?:storePassword|keyPassword)\s*=\s*(?!keystoreProperties\.getProperty\()\S+'),
        'non_workflow_docs',
    ),
]


def is_forbidden_filename(rel: str) -> bool:
    name = Path(rel).name
    lower = name.lower()
    if lower in FORBIDDEN_BASENAMES:
        return True
    if lower.endswith(FORBIDDEN_SUFFIXES):
        return True
    if (lower == '.env' or lower.endswith('.env')) and rel not in ALLOWED_ENV_FILES:
        return True
    if lower.endswith('.pem') and rel not in ALLOWED_PEM_FILES:
        return True
    return False


def rule_applies(scope: str, rel: str) -> bool:
    if scope == 'all':
        return True
    if scope == 'non_test_fixture':
        parts = Path(rel).parts
        if 'fixtures' in parts:
            return False
        if any('test' in part.lower() for part in parts):
            return False
        return True
    if scope == 'non_workflow_docs':
        if rel.startswith('.github/workflows/') or rel.startswith('docs/'):
            return False
        return True
    return True


def tracked_files() -> list[str]:
    out = subprocess.check_output(['git', '-C', str(ROOT), 'ls-files', '-z'])
    return [p.decode('utf-8', errors='surrogateescape') for p in out.split(b'\0') if p]


def main() -> int:
    files = tracked_files()
    findings: list[str] = []

    for rel in files:
        if is_forbidden_filename(rel):
            findings.append(f'{rel}: forbidden filename')
            continue
        if rel == SELF:
            continue
        path = ROOT / rel
        if not path.is_file():
            continue
        try:
            raw = path.read_bytes()
        except OSError:
            continue
        if b'\x00' in raw:
            continue
        text = raw.decode('utf-8', errors='ignore')
        active = [(name, rx) for name, rx, scope in RULES if rule_applies(scope, rel)]
        if not active:
            continue
        for lineno, line in enumerate(text.splitlines(), start=1):
            for name, rx in active:
                if rx.search(line):
                    findings.append(f'{rel}:{lineno}: {name}')

    if findings:
        for item in findings:
            print(f'check_secrets: {item}', file=sys.stderr)
        print(f'check_secrets: {len(findings)} issue(s) found across {len(files)} tracked files', file=sys.stderr)
        return 1

    print(f'check_secrets: {len(files)} tracked files, 0 issues')
    return 0


if __name__ == '__main__':
    sys.exit(main())
