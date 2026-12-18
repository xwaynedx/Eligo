#!/usr/bin/env python3
"""Check a release tag or replace the two assets on its GitHub draft."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time


def gh_api(endpoint, *args):
    return json.loads(subprocess.check_output(['gh', 'api', endpoint, *args]))


def valid_id(value):
    return type(value) is int and value > 0


def visibility_checks():
    # Only successful writes may take time to appear. Never retry a write or an API error.
    yield
    for delay in (1, 2, 4):
        time.sleep(delay)
        yield


def find_draft(releases, tag):
    # The by-tag REST endpoint only finds published releases. Only a successful
    # scan with write access can establish that there is no draft to reuse.
    pages = gh_api(f'{releases}?per_page=100', '--paginate', '--slurp')
    if not isinstance(pages, list) or not pages or not all(isinstance(page, list) for page in pages):
        sys.exit('Invalid releases response.')
    draft_id = None
    for page in pages:
        for release in page:
            if (not isinstance(release, dict) or not isinstance(release.get('tag_name'), str)
                    or not valid_id(release.get('id')) or type(release.get('draft')) is not bool
                    or (not release['tag_name'] and not release['draft'])):
                sys.exit('Invalid entry in releases response.')
            if release['tag_name'] != tag:
                continue
            if not release['draft']:
                sys.exit(f'{tag} is already published.')
            if draft_id is not None:
                sys.exit(f'Multiple drafts found for {tag}.')
            draft_id = release['id']
    return draft_id


def draft_assets(endpoint, tag):
    release = gh_api(endpoint)
    if release['tag_name'] != tag or release['draft'] is not True:
        sys.exit(f'Release is no longer a draft for {tag}.')
    assets = release['assets']
    if not isinstance(assets, list) or any(not valid_id(asset['id']) for asset in assets):
        sys.exit('Invalid draft assets response.')
    return {asset['name']: asset for asset in assets}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=['check', 'upload'])
    args = parser.parse_args()
    repo = os.environ['GITHUB_REPOSITORY']
    tag = os.environ['GITHUB_REF_NAME']
    releases = f'repos/{repo}/releases'
    draft_id = find_draft(releases, tag)
    if args.mode == 'check':
        return

    version = tag[1:]
    archive = Path('dist/release') / f'Eligo-{version}-macos-universal.zip'
    checksum = archive.with_suffix('.zip.sha256')
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    if not archive.stat().st_size or checksum.read_bytes() != f'{digest}  {archive.name}\n'.encode():
        sys.exit('Downloaded release artifact does not match its SHA-256 manifest.')
    if gh_api(f'repos/{repo}/commits/refs/tags/{tag}')['sha'] != os.environ['GITHUB_SHA']:
        sys.exit(f'{tag} no longer points to the tested commit.')

    if draft_id is None:
        notes = Path('.github/release-notes.md').read_text().replace('{{VERSION}}', version)
        subprocess.run(['gh', 'release', 'create', tag, '--repo', repo, '--draft', '--verify-tag',
                        '--title', f'Eligo {version}', '--notes-file', '-'], input=notes, text=True, check=True)
        for _ in visibility_checks():
            draft_id = find_draft(releases, tag)
            if draft_id is not None:
                break
        else:
            sys.exit(f'Created draft for {tag} is not visible.')

    # Keep writes bound to this draft ID even if another release appears.
    endpoint = f'{releases}/{draft_id}'
    uploaded_ids = {}
    for path in (archive, checksum):
        existing = draft_assets(endpoint, tag).get(path.name)
        if existing:
            subprocess.run(['gh', 'api', '--method', 'DELETE', f"{releases}/assets/{existing['id']}"], check=True)
            draft_assets(endpoint, tag)
        uploaded = gh_api(f'https://uploads.github.com/{endpoint}/assets?name={path.name}',
                          '--method', 'POST', '--header', 'Content-Type: application/octet-stream',
                          '--input', str(path))
        if uploaded['name'] != path.name or not valid_id(uploaded['id']):
            sys.exit(f'Invalid upload response for {path.name}.')
        uploaded_ids[path.name] = uploaded['id']

    # A stale read can contain the previous files with identical names and sizes.
    for _ in visibility_checks():
        assets = draft_assets(endpoint, tag)
        if all(name in assets and assets[name]['id'] == asset_id for name, asset_id in uploaded_ids.items()):
            break
    else:
        sys.exit(f'New draft assets for {tag} are not visible.')
    for path in (archive, checksum):
        asset = assets[path.name]
        if asset['state'] != 'uploaded' or asset['size'] != path.stat().st_size:
            sys.exit(f'Incomplete draft asset: {path.name}')
    print(f'Verified both assets on draft {tag}. Download and verify them before publishing manually.')


if __name__ == '__main__':
    main()
