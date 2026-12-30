#!/usr/bin/env python3
"""Runs the step scripts of the two Apple workflows, taken from the YAML as they are, on small apps built with clang.

Needs macOS with Xcode's command line tools, no certificate and no keychain. Usage: test-apple-steps.py <work folder>
"""
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import textwrap
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
FILES = {'macOS': 'apple-macos-developer-id.yml', 'iOS': 'apple-ios-testflight.yml'}
TEAM = 'ABCDE12345'
SANDBOX = 'com.apple.security.app-sandbox'
failures = []


def step(platform, name):
    """The text of a step of the workflow."""
    text = (REPO / '.github/workflows' / FILES[platform]).read_text()
    return re.search(rf'      - name: {re.escape(name)}\n((?:(?!      - name: ).*\n?)*)', text).group(1)


def script(platform, name):
    """The step's run block: all lines indented deeper than its key."""
    block = re.match(r'(?:(?: {10}.*)?\n)*', step(platform, name).split('        run: |\n', 1)[1]).group(0)
    return textwrap.dedent(block)


def expect(name, done, code, text=''):
    out = done.stdout + done.stderr
    good = (done.returncode == 0) == (code == 0) and text in out
    print(('ok    ' if good else 'FAIL  ') + name)
    if not good:
        print(textwrap.indent(f'exit {done.returncode}, expected {code} and "{text}"\n{out}', '      '))
        failures.append(name)


