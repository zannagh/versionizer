#!/usr/bin/env python3
"""Runs the certificate and profile steps of apple-sign.yml with throwaway certificates and made-up profiles.

Needs macOS with Xcode's command line tools and the network (Apple's public certificates). Uses a keychain of its own and
puts the user's search list back. Usage: test-apple-certificate.py <work folder>
"""
import base64
import datetime
import hashlib
import importlib.util
import plistlib
import subprocess
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location('steps', Path(__file__).with_name('test-apple-steps.py'))
steps = importlib.util.module_from_spec(spec)
spec.loader.exec_module(steps)
TEAM, TEXT, expect, note = steps.TEAM, steps.TEXT, steps.expect, steps.note

IMPORT = 'Import the certificate into a keychain of the job'
PROFILES = 'Check the profiles and write the export options'
KIND = {'iOS': 'Apple Distribution', 'macOS': 'Developer ID Application'}
CLEAN_UP = 'Clean up the keychain, the profiles and the key'
# A throwaway certificate has no way to Apple's root: -v (only accepted ones) shows it only with this stand-in.
ACCEPTED = 'if [ "$1 $2" = "find-identity -v" ]; then shift 2; set -- find-identity "$@"; fi\nexec /usr/bin/security "$@"\n'


def openssl(*arguments):
    subprocess.run(['/usr/bin/openssl', *map(str, arguments)], check=True, capture_output=True)


class Certificate:
    """Made the way the owner makes the real one: key and request, a certificate for it (here self-signed), a .p12."""

    def __init__(self, folder, name):
        folder.mkdir()
        self.key, self.pem, der, p12 = (folder / f for f in ('ci.key', 'ci.pem', 'distribution.cer', 'ci.p12'))
        openssl('req', '-new', '-newkey', 'rsa:2048', '-nodes', '-keyout', self.key, '-out', folder / 'ci.csr', '-subj', '/CN=Apple CI')
        # Apple sets the name, whatever the request says.
        openssl('req', '-new', '-key', self.key, '-out', folder / 'named.csr', '-subj', f'/CN={name}')
        (folder / 'ext').write_text('keyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n')
        openssl('x509', '-req', '-in', folder / 'named.csr', '-signkey', self.key, '-days', '2', '-extfile', folder / 'ext',
                '-outform', 'der', '-out', der)
        openssl('x509', '-inform', 'der', '-in', der, '-out', self.pem)
        openssl('pkcs12', '-export', '-inkey', self.key, '-in', self.pem, '-out', p12, '-passout', 'pass:secret')
        self.der, self.p12 = der.read_bytes(), base64.b64encode(p12.read_bytes()).decode()

    def profile(self, bundle_id, **changes):
        """A provisioning profile: a signed plist. Here signed by the throwaway certificate, not by Apple."""
        content = {'UUID': f'0000-{bundle_id.count(".")}', 'Name': bundle_id, 'TeamIdentifier': [TEAM],
                   'ExpirationDate': datetime.datetime(2099, 1, 2), 'DeveloperCertificates': [self.der],
                   'Entitlements': {'application-identifier': f'{TEAM}.{bundle_id}'}, **changes}
        plain, signed = self.key.with_name('profile.plist'), self.key.with_name('profile')
        plain.write_bytes(plistlib.dumps(content))
        openssl('smime', '-sign', '-nodetach', '-binary', '-in', plain, '-signer', self.pem, '-inkey', self.key, '-outform', 'der', '-out', signed)
        return base64.b64encode(signed.read_bytes()).decode()


def search_list():
    return subprocess.run(['security', 'list-keychains', '-d', 'user'], capture_output=True, text=True).stdout


def bring_in(app, p12, password='secret', tools=ACCEPTED):
    done, _ = app.shell(IMPORT, {'security': tools}, PLATFORM=app.platform, TEAM_ID=TEAM, P12=p12, P12_PASSWORD=password)
    return done


def clean_up(app):
    done, _ = app.shell(CLEAN_UP, {}, RUNNER_TEMP=str(app.folder.parent))
    return done


