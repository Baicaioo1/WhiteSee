#!/usr/bin/env python3
"""Scoped cleanup of WhiteSee development copies; never reset LaunchServices."""
from pathlib import Path
import argparse
import hashlib
import json
import plistlib
import re
import shutil
import subprocess
import unicodedata
import zipfile

PROJECT = Path(__file__).resolve().parents[1]
BUILD = PROJECT / 'build'
INSTALLED = Path('/Applications/WhiteSee.app')
PERSONAL_APPS = Path.home() / 'Applications'
LSREGISTER = Path('/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister')
IDENTIFIER = 'local.baicai.yinglan'


def info_for(app):
    return plistlib.loads((app / 'Contents/Info.plist').read_bytes())


def owned(app):
    try:
        identifier = info_for(app).get('CFBundleIdentifier', '')
        return identifier == IDENTIFIER or identifier.startswith(IDENTIFIER + '.')
    except (OSError, ValueError):
        return False


def unregister(app):
    result = subprocess.run([str(LSREGISTER), '-u', str(app)], capture_output=True, text=True)
    if result.returncode and '-10814' not in result.stdout + result.stderr:
        raise RuntimeError('Cannot unregister ' + str(app) + ': ' + result.stdout + result.stderr)


def registrations():
    dump = subprocess.check_output([str(LSREGISTER), '-dump'], text=True)
    matches = []
    for block in re.split(r'\n-{20,}\n', dump):
        identifier = re.search(r'^identifier:\s+(\S+)\s*$', block, re.M)
        path = re.search(r'^path:\s+(.+?)\s+\(0x[0-9a-f]+\)\s*$', block, re.M)
        if identifier and path and (identifier[1] == IDENTIFIER or identifier[1].startswith(IDENTIFIER + '.')):
            matches.append({'path': path[1], 'identifier': identifier[1]})
    return matches


def running(app):
    binary = app / 'Contents/MacOS' / info_for(app)['CFBundleExecutable']
    result = subprocess.run(['/usr/sbin/lsof', '-t', str(binary)], capture_output=True, text=True)
    if result.returncode not in (0, 1):
        raise RuntimeError('Cannot determine whether app is in use: ' + str(app))
    return bool(result.stdout.strip())


def manifest(app):
    return {str(p.relative_to(app)): hashlib.sha256(p.read_bytes()).hexdigest() for p in app.rglob('*') if p.is_file()}


def archive(app):
    destination = PROJECT / '版本备份'
    destination.mkdir(exist_ok=True)
    target = destination / (app.name.lstrip('.') + '.zip')
    expected = manifest(app)
    if not target.exists():
        partial = target.with_suffix('.zip.partial')
        subprocess.run(['/usr/bin/ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', str(app), str(partial)], check=True)
        partial.replace(target)
    with zipfile.ZipFile(target) as saved:
        entries = {}
        for entry in saved.infolist():
            name = entry.filename
            if not entry.flag_bits & 0x800:
                try:
                    name = name.encode('cp437').decode('utf-8')
                except (UnicodeEncodeError, UnicodeDecodeError):
                    pass
            entries[unicodedata.normalize('NFC', name)] = entry
        for name, digest in expected.items():
            key = unicodedata.normalize('NFC', app.name + '/' + name)
            assert hashlib.sha256(saved.read(entries[key])).hexdigest() == digest, 'Backup verification failed'
    return target


def known_path(path):
    return path.is_relative_to(BUILD) or (
        path.parent in (PERSONAL_APPS, INSTALLED.parent) and path.name.startswith(('.WhiteSee-backup-', '.映览-backup-'))
    ) or str(path).startswith(('/private/tmp/yinglan-validation-', '/private/tmp/yinglan-release-', '/private/tmp/whitesee-selftest-app-', '/Volumes/WhiteSee', '/Volumes/映览')) or (path.parent in (PERSONAL_APPS, INSTALLED.parent) and path.name in ('WhiteSee.app', '映览.app') and not path.exists())


