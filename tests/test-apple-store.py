#!/usr/bin/env python3
"""Runs the steps of apple-sign.yml that talk to Apple or ask for the Xcode version, with stand-ins for curl, altool and xcodebuild.

Needs /usr/bin/openssl and bash, no Mac and no network. Usage: test-apple-store.py <work folder>
"""
import base64
import importlib.util
import json
import os
import subprocess
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location('steps', Path(__file__).with_name('test-apple-steps.py'))
steps = importlib.util.module_from_spec(spec)
spec.loader.exec_module(steps)
TEXT, expect, note = steps.TEXT, steps.expect, steps.note

NAMED = 'org.example.demo=app.entitlements\norg.example.demo.share=none'
# Answers from a file per kind of request and keeps what it was asked and given. The URL is the last argument.
CURL = r'''
for url in "$@"; do :; done
cat >> "$FAKES/headers"
echo "$url" >> "$FAKES/urls"
case "$url" in *cursor=2*) file=page2 ;; */apps\?*) file=apps ;; *) file=builds ;; esac
cat "$FAKES/$file"
echo
cat "$FAKES/status"
'''


def source(step):
    return steps.literal(TEXT[TEXT.index(f' name: {step}\n'):], 'run')


class Machine:
    """A work folder with stand-ins first in the PATH."""

    def __init__(self, folder):
        self.folder, self.fakes = folder, folder / 'fakes'
        self.fakes.mkdir(parents=True)

    def tool(self, name, body):
        (self.fakes / name).write_text('#!/bin/bash\n' + body)
        (self.fakes / name).chmod(0o755)

    def run(self, command, **env):
        env = {**os.environ, 'PATH': f'{self.fakes}:{os.environ["PATH"]}', 'FAKES': str(self.fakes), 'WORK_DIR': str(self.folder), **env}
        return subprocess.run(command, cwd=self.folder, env=env, capture_output=True, text=True)

    def bash(self, step, **env):
        return self.run(['bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c', source(step)], **env)


