#!/usr/bin/env python3
"""One-time personal code-signing identity; private material stays off-repo."""
import hashlib
import os
from pathlib import Path
import secrets
import shlex
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
STORE = Path.home() / 'Library/Application Support/BarNestRelease/signing'
PIN = ROOT / 'Resources/CodeSigningCertificate.sha256'
KEYCHAIN = STORE / 'BarNestSigning.keychain-db'


def run(args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or '签名设置失败')
    return result.stdout


def setup():
    os.umask(0o077)
    STORE.mkdir(parents=True, exist_ok=True)
    STORE.chmod(0o700)
    cert = STORE / 'certificate.pem'
    password_file = STORE / 'password'
    archive = STORE / 'identity.p12'
    if not cert.exists():
        if PIN.exists():
            raise RuntimeError('仓库已固定发布证书。请恢复原 BarNestRelease/signing 备份，不能生成新身份替代。')
        if any(STORE.iterdir()):
            raise RuntimeError('签名目录存在未完成的设置，请先检查并保留原身份材料。')
        password_file.write_text(secrets.token_hex(32))
        with tempfile.TemporaryDirectory(dir=STORE) as temporary:
            temp = Path(temporary)
            config = temp / 'openssl.cnf'
            config.write_text('''[req]
prompt=no
distinguished_name=dn
x509_extensions=code_sign
[dn]
CN=BarNest Personal Code Signing
[code_sign]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
''')
            run(['/usr/bin/openssl', 'req', '-new', '-newkey', 'rsa:3072', '-nodes', '-x509', '-days', '7300', '-config', str(config), '-keyout', str(temp / 'key.pem'), '-out', str(cert)])
            run(['/usr/bin/openssl', 'pkcs12', '-export', '-inkey', str(temp / 'key.pem'), '-in', str(cert), '-name', 'BarNest Personal Code Signing', '-out', str(archive), '-passout', 'file:' + str(password_file)])
    password = password_file.read_text().strip()
    der = subprocess.run(['/usr/bin/openssl', 'x509', '-in', str(cert), '-outform', 'DER'], capture_output=True, check=True).stdout
    fingerprint = hashlib.sha256(der).hexdigest()
    if PIN.exists() and PIN.read_text().strip() != fingerprint:
        raise RuntimeError('本机证书与仓库固定的发布证书不一致，已停止设置。')
    identity = hashlib.sha1(der).hexdigest().upper()
    if not KEYCHAIN.exists():
        original = shlex.split(run(['/usr/bin/security', 'list-keychains', '-d', 'user']))
        try:
            run(['/usr/bin/security', 'create-keychain', '-p', password, str(KEYCHAIN)])
        finally:
            run(['/usr/bin/security', 'list-keychains', '-d', 'user', '-s', *original])
    run(['/usr/bin/security', 'unlock-keychain', '-p', password, str(KEYCHAIN)])
    if identity not in run(['/usr/bin/security', 'find-identity', '-p', 'codesigning', str(KEYCHAIN)]):
        run(['/usr/bin/security', 'import', str(archive), '-k', str(KEYCHAIN), '-P', password, '-T', '/usr/bin/codesign'])
        run(['/usr/bin/security', 'set-key-partition-list', '-S', 'apple-tool:,apple:,codesign:', '-s', '-k', password, str(KEYCHAIN)])
    if identity not in run(['/usr/bin/security', 'find-identity', '-v', '-p', 'codesigning', str(KEYCHAIN)]):
        print('为 BarNest 自用证书设置当前用户的代码签名信任；系统可能要求钥匙串确认。', flush=True)
        # A self-signed leaf, CA:FALSE, codeSigning EKU, with trust restricted to
        # the codeSign policy in the current user domain. No system/SSL trust.
        run(['/usr/bin/security', 'add-trusted-cert', '-r', 'trustRoot', '-p', 'codeSign', '-k', str(KEYCHAIN), str(cert)])
    if identity not in run(['/usr/bin/security', 'find-identity', '-v', '-p', 'codesigning', str(KEYCHAIN)]):
        raise RuntimeError('证书尚未取得代码签名信任。请完成系统确认后重试。')
    (STORE / 'identity.sha1').write_text(identity + '\n')
    if not PIN.exists():
        PIN.write_text(fingerprint + '\n')
        PIN.chmod(0o644)
    print('BarNest 固定签名身份已就绪。请备份整个 BarNestRelease 目录并保密。')


if __name__ == '__main__':
    try:
        setup()
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