def clear_test_data():
    # Do not remove a live test's preferences or graphics cache.
    commands = subprocess.check_output(['/bin/ps', '-axo', 'comm='], text=True)
    active = set()
    for command in commands.splitlines():
        if '自检.app/Contents/MacOS/' not in command:
            continue
        bundle = Path(command.strip()).parents[2]
        if not owned(bundle):
            return []  # An unlinked running test cannot be identified safely.
        active.add(info_for(bundle)['CFBundleIdentifier'])
    removed = []
    for relative in ('Library/Preferences', 'Library/Caches', 'Library/Saved Application State'):
        root = Path.home() / relative
        for path in root.glob(IDENTIFIER + '.selftest.*'):
            domain = path.name.removesuffix('.plist').removesuffix('.savedState')
            if not re.fullmatch(r'local\.baicai\.yinglan\.selftest\.[0-9a-f]{12}', domain) or domain in active or path.is_symlink():
                continue
            if relative == 'Library/Preferences':
                result = subprocess.run(['/usr/bin/defaults', 'delete', domain], capture_output=True, text=True)
                if result.returncode and path.exists() and 'not found' not in result.stdout + result.stderr:
                    raise RuntimeError('Could not remove isolated test preferences: ' + domain + ': ' + result.stderr)
                # defaults may leave an empty plist even after successfully deleting its domain.
                path.unlink(missing_ok=True)
            elif path.is_dir():
                shutil.rmtree(path)
            else:
                path.unlink()
            removed.append(str(path))
    return removed


def cleanup(include_build=False):
    report = {'removed': [], 'archives': [], 'in_use_preserved': [], 'unregistered': [], 'remaining_registrations': []}
    candidates = list(BUILD.rglob('*.app'))
    for root in (PERSONAL_APPS, INSTALLED.parent):
        candidates += list(root.glob('.WhiteSee-backup-*.app'))
        candidates += list(root.glob('.映览-backup-*.app'))
    for app in sorted(set(candidates)):
        if app.is_symlink() or not owned(app):
            continue
        unregister(app); report['unregistered'].append(str(app))
        if app == BUILD / 'WhiteSee.app':
            if not include_build:
                continue
            assert INSTALLED.exists() and manifest(app) == manifest(INSTALLED), 'Keep build unless installed bytes match'
        if running(app):
            report['in_use_preserved'].append(str(app))
            continue
        if app.parent in (PERSONAL_APPS, INSTALLED.parent):
            report['archives'].append(str(archive(app)))
        shutil.rmtree(app)
        report['removed'].append(str(app))
    qa = BUILD / 'qa-runs'
    if qa.exists():
        for path in sorted(qa.rglob('*'), key=lambda p: len(p.parts), reverse=True):
            if path.is_dir() and not any(path.iterdir()):
                path.rmdir()
        if not any(qa.iterdir()):
            qa.rmdir()
    regs = registrations()
    unregistered_known = False
    for record in regs:
        path = Path(record['path'])
        if path != INSTALLED and known_path(path):
            unregister(path); report['unregistered'].append(str(path))
            unregistered_known = True
    reregistered_installed = False
    if owned(INSTALLED):
        subprocess.run([str(LSREGISTER), '-f', str(INSTALLED)], check=True, capture_output=True)
        reregistered_installed = True
    report['remaining_registrations'] = registrations() if (unregistered_known or reregistered_installed) else regs
    report['test_data_removed'] = clear_test_data()
    (BUILD / '应用副本清理记录.json').write_text(json.dumps(report, ensure_ascii=False, indent=2))
    print('CLEANUP: removed', len(report['removed']), 'archived', len(report['archives']), 'running preserved', len(report['in_use_preserved']), 'remaining registrations', len(report['remaining_registrations']), flush=True)
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--include-build', action='store_true')
    parser.add_argument('--inspect', action='store_true')
    args = parser.parse_args()
    if args.inspect:
        print(json.dumps(registrations(), ensure_ascii=False, indent=2))
        raise SystemExit(0)
    cleanup(args.include_build)