class App:
    """An archive with an app, an extension, a framework and a helper tool, all unsigned."""

    def __init__(self, folder, platform):
        self.folder, self.platform = folder, platform
        self.mac = platform == 'macOS'
        self.root = folder / 'app.xcarchive/Products/Applications/Demo App.app'
        self.contents = self.root / 'Contents' if self.mac else self.root
        self.targets = []
        self.bundle(self.root, 'Demo', 'org.example.demo')
        self.bundle(self.contents / 'PlugIns/Share.appex', 'Share', 'org.example.demo.share')
        self.binary(self.contents / 'Helpers/tool', universal=True)
        (folder / 'settings.json').write_text(json.dumps(self.targets))
        (folder / 'app.entitlements').write_bytes(plistlib.dumps({
            SANDBOX: True, 'keychain-access-groups': ['$(AppIdentifierPrefix)${CFBundleIdentifier}']}))

    def binary(self, path, universal=False):
        path.parent.mkdir(parents=True, exist_ok=True)
        arches = ['-arch', 'arm64'] + (['-arch', 'x86_64'] if universal else [])
        source = self.folder / 'main.c'
        source.write_text('int main(void) { return 0; }\n')
        subprocess.run(['clang', *arches, str(source), '-o', str(path)], check=True)

    def bundle(self, root, name, bundle_id):
        inner = root / 'Contents' if self.mac else root
        self.binary(inner / 'MacOS' / name if self.mac else inner / name)
        (inner / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': bundle_id, 'CFBundleExecutable': name}))
        self.targets.append({'target': name, 'buildSettings': {
            'PRODUCT_BUNDLE_IDENTIFIER': bundle_id, 'EXECUTABLE_NAME': name, 'SRCROOT': str(self.folder)}})

    def setting(self, target, **values):
        next(t for t in self.targets if t['target'] == target)['buildSettings'].update(values)
        (self.folder / 'settings.json').write_text(json.dumps(self.targets))

    def run(self, text, **extra):
        path = self.folder / 'step.py'
        path.write_text(text)
        env = {**os.environ, 'WORK_DIR': str(self.folder), 'TEAM_ID': TEAM, 'PLATFORM': self.platform, **extra}
        return subprocess.run(['/usr/bin/python3', '-I', str(path)], cwd=self.folder, env=env, capture_output=True, text=True)

    def sign(self, named):
        return self.run(script(self.platform, 'Add the entitlements to the archive'), ENTITLEMENTS=named)

    def export(self):
        """What the export leaves: here simply a copy."""
        for old in ('export', 'check'):
            if (self.folder / old).exists():
                shutil.rmtree(self.folder / old)
        target = self.folder / ('export' if self.mac else 'export/Payload') / self.root.name
        shutil.copytree(self.root, target, symlinks=True)
        return target

    def check(self, fakes=None, signer='Developer ID Application: Demo'):
        """Runs the check. A stand-in codesign adds the team and signer that only an Apple certificate can give."""
        if not self.mac:
            subprocess.run(['zip', '-qr', '../Demo.ipa', '.'], cwd=self.folder / 'export', check=True)
            shutil.move(str(self.folder / 'Demo.ipa'), str(self.folder / 'export/Demo.ipa'))
        tools = self.folder / 'tools'
        tools.mkdir(exist_ok=True)
        text = '#!/bin/bash\n' + (fakes or (
            '/usr/bin/codesign "$@"; rc=$?\n'
            f'if [ "$1" = -dvv ]; then echo "TeamIdentifier={TEAM}" >&2; echo "Authority={signer}" >&2; fi\nexit $rc\n'))
        (tools / 'codesign').write_text(text)
        (tools / 'codesign').chmod(0o755)
        source = script(self.platform, 'Check the signed app')
        assert "'/usr/bin:/bin" in source
        return self.run(source.replace("'/usr/bin:/bin", f"'{tools}:/usr/bin:/bin", 1))


NAMED = 'org.example.demo=app.entitlements\norg.example.demo.share=none'


def signing(fresh):
    expect('all named: signs', fresh().sign(NAMED), 0, '2 entitlements')
    app = fresh()
    app.sign(NAMED)
    held = plistlib.loads(subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', str(app.root)], capture_output=True).stdout)
    expect('both kinds of variables are filled in', subprocess.CompletedProcess([], 0, str(held), ''), 0, f'{TEAM}.org.example.demo')
    helper = subprocess.run(['codesign', '--verify', '--strict', '--all-architectures', str(app.contents / 'Helpers/tool')], capture_output=True, text=True)
    expect('a universal helper tool is signed', helper, 0)
    expect('a forgotten extension is refused', fresh().sign('org.example.demo=app.entitlements'), 1, 'org.example.demo.share')
    expect('an unknown id is refused', fresh().sign(NAMED + '\norg.example.other=none'), 1, 'org.example.other')
    app = fresh()
    app.setting('Share', CODE_SIGN_ENTITLEMENTS='Share.entitlements')
    expect('none, but the project has a file: refused', app.sign(NAMED), 1, 'Share.entitlements')
    app = fresh()
    (app.folder / 'app.entitlements').write_bytes(plistlib.dumps({'group': '${MY_GROUP}'}))
    expect('an unknown variable is refused', app.sign(NAMED), 1, '${MY_GROUP}')
    app = fresh()
    app.targets.pop()
    app.setting('Demo')
    expect('none for a target Xcode does not list: a warning', app.sign(NAMED), 0, '::warning::org.example.demo.share')
    app = fresh()
    (app.folder / 'settings.json').write_text('')
    expect('no build settings: refused', app.sign(NAMED), 1, 'No build settings')


def checking(fresh, mac):
    signer = 'Developer ID Application: Demo' if mac else 'Apple Distribution: Demo'

    def signed():
        app = fresh()
        app.sign(NAMED)
        return app, app.export()

    app, _ = signed()
    expect('a correct export passes', app.check(signer=signer), 0, 'pieces of code checked')
    if mac:
        bad = sum(app.check(signer=signer).returncode != 0 for _ in range(30))
        expect('and passes 30 times in a row', subprocess.CompletedProcess([], bad, f'{bad} failed', ''), 0)
    app, out = signed()
    subprocess.run(['codesign', '-f', '-s', '-', '--options', 'runtime', str(out)], capture_output=True)
    expect('lost entitlements are found', app.check(signer=signer), 1, f'lost the entitlement {SANDBOX}')
    app, _ = signed()
    expect('an ad hoc export is refused', app.check(fakes='exec /usr/bin/codesign "$@"\n'), 1, 'no certificate')
    app, _ = signed()
    expect('another certificate is refused', app.check(signer='Apple Development: Demo'), 1, 'not by')
    app, _ = signed()
    broken = '[ "$2" = --entitlements ] && exit 1\nexec /usr/bin/codesign "$@"\n'
    expect('a failing tool fails the check', app.check(fakes=broken), 1, '::error::')
    if mac:
        app, out = signed()
        subprocess.run(['codesign', '-f', '-s', '-', str(out / 'Contents/Helpers/tool')], capture_output=True)
        subprocess.run(['codesign', '-f', '-s', '-', '--options', 'runtime', '--preserve-metadata=entitlements', str(out)], capture_output=True)
        expect('a helper without the hardened runtime is found', app.check(signer=signer), 1, 'Helpers/tool has no hardened runtime')


def generated(fresh):
    app = fresh()
    app.setting('Share', ENABLE_APP_SANDBOX='YES')
    expect('sandbox by a setting, no file: refused', app.sign(NAMED), 1, 'ENABLE_APP_SANDBOX')


def isolation(work):
    """No step with a secret takes the shell, the search path or the paths of its files from what a build could set."""
    trap = work / 'trap.sh'
    trap.write_text('echo TRAPPED\n')
    for platform, name in FILES.items():
        text = (REPO / '.github/workflows' / name).read_text()
        after = text.split('      - name: Add the entitlements to the archive\n')[1]
        for title, body in re.findall(r'      - name: (.*)\n((?:(?!      - name: ).*\n?)*)', after):
            if 'secrets.' not in body:
                continue
            safe = ('shell: /bin/bash -p ' in body and 'export PATH=/usr/bin:' in body
                    and 'WORK_DIR: ${{ runner.temp }}' in body and 'DEVELOPER_DIR: ${{ steps.' in body)
            expect(f'{platform}: "{title}" is closed to the build', subprocess.CompletedProcess([], 0 if safe else 1, '', ''), 0)
        before = text.split('      - name: Add the entitlements to the archive\n')[0].split('\n    steps:\n')[1]
        expect(f'{platform}: no secret before the build', subprocess.CompletedProcess([], 'secrets.' in before, '', ''), 0)
    probe = subprocess.run(['/bin/bash', '-p', '-c', 'echo clean'], env={'BASH_ENV': str(trap)}, capture_output=True, text=True)
    expect('bash -p ignores BASH_ENV', subprocess.CompletedProcess([], 'TRAPPED' in probe.stdout, probe.stdout, ''), 0, 'clean')


def main():
    work = Path(sys.argv[1]).resolve()
    work.mkdir(parents=True, exist_ok=True)
    count = iter(range(1000))
    for name in ('Add the entitlements to the archive', 'Check the signed app'):
        same = script('macOS', name).strip() == script('iOS', name).strip()
        expect(f'"{name}" is the same in both workflows', subprocess.CompletedProcess([], not same, '', ''), 0)
    isolation(work)
    for platform in FILES:
        print(f'== {platform}')

        def fresh():
            folder = work / f'{platform}-{next(count)}'
            folder.mkdir()
            return App(folder, platform)

        signing(fresh)
        checking(fresh, platform == 'macOS')
        if platform == 'macOS':
            generated(fresh)
    print(f'{len(failures)} failed')
    sys.exit(1 if failures else 0)


main()
