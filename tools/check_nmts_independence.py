"""GitHub-only source guard for NMTS identity, versions, and embedded credentials."""
import os
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main():
    if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
        raise SystemExit('Checks must run on GitHub hosted Actions runners.')
    requirements = {
        'android_app/android/app/build.gradle.kts': 'applicationId = "com.tangxl00.nmts"',
        'ios/tingshu/project.yml': 'PRODUCT_BUNDLE_IDENTIFIER: com.tangxl00.nmts.ios',
    }
    failures = []
    if os.environ.get('GITHUB_REPOSITORY') != 'tangxl00/NMTS':
        failures.append('This workflow is restricted to tangxl00/NMTS')
    for name, expected in requirements.items():
        if expected not in (ROOT / name).read_text(encoding='utf-8'):
            failures.append(name + ': independent app identity missing')
    android = (ROOT / 'android_app/pubspec.yaml').read_text(encoding='utf-8')
    ios = (ROOT / 'ios/tingshu/project.yml').read_text(encoding='utf-8')
    if 'NMTSCloudBaseURL: "$(NMTS_CLOUD_BASE_URL)"' not in ios:
        failures.append('The iOS public endpoint must be mapped into the generated Info.plist')
    storage = (ROOT / 'ios/tingshu/tingshu/Services/NMTSStorage.swift').read_text(encoding='utf-8')
    container = (ROOT / 'ios/tingshu/tingshu/App/AppContainer.swift').read_text(encoding='utf-8')
    if 'NMTSStorage.openLibrary' not in container:
        failures.append('The production iOS library must use the isolated NMTS store')
    if not all(value in storage for value in [
        'com.tangxl00.nmts', 'nmts.store', 'url: url, cloudKitDatabase: .none',
        'SQLITE_OPEN_READONLY', 'sqlite3_backup_init',
    ]):
        failures.append('The isolated iOS store must disable CloudKit and preserve the legacy database')
    for name in ['ios/tingshu/tingshu/UI/Mine/LibraryTransfer.swift',
                 'android_app/lib/ios_style/library_sync.dart']:
        text = (ROOT / name).read_text(encoding='utf-8')
        if not any(value in text for value in ['com.tangxl00.nmts', 'NMTSStorage.application']) or 'tingshu-v1.json' in text:
            failures.append(name + ': backup application identity must be isolated')
    android_version = re.search(r'^version: ([0-9]+\.[0-9]+\.[0-9]+)\+([1-9][0-9]*)$', android, re.M)
    ios_version = re.search(r'^\s*MARKETING_VERSION: ([0-9]+\.[0-9]+\.[0-9]+)$', ios, re.M)
    ios_build = re.search(r'^\s*CURRENT_PROJECT_VERSION: ([1-9][0-9]*)$', ios, re.M)
    if not android_version or not ios_version or not ios_build:
        failures.append('Both clients must declare a semantic version and positive build number')
    elif android_version.groups() != (ios_version[1], ios_build[1]):
        failures.append('Android and iOS version/build numbers must match')
    patterns = {
        'Telegram bot token': re.compile(r'(?<![A-Za-z0-9])[0-9]{8,12}:[A-Za-z0-9_-]{30,}(?![A-Za-z0-9])'),
        'GitHub token': re.compile(r'gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{50,}'),
        'private key': re.compile(r'-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----'),
        'session cookie value': re.compile(r'1&_token=[A-Za-z0-9&_%.-]{20,}'),
        'Tencent cloud secret': re.compile(r'AKID[A-Za-z0-9]{30,}'),
    }
    tracked = subprocess.check_output(['git', 'ls-files', '-z'], cwd=ROOT).decode().split('\0')
    for name in tracked:
        path = ROOT / name
        if not name or not path.is_file() or path.stat().st_size > 2_000_000:
            continue
        try:
            text = path.read_text(encoding='utf-8')
        except UnicodeDecodeError:
            continue
        for label, pattern in patterns.items():
            if pattern.search(text):
                # Never print the matched value or surrounding source.
                failures.append(name + ': possible ' + label)
    if failures:
        raise SystemExit('\n'.join(failures))
    print('NMTS identity, matching versions, and current-tree embedded credential guards passed.')


if __name__ == '__main__':
    main()
