#!/usr/bin/env python3
"""Runs the steps of apple-sign.yml, taken from the YAML as they are, on small apps built with clang.

Needs macOS with Xcode's command line tools, no certificate and no keychain. Usage: test-apple-steps.py <work folder>
"""
import hashlib
import io
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import textwrap
from pathlib import Path

TEXT = (Path(__file__).resolve().parent.parent / '.github/workflows/apple-sign.yml').read_text()
TEAM = 'ABCDE12345'
SANDBOX = 'com.apple.security.app-sandbox'
NAMED = 'org.example.demo=app.entitlements\norg.example.demo.share=none'
failures = []


def literal(text, key):
    """The first literal block `key: |` in the text."""
    found = re.search(rf'^( *){key}: \|\n((?:(?:\1  .*)?\n)*)', text, re.M)
    return textwrap.dedent(found.group(2))


def script(name):
    return literal(TEXT[TEXT.index(f'- name: {name}\n'):], 'run')


def note(name, good, details=''):
    print(('ok    ' if good else 'FAIL  ') + name)
    if not good:
        print(textwrap.indent(details, '      '))
        failures.append(name)


def expect(name, done, good, text=''):
    out = done.stdout + done.stderr
    note(name, (done.returncode == 0) == good and text in out, f'exit {done.returncode}, expected "{text}"\n{out}')


def codesign(*arguments):
    return subprocess.run(['/usr/bin/codesign', *map(str, arguments)], capture_output=True)


class App:
    """What the build job hands over: an unsigned app with an extension and a universal helper tool."""

    def __init__(self, folder, platform):
        self.folder, self.platform, self.mac = folder, platform, platform == 'macOS'
        self.root = folder / 'built/app.xcarchive/Products/Applications/Demo App.app'
        self.contents = self.root / 'Contents' if self.mac else self.root
        self.targets = []
        self.bundle(self.root, 'Demo', 'org.example.demo')
        self.bundle(self.contents / 'PlugIns/Share.appex', 'Share', 'org.example.demo.share')
        self.binary(self.contents / 'Helpers/tool', '-arch', 'arm64', '-arch', 'x86_64')
        self.entitlements({SANDBOX: True, 'keychain-access-groups': ['$(AppIdentifierPrefix)${CFBundleIdentifier}']})
        self.signed = folder / 'app.xcarchive/Products/Applications' / self.root.name

    def entitlements(self, values):
        (self.folder / 'app.entitlements').write_bytes(plistlib.dumps(values))

    def binary(self, path, *arches):
        path.parent.mkdir(parents=True, exist_ok=True)
        source = self.folder / 'main.c'
        source.write_text('int main(void) { return 0; }\n')
        subprocess.run(['clang', *arches, str(source), '-o', str(path)], check=True)

    def bundle(self, root, name, bundle_id):
        inner = root / 'Contents' if self.mac else root
        self.binary(inner / 'MacOS' / name if self.mac else inner / name)
        (inner / 'Info.plist').write_bytes(plistlib.dumps(
            {'CFBundleIdentifier': bundle_id, 'CFBundleExecutable': name, 'CFBundleVersion': '42'}))
        self.targets.append({'id': bundle_id, 'name': name, 'file': '', 'generated': []})

    def run(self, source, **extra):
        path = self.folder / 'step.py'
        path.write_text(source)
        env = {**os.environ, 'CODE_PY': literal(TEXT, 'CODE_PY'), 'WORK_DIR': str(self.folder), 'TEAM_ID': TEAM,
               'PLATFORM': self.platform, 'BUILD_NUMBER': '42', 'SOURCE': '.', **extra}
        return subprocess.run(['/usr/bin/python3', '-I', str(path)], cwd=self.folder, env=env, capture_output=True, text=True)

    def unpack(self, named=NAMED, extra=(), **env):
        """Packs like the build job, plus `extra` tar members, and runs the sign job's first own step."""
        (self.folder / 'built/targets.json').write_text(json.dumps(self.targets))
        tar = self.folder / 'archive.tar'
        subprocess.run(['tar', '-C', str(self.folder / 'built'), '-cf', str(tar), 'targets.json', 'app.xcarchive'],
                       env={**os.environ, 'COPYFILE_DISABLE': '1'}, check=True)
        with tarfile.open(tar, 'a') as archive:
            for name, link in extra:
                member = tarfile.TarInfo(name)
                if link:
                    member.type, member.linkname = tarfile.SYMTYPE, link
                archive.addfile(member, io.BytesIO())
        values = {'ENTITLEMENTS': named, 'SHA256': hashlib.sha256(tar.read_bytes()).hexdigest(), **env}
        return self.run(script('Unpack, compare and add the entitlements'), **values)

    def export(self):
        """What the export leaves: here simply a copy of the ad hoc signed app."""
        target = self.folder / ('export' if self.mac else 'export/Payload') / self.root.name
        shutil.copytree(self.signed, target, symlinks=True)
        return target

    def check(self, fake=None, signer=None):
        """Runs the check. A stand-in codesign adds the team and signer that only an Apple certificate can give."""
        signer = signer or ('Developer ID Application: Demo' if self.mac else 'Apple Distribution: Demo')
        if not self.mac:
            subprocess.run(['zip', '-qry', '../Demo.ipa', '.'], cwd=self.folder / 'export', check=True)
            shutil.move(str(self.folder / 'Demo.ipa'), str(self.folder / 'export/Demo.ipa'))
        tools = self.folder / 'tools'
        tools.mkdir(exist_ok=True)
        (tools / 'codesign').write_text('#!/bin/bash\n' + (fake or (
            '/usr/bin/codesign "$@"; rc=$?\n'
            f'if [ "$1" = -dvv ]; then echo "TeamIdentifier={TEAM}" >&2; echo "Authority={signer}" >&2; fi\nexit $rc\n')))
        (tools / 'codesign').chmod(0o755)
        return self.run(script('Check the signed app'), PATH=f'{tools}:/usr/bin:/bin')


