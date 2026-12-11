#!/usr/bin/env python3
"""Sign with the pinned personal identity; releases never fall back to ad-hoc."""
import fcntl
import hashlib
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
STORE = Path.home() / 'Library/Application Support/BarNestRelease/signing'
KEYCHAIN = str(STORE / 'BarNestSigning.keychain-db')


def run(args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or '代码签名失败')
    return result.stdout


def sign(app, config):
    if not (STORE / 'identity.sha1').exists():
        if config == 'debug':
            print('Development build: ad-hoc signature; privacy permissions may need reauthorization.', file=sys.stderr)
            run(['/usr/bin/codesign', '--force', '--sign', '-', '--identifier', 'local.barnest.mac', app])
            return
        raise RuntimeError('发布需要原有固定签名身份。请运行 scripts/setup-signing.py 或恢复签名备份。')
    identity = (STORE / 'identity.sha1').read_text().strip()
    password = (STORE / 'password').read_text().strip()
    # codesign requires the private key's keychain on the search list, even
    # with --keychain. Add it only for this operation and serialize our builds.
    with (STORE / 'build.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        original = shlex.split(run(['/usr/bin/security', 'list-keychains', '-d', 'user']))
        added = KEYCHAIN not in original
        try:
            run(['/usr/bin/security', 'unlock-keychain', '-p', password, KEYCHAIN])
            if added:
                run(['/usr/bin/security', 'list-keychains', '-d', 'user', '-s', *original, KEYCHAIN])
            run(['/usr/bin/codesign', '--force', '--sign', identity, '--keychain', KEYCHAIN, '--timestamp=none', '--identifier', 'local.barnest.mac', '--requirements', f'=designated => identifier "local.barnest.mac" and certificate leaf = H"{identity}"', app])
        finally:
            if added:
                current = shlex.split(run(['/usr/bin/security', 'list-keychains', '-d', 'user']))
                run(['/usr/bin/security', 'list-keychains', '-d', 'user', '-s', *[p for p in current if p != KEYCHAIN]])
    run(['/usr/bin/codesign', '--verify', '--deep', '--strict', app])
    with tempfile.TemporaryDirectory() as temp:
        prefix = str(Path(temp) / 'cert')
        run(['/usr/bin/codesign', '--display', '--extract-certificates=' + prefix, app])
        actual = hashlib.sha256(Path(prefix + '0').read_bytes()).hexdigest()
        expected = (ROOT / 'Resources/CodeSigningCertificate.sha256').read_text().strip()
        if actual != expected:
            raise RuntimeError('签名证书与仓库固定的发布身份不一致，已停止。')


if __name__ == '__main__':
    try:
        sign(sys.argv[1], sys.argv[2])
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
