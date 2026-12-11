#!/usr/bin/env python3
"""Exercise real signatures and updater identity checks without launching apps."""
import hashlib
from pathlib import Path
import plistlib
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent

def run(args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)

(ROOT / '.build/checks').mkdir(exist_ok=True, parents=True)
with tempfile.TemporaryDirectory(prefix='signing-', dir=ROOT / '.build/checks') as temp:
    apps = []
    for index in range(3):
        app = Path(temp) / f'build-{index}.app'
        binary = app / 'Contents/MacOS/BarNest'
        binary.parent.mkdir(parents=True)
        run(['/usr/bin/xcrun', 'clang', '-x', 'c', '-', '-o', str(binary)], input=f'int main(void) {{ return {index}; }}\n'.encode())
        with (app / 'Contents/Info.plist').open('wb') as file:
            plistlib.dump({'CFBundleIdentifier': 'local.barnest.mac', 'CFBundleExecutable': 'BarNest', 'CFBundlePackageType': 'APPL', 'CFBundleShortVersionString': f'1.0.{index}'}, file)
        if index < 2:
            run([str(ROOT / 'scripts/sign-app.py'), str(app), 'release'])
        else:
            run(['/usr/bin/codesign', '--force', '--sign', '-', '--identifier', 'local.barnest.mac', str(app)])
        apps.append(app)
    def requirement(app):
        return subprocess.check_output(['/usr/bin/codesign', '--display', '-r-', str(app)], stderr=subprocess.DEVNULL)
    hashes = [hashlib.sha256((app / 'Contents/MacOS/BarNest').read_bytes()).digest() for app in apps[:2]]
    assert hashes[0] != hashes[1], 'fixture binaries must differ'
    assert requirement(apps[0]).startswith(b'designated => identifier'), 'signed fixture must have an explicit certificate requirement'
    assert requirement(apps[0]) == requirement(apps[1]), 'certificate identity must remain stable across builds'
    print('PASS different binaries have the same certificate-based designated requirement', flush=True)
    executable = Path(temp) / 'UpdateChecks'
    run(['/usr/bin/xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(ROOT / 'Sources/BarNest/Core/ReleaseUpdater.swift'), str(ROOT / 'Tests/UpdateChecks/UpdateChecks.swift'), '-o', str(executable)])
    run([str(executable), *map(str, apps)])
print('4 signing/update checks passed.')
