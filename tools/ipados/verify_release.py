#!/usr/bin/env python3
"""Verify the unsigned device application from the release build or archive."""

import argparse
import gzip
import plistlib
import subprocess
from pathlib import Path


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def plist(path):
    with path.open('rb') as file:
        return plistlib.load(file)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    app = parser.parse_args().app
    repo = Path(__file__).resolve().parents[2]
    info = plist(app / 'Info.plist')
    require(info['CFBundleIdentifier'] == 'io.busystack.busybooks', 'Expected production bundle identifier')
    require(info['UIDeviceFamily'] == [2], 'Expected an iPad-only application')
    require(info['MinimumOSVersion'] == '26.7.3', 'Unexpected iPadOS deployment target')
    require(info['DTPlatformName'] == 'iphoneos', 'Expected a hardware build')
    require(info['UILaunchStoryboardName'] == 'LaunchScreen', 'Missing launch storyboard')
    require('CFBundleIcons~ipad' in info or 'CFBundleIcons' in info, 'Missing app icon metadata')
    require(len(set(info['UISupportedInterfaceOrientations~ipad'])) == 4, 'Expected all iPad orientations')
    require(info['UIApplicationSceneManifest']['UIApplicationSupportsMultipleScenes'] is False,
            'Expected one app scene')
    for key in ('UIRequiresFullScreen', 'NSAppTransportSecurity', 'UIBackgroundModes'):
        require(key not in info, f'Unexpected release Info.plist entry: {key}')
    require(not (app / 'embedded.mobileprovision').exists(), 'Expected an archive without a provisioning profile')
    executable = app / info['CFBundleExecutable']
    require(subprocess.check_output(['xcrun', 'lipo', '-archs', executable], text=True).strip() == 'arm64',
            'Expected an ARM64 executable')

    manifest = app / 'PrivacyInfo.xcprivacy'
    require(plist(manifest) == plist(repo / 'ios/Runner/PrivacyInfo.xcprivacy'), 'Packaged app privacy manifest differs')
    names = set()
    for path in sorted(app.rglob('PrivacyInfo.xcprivacy')):
        value = plist(path)
        require(value.get('NSPrivacyTracking', False) is False and not value.get('NSPrivacyTrackingDomains'),
                f'Unexpected tracking declaration: {path.relative_to(app)}')
        if path != manifest:
            require(not value.get('NSPrivacyCollectedDataTypes'),
                    f'Review changed SDK data collection: {path.relative_to(app)}')
        for entry in value.get('NSPrivacyAccessedAPITypes', []):
            require(entry['NSPrivacyAccessedAPIType'].startswith('NSPrivacyAccessedAPICategory')
                    and bool(entry['NSPrivacyAccessedAPITypeReasons']), f'Invalid required-reason API entry: {path}')
        names.add(path.parent.name)
        print(path.relative_to(app))
    require({'Flutter.framework', 'file_selector_ios_file_selector_ios.bundle',
             'url_launcher_ios_url_launcher_ios.bundle'} <= names, 'Missing dependency privacy manifest')

    assets = app / 'Frameworks/App.framework/flutter_assets'
    legal = ['LICENSE', 'NOTICE'] + [str(path.relative_to(repo)) for path in (repo / 'assets/legal').glob('*.txt')]
    for name in sorted(legal):
        require((assets / name).read_bytes() == (repo / name).read_bytes(), f'Missing or changed {name}')
    with gzip.open(assets / 'NOTICES.Z', 'rt', encoding='utf-8') as notices:
        licenses = notices.read()
    for name in ('sqlite3', 'flutter', 'file_selector_ios', 'url_launcher_ios', 'yaru', 'objective_c', 'path_provider_foundation'):
        require(name in licenses, f'Missing Flutter notice for {name}')
    for path in ('kernel_blob.bin', 'isolate_snapshot_data', 'assets/reader/compatibility.js',
                 'assets/reader/capabilities.html'):
        require(not (assets / path).exists(), f'Development resource in release: {path}')
    subprocess.run(['python3', repo / 'tools/verify_vendor.py', '--platform', 'ios', '--bundle', app], check=True)
    print(f"Verified ARM64 iPadOS {info['MinimumOSVersion']}+ release {info['CFBundleShortVersionString']}+{info['CFBundleVersion']}")


if __name__ == '__main__':
    main()
