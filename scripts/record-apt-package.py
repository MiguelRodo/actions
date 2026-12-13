"""Append one publication or verified removal to a distribution's permanent ledger."""
import hashlib
import json
import re
import sys
from pathlib import Path
from urllib.parse import quote

from render_archive import render


def record(root, path, package, version, arch, repo, tag, status, commit=None):
    ledger, page = root / 'archive.json', root / 'ARCHIVE.md'
    if ledger.is_symlink() or page.is_symlink() or (page.exists() and not ledger.exists()):
        sys.exit('Unsafe or incomplete APT archive')
    data = json.loads(ledger.read_text()) if ledger.exists() else {'schema': 1, 'records': []}
    if data.get('schema') != 1 or not isinstance(data.get('records'), list):
        sys.exit('Unsupported APT archive schema')
    if commit and not re.fullmatch('[0-9a-f]{40}', commit):
        sys.exit('Invalid source commit')
    with (root / path).open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
        size = (root / path).stat().st_size
    index = root / f'dists/stable/main/binary-{arch}/Packages'
    required = {f'Filename: {path}', f'SHA256: {digest}', f'Package: {package}',
                f'Version: {version}', f'Architecture: {arch}', f'Size: {size}'}
    if not any(required.issubset(entry.splitlines()) for entry in index.read_text().split('\n\n')):
        sys.exit(f'Conflicting APT publication or missing index entry for {path}')
    item = dict(package=package, version=version, architecture=arch, filename=path.name,
                size=size, sha256=digest, repository=repo, tag=tag,
                asset_url=f'https://github.com/{repo}/releases/download/{quote(tag, safe="")}/{quote(path.name)}',
                source_commit=commit or None, apt_evidence=str(path), status=status)
    records = data['records']
    latest = None
    for old in records:
        if old['filename'] == path.name and old['apt_evidence'] and old['sha256'] != digest:
            sys.exit(f'Conflicting APT publication for filename {path.name}')
        if (old['package'], old['version'], old['architecture']) != (package, version, arch):
            continue
        if old['sha256'] != digest and old['apt_evidence']:
            sys.exit(f'Conflicting APT publication for {path}')
        if (old['filename'], old['repository'], old['tag'], old['sha256']) == (path.name, repo, tag, digest):
            latest = old
    if latest:
        if latest['status'] == 'verified' and status == 'unverified':
            return
        if not commit:
            item['source_commit'] = latest['source_commit']
        if latest == item:
            return
    records.append(item)
    page.write_text(render(records))
    ledger.write_text(json.dumps(data, indent=2, sort_keys=True) + '\n')


if __name__ == '__main__':
    record(Path(sys.argv[1]), Path(sys.argv[2]), *sys.argv[3:])
