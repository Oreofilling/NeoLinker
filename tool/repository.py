#!/usr/bin/env python3
"""Check source hygiene or remove reproducible build and verification artifacts."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parent.parent
ARTIFACT_DIRS = {
    '.dart_tool', '.pub', '.pub-cache', '.ruff_cache', '__pycache__',
    'build', 'coverage', 'Pods', 'ephemeral', '.plugin_symlinks',
}
ARTIFACT_FILES = {
    '.packages', '.flutter-plugins', '.flutter-plugins-dependencies',
    'pubspec.lock', 'GeneratedPluginRegistrant.swift',
    'generated_plugin_registrant.cc', 'generated_plugin_registrant.h',
    'generated_plugins.cmake',
}
HAN = re.compile('[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff'
                 '\U00020000-\U0002fa1f\U00030000-\U000323af]')


def is_artifact(path):
    return (any(part in ARTIFACT_DIRS for part in path.parts)
            or path.name in ARTIFACT_FILES
            or path.suffix in {'.pyc', '.log', '.tmp', '.bak', '.iml'}
            or path.name == '.DS_Store'
            or path.parts[:2] == ('docs', 'gate-records')
            or (path.parent == Path('apps/desktop_app/lib/l10n')
                and path.name.startswith('app_localizations')
                and path.suffix == '.dart'))


def check():
    names = subprocess.check_output(
        ['git', 'ls-files', '--cached', '--others', '--exclude-standard', '-z'],
        cwd=ROOT,
    ).decode('utf-8').split('\0')
    failures = []
    for name in sorted(set(names) - {''}):
        path = ROOT / name
        if not path.is_file():
            continue  # Deleted files can still be present in the Git index.
        if is_artifact(Path(name)):
            failures.append(f'{name}: generated or temporary artifact')
        if path.suffix in {'.md', '.arb'}:
            continue  # Documentation and translations may contain localized text.
        try:
            source = path.read_text(encoding='utf-8')
        except UnicodeDecodeError:
            continue  # Fonts and application artwork are intentional binary assets.
        for number, line in enumerate(source.splitlines(), 1):
            if HAN.search(line):
                failures.append(f'{name}:{number}: source must use English')
    for failure in failures:
        print(failure)
    if not failures:
        print('Repository source hygiene passed.')
    return bool(failures)


def clean(dry_run):
    paths = []
    for directory, dirs, files in os.walk(ROOT, followlinks=False):
        dirs[:] = sorted(d for d in dirs if d != '.git')
        for name in list(dirs):
            path = Path(directory) / name
            if (name in ARTIFACT_DIRS
                    or path.relative_to(ROOT) == Path('docs/gate-records')):
                paths.append(path)
                dirs.remove(name)
        for name in sorted(files):
            path = Path(directory) / name
            if is_artifact(path.relative_to(ROOT)):
                paths.append(path)
    for path in paths:
        print(f'{"Would remove" if dry_run else "Removing"} {path.relative_to(ROOT)}')
        if dry_run:
            continue
        if path.is_symlink() or path.is_file():
            path.unlink()
        else:
            shutil.rmtree(path)
    print(f'{len(paths)} artifact paths {"found" if dry_run else "removed"}.')
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['check', 'clean'])
    parser.add_argument('--dry-run', action='store_true', help='Preview cleanup only')
    args = parser.parse_args()
    if args.dry_run and args.command != 'clean':
        parser.error('--dry-run requires clean')
    return clean(args.dry_run) if args.command == 'clean' else check()


if __name__ == '__main__':
    raise SystemExit(main())