def unpacking(fresh):
    app = fresh()
    (app.contents / 'link').symlink_to('Info.plist')
    expect('all named, a link inside the app: signs', app.unpack(), True, 'Demo App.app: app.entitlements')
    held = codesign('-d', '--entitlements', '-', '--xml', app.signed).stdout
    note('both kinds of variables are filled in', f'{TEAM}.org.example.demo<'.encode() in held, str(held))
    tool = app.signed / app.contents.relative_to(app.root) / 'Helpers/tool'
    note('a universal helper tool is signed', codesign('--verify', '--strict', '--all-architectures', tool).returncode == 0)
    expect('another checksum is refused', fresh().unpack(SHA256='0' * 64), False, 'not the one')
    expect('another build number is refused', fresh().unpack(BUILD_NUMBER='43'), False, 'build number 42')
    expect('a forgotten extension is refused', fresh().unpack('org.example.demo=app.entitlements'), False, 'org.example.demo.share')
    expect('an unknown id is refused', fresh().unpack(NAMED + '\norg.example.other=none'), False, 'org.example.other')
    app = fresh()
    app.targets[1]['file'] = 'Share.entitlements'
    expect('none, but the project has a file: refused', app.unpack(), False, 'Share.entitlements')
    app = fresh()
    app.targets.pop()
    expect('none for a target Xcode does not list: a warning', app.unpack(), True, '::warning::org.example.demo.share')
    app = fresh()
    app.targets.clear()
    expect('no build settings: refused', app.unpack(), False, 'No build settings')
    app = fresh()
    app.entitlements({'group': '${MY_GROUP}'})
    expect('an unknown variable is refused', app.unpack(), False, '${MY_GROUP}')
    app = fresh()
    codesign('-f', '-s', '-', '--entitlements', app.folder / 'app.entitlements', app.contents / 'PlugIns/Share.appex')
    expect('entitlements the build gave itself are refused', app.unpack(), False, 'came with entitlements')


def hostile_tars(fresh):
    inside = 'app.xcarchive/Products/'
    for name, extra in {
        'a path upwards': [('app.xcarchive/../../out', None)],
        'an absolute path': [('/tmp/out', None)],
        'another folder': [('keys/out', None)],
        'an absolute link': [(inside + 'a', '/etc')],
        'a link to the outside': [(inside + 'a', '../../keys')],
        'a file through a link': [(inside + 'a', 'Applications'), (inside + 'a/out', None)],
        'a file through a link in other letters': [(inside + 'a', 'Applications'), (inside + 'A/out', None)],
    }.items():
        expect(f'{name} in the tar is refused', fresh().unpack(extra=extra), False, 'does not belong')


def checking(fresh, mac):
    def signed():
        app = fresh()
        app.unpack()
        return app, app.export()

    app, _ = signed()
    expect('a correct export passes', app.check(), True, 'pieces of code checked')
    if mac:
        bad = sum(app.check().returncode != 0 for _ in range(30))
        note('and passes 30 times in a row', bad == 0, f'{bad} failed')
    app, out = signed()
    codesign('-f', '-s', '-', '--options', 'runtime', out)
    expect('lost entitlements are found', app.check(), False, f'lost the entitlement {SANDBOX}')
    app, _ = signed()
    expect('an ad hoc export is refused', app.check(fake='exec /usr/bin/codesign "$@"\n'), False, 'no certificate')
    app, _ = signed()
    expect('another certificate is refused', app.check(signer='Apple Development: Demo'), False, 'not by')
    app, _ = signed()
    broken = '[ "$2" = --entitlements ] && exit 1\nexec /usr/bin/codesign "$@"\n'
    expect('a failing tool fails the check', app.check(fake=broken), False, '::error::')
    if mac:
        app, out = signed()
        codesign('-f', '-s', '-', out / 'Contents/Helpers/tool')
        codesign('-f', '-s', '-', '--options', 'runtime', '--preserve-metadata=entitlements', out)
        expect('a helper without the hardened runtime is found', app.check(), False, 'Helpers/tool has no hardened runtime')


def split():
    """The build job has no way to a secret, and the sign job runs nothing of the repository."""
    build, sign = TEXT.split('\n  sign:\n')
    build = build[build.index('\n  build:\n'):]
    note('the build job names no secret and no environment', 'secrets.' not in build and 'environment:' not in build)
    note('the sign job builds nothing', not re.search(r'xcodebuild (?!-exportArchive)|working-directory: \$|uses: \./', sign))


def main():
    work = Path(sys.argv[1]).resolve()
    work.mkdir(parents=True, exist_ok=True)
    count = iter(range(1000))
    split()
    for platform in ('macOS', 'iOS'):
        print(f'== {platform}')

        def fresh():
            folder = work / f'{platform}-{next(count)}'
            folder.mkdir()
            return App(folder, platform)

        unpacking(fresh)
        checking(fresh, platform == 'macOS')
        if platform == 'macOS':
            hostile_tars(fresh)
            app = fresh()
            app.targets[1]['generated'] = ['ENABLE_APP_SANDBOX']
            expect('sandbox by a setting, no file: refused', app.unpack(), False, 'ENABLE_APP_SANDBOX')
    print(f'{len(failures)} failed')
    sys.exit(1 if failures else 0)


main()