def importing(fresh, make):
    before, app = search_list(), fresh()
    good = make(f'{KIND[app.platform]}: Demo ({TEAM})')
    expect('the certificate is imported', bring_in(app, good.p12), True)
    identity = app.folder / 'identity'
    note('and found by its hash', identity.exists() and identity.read_text() == hashlib.sha1(good.der).hexdigest().upper())
    # --keychain, because codesign searches the list for accepted certificates only.
    signed = subprocess.run(['codesign', '-f', '-s', identity.read_text(), '--keychain', str(app.folder / 'job.keychain-db'),
                             '--timestamp=none', str(app.contents / 'PlugIns/Share.appex')], capture_output=True, text=True, timeout=60)
    expect('codesign uses it without asking anyone', signed, True)
    note('the .p12 is gone', not (app.folder / 'certificate.p12').exists())
    expect('clean-up', clean_up(app), True)
    note('the keychain is gone, the search list as before', not app.folder.exists() and search_list() == before, search_list())

    two = make(f'{KIND[app.platform]}: Demo ({TEAM})')
    for name, p12, password, tools, text in (
        ('a wrong password', good.p12, 'wrong', ACCEPTED, 'wrong password'),
        ('a secret that is no .p12', base64.b64encode(b'nothing').decode(), 'secret', ACCEPTED, 'cannot be read'),
        ('a certificate macOS does not accept', good.p12, 'secret', 'exec /usr/bin/security "$@"\n', 'does not accept'),
        ('a development certificate', make(f'Apple Development: Demo ({TEAM})').p12, 'secret', ACCEPTED, 'not a'),
        ('a certificate of another team', make(f'{KIND[app.platform]}: Demo (ZZZZZ12345)').p12, 'secret', ACCEPTED, 'of the team'),
    ):
        app = fresh()
        expect(f'{name} is refused', bring_in(app, p12, password, tools), False, text)
        clean_up(app)
        note('  and nothing is left', not app.folder.exists() and search_list() == before, search_list())
    return good, two


def profiles(fresh, good, other):
    def run(*texts, prepare=lambda app: steps.NAMED):
        app = fresh()
        app.unpack(prepare(app))
        (app.folder / 'identity').write_text(hashlib.sha1(good.der).hexdigest().upper())
        done = app.run(steps.script(PROFILES), HOME=str(app.folder.parent / 'home'), EXPORT_METHOD='app-store-connect', PROFILES='\n'.join(texts))
        return app, done

    demo, share = good.profile('org.example.demo'), good.profile('org.example.demo.share')
    app, done = run(demo, share)
    expect('a profile for each: accepted', done, True, 'profile for org.example.demo.share: until 2099-01-02')
    options = plistlib.loads((app.folder / 'ExportOptions.plist').read_bytes())
    note('the export options name them', options['provisioningProfiles'] == {'org.example.demo': '0000-2', 'org.example.demo.share': '0000-3'}
         and options['signingStyle'] == 'manual' and options['teamID'] == TEAM, str(options))
    home = app.folder.parent / 'home/Library'
    note('and Xcode finds them', len(list(home.rglob('0000-*'))) == 4, str(list(home.rglob('*'))))
    clean_up(app)
    note('until the clean-up', not list(home.rglob('0000-*')))

    past = datetime.datetime(2020, 5, 6)
    for name, texts, text in (
        ('an expired profile', [good.profile('org.example.demo', ExpirationDate=past), share], 'expired on 2020-05-06'),
        ('a profile of another team', [good.profile('org.example.demo', TeamIdentifier=['ZZZZZ12345']), share], 'not of the team'),
        ('a profile for another app', [demo, share, good.profile('org.example.other')], 'belongs to nothing'),
        ('a profile without our certificate', [other.profile('org.example.demo'), share], 'another certificate'),
        ('two profiles for one app', [demo, demo, share], 'Two profiles'),
        ('a profile that is no base64', ['%%%', share], 'not base64'),
        ('a UUID with a path', [good.profile('org.example.demo', UUID='../../x'), share], 'no proper UUID'),
    ):
        expect(f'{name} is refused', run(*texts)[1], False, text)
    _, done = run(demo)
    if app.mac:
        expect('no profile for an extension of a Mac app: accepted', done, True)
        expect('no profile at all for a Mac app: accepted', run()[1], True)

        def services(app):
            app.bundle(app.contents / 'XPCServices/Work.xpc', 'Work', 'org.example.demo.work')
            app.bundle(app.contents / 'Library/SystemExtensions/Net.systemextension', 'Net', 'org.example.demo.net.filter')
            return steps.NAMED + '\norg.example.demo.work=none\norg.example.demo.net.filter=none'

        _, done = run(good.profile('org.example.demo.work'), good.profile('org.example.demo.net.filter'), prepare=services)
        expect('profiles for an XPC service and a system extension: accepted', done, True, 'profile for org.example.demo.net.filter')
    else:
        expect('no profile for an extension: refused', done, False, 'No profile for org.example.demo.share')