class Store(Machine):
    """App Store Connect with one app and the given builds."""

    def __init__(self, folder, builds=(), apps=('org.example.demo',), more=None, status='200', after=None):
        super().__init__(folder)
        self.tool('curl', CURL)
        self.answer('apps', [{'id': str(n), 'attributes': {'bundleId': name}} for n, name in enumerate(apps)])
        self.answer('builds', self.builds(builds), after or (more and 'https://api.appstoreconnect.apple.com/v1/builds?cursor=2'))
        self.answer('page2', self.builds(more or ()))
        (self.fakes / 'status').write_text(status)
        key = folder / 'throwaway.p8'
        made = subprocess.run(['/usr/bin/openssl', 'ecparam', '-name', 'prime256v1', '-genkey', '-noout'], check=True, capture_output=True)
        # PKCS #8, the form of Apple's .p8 files.
        subprocess.run(['/usr/bin/openssl', 'pkcs8', '-topk8', '-nocrypt', '-out', str(key)], input=made.stdout, check=True)
        self.key = base64.b64encode(key.read_bytes()).decode()

    @staticmethod
    def builds(numbers):
        return [{'attributes': {'version': n}} for n in numbers]

    def answer(self, name, data, following=None):
        (self.fakes / name).write_text(json.dumps({'data': data, 'links': {'next': following} if following else {}}))

    def compare(self, number, **env):
        path = self.folder / 'step.py'
        path.write_text(source('Compare the build number with App Store Connect'))
        values = {'CODE_PY': steps.literal(TEXT, 'CODE_PY'), 'TEAM_ID': steps.TEAM, 'PLATFORM': 'iOS', 'BUILD_NUMBER': number,
                  'ENTITLEMENTS': NAMED, 'ASC_KEY_ID': 'KEYID', 'ASC_ISSUER_ID': 'ISSUER', 'ASC_KEY_P8': self.key, **env}
        return self.run([sys.executable, '-I', str(path)], **values)

    def signature_holds(self):
        """Checks the token of the first request with openssl, as Apple would."""
        bearer = (self.fakes / 'headers').read_text().splitlines()[0].split('Bearer ')[1].rstrip('"')
        text, _, signature = bearer.rpartition('.')
        raw = base64.urlsafe_b64decode(signature + '==')
        numbers = b''.join(self.integer(n) for n in (raw[:32], raw[32:]))
        (self.folder / 'signature').write_bytes(b'\x30' + bytes([len(numbers)]) + numbers)
        (self.folder / 'text').write_text(text)
        key, public = self.folder / 'throwaway.p8', self.folder / 'public.pem'
        subprocess.run(['/usr/bin/openssl', 'ec', '-in', str(key), '-pubout', '-out', str(public)], check=True, capture_output=True)
        done = subprocess.run(['/usr/bin/openssl', 'dgst', '-sha256', '-verify', str(public), '-signature',
                               str(self.folder / 'signature'), str(self.folder / 'text')], capture_output=True)
        return len(raw) == 64 and done.returncode == 0

    @staticmethod
    def integer(raw):
        value = int.from_bytes(raw, 'big')
        data = value.to_bytes(value.bit_length() // 8 + 1, 'big')
        return b'\x02' + bytes([len(data)]) + data


def build_numbers(fresh):
    for name, builds, number, good, text in (
        ('one more than the highest', ['9', '30', '4'], '31', True, 'highest in App Store Connect: 30'),
        ('the highest again', ['9', '30'], '30', False, 'not higher than 30'),
        ('lower, though later in the alphabet', ['9', '30'], '10', False, 'not higher than 30'),
        ('the same with a zero behind', ['30'], '30.0', False, 'not higher than 30'),
        ('three parts', ['1.2.9'], '1.2.10', True, '1.2.9'),
        ('the first build', [], '1', True, 'none yet'),
    ):
        expect(f'build number: {name}', Store(fresh(), builds).compare(number), good, text)
    expect('build number: the highest is on the second page', Store(fresh(), ['3'], more=['31']).compare('31'), False, 'not higher than 31')
    store = Store(fresh(), ['3'], after='https://example.org/v1/builds')
    expect('a next page elsewhere is refused', store.compare('31'), False, 'elsewhere')
    note('and gets no token', 'example.org' not in (store.fakes / 'urls').read_text())
    expect('no app there', Store(fresh(), apps=()).compare('1'), False, '0 apps')
    expect('an app with a longer id does not count', Store(fresh(), apps=('org.example.demo2',)).compare('1'), False, '0 apps')
    expect('a refused key', Store(fresh(), status='401').compare('1'), False, 'the key was revoked')
    expect('a role that is too low', Store(fresh(), status='403').compare('1'), False, 'the role of the key')
    expect('a key that is none', Store(fresh()).compare('1', ASC_KEY_P8='bm8='), False, 'not a base64 encoded .p8')


def tokens(fresh):
    # r and s are shorter than 32 bytes once in a while: many rounds.
    bad = 0
    for _ in range(40):
        store = Store(fresh(), ['1'])
        done = store.compare('2')
        bad += done.returncode != 0 or not store.signature_holds()
    note('the token is signed as Apple wants it, 40 times', bad == 0, f'{bad} failed\n{done.stdout}{done.stderr}')
    left = [p.name for p in store.folder.rglob('*') if p.is_file() and p.name != 'throwaway.p8' and b'BEGIN' in p.read_bytes()
            and b'PRIVATE KEY-----\n' in p.read_bytes()]
    note('the key is not left in the work folder', not left, str(left))
    shown = done.stdout + done.stderr
    note('and neither key nor token is printed', store.key not in shown and 'eyJ' not in shown, shown)


def uploads(fresh):
    prefix = 'INFO: [ContentDelivery.Uploader] '
    for name, output, code, good in (
        ('altool says it worked', prefix + 'UPLOAD SUCCEEDED with no errors', 0, True),
        ('altool of Xcode 14', prefix + "UPLOAD SUCCEEDED\nDelivery UUID: 1\nNo errors uploading 'Demo.ipa'", 0, True),
        ('altool of Xcode 27.3, with the name', prefix + "UPLOAD 'Demo App.ipa' SUCCEEDED with no errors", 0, True),
        ('a name with a quote', prefix + "UPLOAD 'Demo's App.ipa' SUCCEEDED with no errors, 2 warnings", 0, True),
        ('exit 0, but failed with the name', "No errors uploading\nUPLOAD 'Demo App.ipa' FAILED with 1 error", 0, False),
        ('exit 0, success with the name and errors', "UPLOAD 'Demo App.ipa' SUCCEEDED with 1 error", 0, False),
        ('exit 0, a name that says it worked', "UPLOAD 'UPLOAD SUCCEEDED with no errors' FAILED with 1 error", 0, False),
        ('exit 0, but refused', 'ERROR: [altool] The bundle version must be higher than the previously uploaded version.', 0, False),
        ('exit 0, but failed in words', 'UPLOAD FAILED with 1 error', 0, False),
        ('exit 0, success with errors', 'UPLOAD SUCCEEDED with 1 error', 0, False),
        ('exit 0 and not a word', '', 0, False),
        ('success in words, but exit 1', 'UPLOAD SUCCEEDED with no errors', 1, False),
    ):
        machine = Machine(fresh())
        (machine.folder / 'export').mkdir()
        (machine.folder / 'export/Demo.ipa').write_text('')
        (machine.folder / 'said').write_text(output + '\n')
        machine.tool('xcrun', f'cat "$WORK_DIR/said" >&2\nexit {code}\n')
        result = machine.bash('Upload to TestFlight', ASC_KEY_ID='A', ASC_ISSUER_ID='B')
        expect(f'upload: {name}', result, good, output if good else 'does not confirm the upload')
    delete = TEXT[TEXT.index('- name: Delete the unsigned archive\n'):]
    note('the unsigned archive goes only after success, as the last step', ' if:' not in delete and '- name:' not in delete[2:])


def xcodes(fresh):
    for has, minimum, good, text in (
        ('27.2', '27.2', True, 'Xcode 27.2'), ('27.10', '27.2', True, 'Xcode 27.10'), ('28.0', '27.2', True, 'Xcode 28.0'),
        ('27.1.1', '27.2', False, 'has Xcode 27.1.1'), ('26.4', '27.2', False, 'has Xcode 26.4'),
        ('26.1', '26.1.0', True, 'Xcode 26.1'), ('26.1.0', '26.1', True, 'Xcode 26.1.0'), ('26.1', '26.1.1', False, 'has Xcode 26.1,'),
        ('26.1', '26', True, 'Xcode 26.1'), ('27.1', '', True, 'Xcode 27.1'), ('27.2', 'latest', False, 'xcode-minimum must be'),
    ):
        machine = Machine(fresh())
        machine.tool('xcodebuild', f'echo "Xcode {has}"; echo "Build version 1A1"\n')
        result = machine.bash('Select Xcode', XCODE_VERSION='', XCODE_MINIMUM=minimum, GITHUB_ENV=str(machine.folder / 'env'))
        expect(f'Xcode {has}, at least "{minimum}"', result, good, text)
    machine = Machine(fresh())
    (machine.folder / 'Xcode.app/Contents/Developer').mkdir(parents=True)
    machine.tool('xcodebuild', 'case "$DEVELOPER_DIR" in */Xcode.app/*) echo "Xcode 27.1" ;; *) echo "Xcode 27.3" ;; esac\n')
    result = machine.bash('Select Xcode', XCODE_VERSION=str(machine.folder / 'Xcode.app'), XCODE_MINIMUM='27.2',
                          GITHUB_ENV=str(machine.folder / 'env'))
    expect('the chosen Xcode is asked, not the default one', result, False, 'has Xcode 27.1')


def main():
    work, count = Path(sys.argv[1]).resolve(), iter(range(1000))

    def fresh():
        folder = work / f'store-{next(count)}'
        folder.mkdir(parents=True)
        return folder

    for part in (build_numbers, tokens, uploads, xcodes):
        print(f'== {part.__name__}')
        part(fresh)
    print(f'{len(steps.failures)} failed')
    sys.exit(1 if steps.failures else 0)


if __name__ == '__main__':
    main()
