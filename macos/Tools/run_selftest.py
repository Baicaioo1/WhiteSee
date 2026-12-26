#!/usr/bin/env python3
"""Test an isolated app without image-handler claims; always remove it on exit."""
from pathlib import Path
import hashlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid
from app_hygiene import unregister, cleanup

project = Path(__file__).resolve().parents[1]
source = project / 'build/WhiteSee.app'
run_id = uuid.uuid4().hex[:12]
source_hash = hashlib.sha256((source / 'Contents/MacOS/WhiteSee').read_bytes()).hexdigest()
log = project / 'build/最新自检记录.txt'
code = 1
with tempfile.TemporaryDirectory(prefix='whitesee-selftest-app-') as temporary:
    app = Path(temporary) / 'WhiteSee自检.app'
    try:
        shutil.copytree(source, app, symlinks=True)
        binary = app / 'Contents/MacOS/WhiteSee'
        assert hashlib.sha256(binary.read_bytes()).hexdigest() == source_hash
        plist = app / 'Contents/Info.plist'
        info = plistlib.loads(plist.read_bytes())
        info['CFBundleIdentifier'] = 'local.baicai.yinglan.selftest.' + run_id
        info['CFBundleName'] = info['CFBundleDisplayName'] = 'WhiteSee 自检'
        for key in ('CFBundleDocumentTypes', 'CFBundleURLTypes', 'UTExportedTypeDeclarations', 'UTImportedTypeDeclarations'):
            info.pop(key, None)
        plist.write_bytes(plistlib.dumps(info))
        subprocess.run(['/usr/bin/codesign', '--force', '--options', 'runtime', '--timestamp=none', '--sign', '-', str(app)], check=True)
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(app)], check=True)
        with log.open('w') as output:
            output.write('Isolated bundle ID: ' + info['CFBundleIdentifier'] + '\n')
            output.write('Release executable SHA256 (before test bundle re-signing): ' + source_hash + '\n')
            output.write('Test app declares no document or URL handlers.\n')
            output.flush()
            try:
                cmd = [str(binary), '--self-test']
                if '--filter' in sys.argv:
                    idx = sys.argv.index('--filter')
                    if idx + 1 < len(sys.argv):
                        cmd += ['--filter', sys.argv[idx + 1]]
                code = subprocess.run(cmd, stdout=output, stderr=subprocess.STDOUT, timeout=180).returncode
            except subprocess.TimeoutExpired:
                output.write('\nFAIL: Self-test exceeded 180 seconds.\n')
    finally:
        if app.exists():
            unregister(app)
assert not app.exists(), 'Self-test application was not cleaned up'
with log.open('a') as output:
    output.write('SELF_TEST_APP_CLEANED: isolated app unregistered and deleted.\n')
cleanup()
text = log.read_text()
if code:
    print(text)
else:
    for line in text.splitlines():
        if line.startswith(('FIXTURES ', 'SELF_TEST_APP_CLEANED:')) or line == 'ALL TESTS PASSED':
            print(line)
    print('PASS_COUNT', sum(line.startswith('PASS ') for line in text.splitlines()))
sys.exit(code)