def secrets(fresh):
    """The names are checked first, and the key for the upload comes last."""
    sign = TEXT[TEXT.index('\n  sign:\n'):]
    before = sign[sign.index('name: Checkout as data'):sign.index('name: Write the App Store Connect API key')]
    note('no step before the upload sees the App Store Connect key', 'secrets.ASC_KEY' not in before and 'authenticationKey' not in TEXT)
    note('Xcode may not change anything in the account', 'allowProvisioningUpdates' not in TEXT)
    build = TEXT[TEXT.index('\n  build:\n'):TEXT.index('\n  sign:\n')]
    note('the build job does without the team id', 'TEAM' not in build)

    names = ('ASC_TEAM_ID', 'ASC_KEY_ID', 'ASC_ISSUER_ID', 'ASC_KEY_P8', 'DIST_P12', 'DIST_P12_PASSWORD', 'DIST_PROFILES', 'DEVID_P12', 'DEVID_P12_PASSWORD')

    def check(present, upload='false', team=TEAM):
        held = {name: str(name in present).lower() for name in names}
        return fresh().shell('Check that the secrets are there', {}, **held, PLATFORM='iOS', TEAM_ID=team, UPLOAD=upload)[0]

    signing = ('ASC_TEAM_ID', 'DIST_P12', 'DIST_P12_PASSWORD', 'DIST_PROFILES')
    expect('a dry run needs no App Store Connect key', check(signing), True)
    expect('an upload does', check(signing, 'true'), False, 'ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_P8')
    expect('a missing certificate is named', check(signing[:1]), False, 'DIST_P12 DIST_P12_PASSWORD DIST_PROFILES')
    expect('a wrong team id is refused', check(signing, team='abc'), False, 'ASC_TEAM_ID')
    app = fresh()
    done, _ = app.shell('Write the App Store Connect API key', {}, ASC_KEY_ID='A1', ASC_KEY_P8=base64.b64encode(b'PRIVATE KEY').decode())
    expect('the key is written', done, True)
    note('for this user alone', (app.folder / 'keys/AuthKey_A1.p8').stat().st_mode & 0o777 == 0o600)


def main():
    work = Path(sys.argv[1]).resolve()
    work.mkdir(parents=True, exist_ok=True)
    count = iter(range(1000))
    if not search_list().strip():  # a wiped home; there must be a list to put back
        own = str(work / 'before.keychain-db')
        subprocess.run(['security', 'create-keychain', '-p', '', own], check=True)
        subprocess.run(['security', 'list-keychains', '-d', 'user', '-s', own], check=True)
    for platform in ('iOS', 'macOS'):
        print(f'== {platform}')

        def fresh():
            folder = work / f'{platform}-{next(count)}' / 'versionizer-apple'
            folder.mkdir(parents=True)
            return steps.App(folder, platform)

        good, other = importing(fresh, lambda name: Certificate(work / f'certificate-{next(count)}', name))
        profiles(fresh, good, other)
        if platform == 'iOS':
            secrets(fresh)
    print(f'{len(steps.failures)} failed')
    sys.exit(1 if steps.failures else 0)


main()
