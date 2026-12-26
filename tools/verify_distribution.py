#!/usr/bin/env python3
"""Inspect the shipped application, native architecture, assets and provenance."""
import argparse
import configparser
import ctypes
import json
import os
from pathlib import Path
import struct
import sys

from release_metadata import appstream_version, sha256, versions
from verify_vendor import load_manifest, verify_bundle

ROOT = Path(__file__).resolve().parents[1]
APP_ID = 'io.busystack.busybooks'
PORTABLE_DESKTOP = Path(f'share/applications/{APP_ID}.desktop')


def verify_linux_launcher(root, desktop, *, snap=False, installed=False):
    """Follow the actual desktop entry to its original, decodable artwork."""
    parser = configparser.ConfigParser(interpolation=None)
    with desktop.open(encoding='utf-8') as stream:
        parser.read_file(stream)
    entry = parser['Desktop Entry']
    if entry.get('Name') != 'BusyBooks' or entry.get('StartupWMClass') != APP_ID:
        raise ValueError(f'Desktop launcher identity differs: {desktop}')
    executable = (entry.get('Exec') or '').split(maxsplit=1)
    expected = '/snap/bin/busybooks' if installed else 'busybooks'
    if executable != [expected, '%F']:
        raise ValueError(f'Unexpected Exec in {desktop}: {entry.get("Exec")}')
    if installed and not os.access(expected, os.X_OK):
        raise ValueError(f'Missing installed Snap command: {expected}')
    icon = entry.get('Icon', '')
    if not snap and icon == APP_ID:
        target = root / 'share/icons/hicolor/scalable/apps' / f'{icon}.svg'
    elif snap and not installed and icon.startswith('${SNAP}/'):
        target = root / icon.removeprefix('${SNAP}/')
    elif snap and installed and Path(icon).is_absolute():
        target = Path(icon)
    else:
        raise ValueError(f'Unexpected Icon in {desktop}: {icon!r}')
    target = target.resolve(strict=True)
    if not target.is_relative_to(root.resolve(strict=True)):
        raise ValueError(f'Desktop icon is outside the distribution: {target}')
    approved = ROOT / 'assets/branding' / f'busybooks_logo{target.suffix}'
    if target.suffix not in {'.svg', '.png'} or sha256(target) != sha256(approved):
        raise ValueError(f'Desktop icon differs from the approved artwork: {target}')
    pixbuf = ctypes.CDLL('libgdk_pixbuf-2.0.so.0')
    pixbuf.gdk_pixbuf_new_from_file.argtypes = [ctypes.c_char_p, ctypes.c_void_p]
    pixbuf.gdk_pixbuf_new_from_file.restype = ctypes.c_void_p
    image = pixbuf.gdk_pixbuf_new_from_file(os.fsencode(target), None)
    if not image:
        raise ValueError(f'GdkPixbuf could not decode the desktop icon: {target}')
    pixbuf.g_object_unref.argtypes = [ctypes.c_void_p]
    pixbuf.g_object_unref.restype = None
    pixbuf.g_object_unref(image)
    return dict(desktop=str(desktop), icon=icon, iconFile=str(target))


def verify_native(stream, relative, platform):
    header = stream.read(64)
    native = relative.name in {'busybooks', 'busybooks.exe', 'busybooks_comic_archive', 'busybooks_comic_archive.exe', 'unins000.exe'} or relative.suffix.lower() in {'.dll', '.so'} or '.so.' in relative.name
    # Flutter's WindowsAotBundle ships an app-aot-elf snapshot. Windows loads
    # this through Flutter, while application executables and DLLs remain PE.
    aot = platform == 'windows' and relative.as_posix() == 'data/app.so'
    expected_magic = b'\x7fELF' if platform == 'linux' or aot else b'MZ'
    if native and not header.startswith(expected_magic):
        raise ValueError(f'Invalid native binary: {relative}')
    if header[:4] == b'\x7fELF':
        if len(header) < 20 or header[4:6] != b'\x02\x01' or struct.unpack_from('<H', header, 18)[0] != 62:
            raise ValueError(f'Expected x64 ELF: {relative}')
    elif header[:2] == b'MZ':
        if len(header) < 64:
            raise ValueError(f'Truncated Windows PE: {relative}')
        stream.seek(struct.unpack_from('<I', header, 60)[0])
        pe = stream.read(6)
        # Inno 6's uninstaller and Microsoft's runtime launchers can be x86
        # even in an x64 application installation.
        bootstrap = relative.as_posix() in {
            'MicrosoftEdgeWebView2RuntimeInstallerX64.exe',
            'VC_redist.x64.exe', 'unins000.exe',
        }
        allowed = {b'PE\0\0d\x86', b'PE\0\0L\x01'} if bootstrap else {b'PE\0\0d\x86'}
        if pe not in allowed:
            raise ValueError(f'Unexpected Windows PE architecture: {relative}')


def verify(root, platform, *, snap_launcher=None, installed_snap=False):
    required = ['data/icudtl.dat', 'data/flutter_assets/AssetManifest.bin']
    if platform == 'windows':
        required += ['busybooks.exe', 'busybooks_comic_archive.exe', 'flutter_windows.dll', 'data/app.so']
        if not list(root.rglob('*sqlite3*.dll')):
            raise ValueError('Missing bundled Windows SQLite native asset')
    else:
        required += ['busybooks', 'busybooks_comic_archive', 'lib/libflutter_linux_gtk.so',
                     'lib/libapp.so', 'lib/libsqlite3.so',
                     str(PORTABLE_DESKTOP), 'tools/install_linux_desktop.py',
                     'share/icons/hicolor/scalable/apps/io.busystack.busybooks.svg',
                     'share/metainfo/io.busystack.busybooks.metainfo.xml',
                     'share/mime/packages/io.busystack.busybooks.mime.xml',
                     'share/licenses/busybooks/LICENSE', 'share/licenses/busybooks/NOTICE']
    for name in required:
        path = root / name
        if not path.is_file() or not path.stat().st_size:
            raise ValueError(f'Missing or empty distribution file: {path}')
    manifest = load_manifest(ROOT / 'tools/vendor-manifest.json')
    verify_bundle(manifest, root, platform)
    owned_assets = 0
    for source in (ROOT / 'assets').rglob('*'):
        if not source.is_file():
            continue
        relative = source.relative_to(ROOT).as_posix()
        if relative in manifest['sha256']:
            continue  # The upstream verifier already checks these exact bytes.
        shipped = root / 'data/flutter_assets' / relative
        if not shipped.is_file() or sha256(shipped) != sha256(source):
            raise ValueError(f'Missing or changed application asset: {relative}')
        owned_assets += 1
    version, build = versions()
    launchers = []
    if platform == 'linux':
        helper = root / 'tools/install_linux_desktop.py'
        if (not os.access(helper, os.X_OK) or
                sha256(helper) != sha256(ROOT / 'tools/install_linux_desktop.py')):
            raise ValueError(f'Desktop registration helper is unusable or changed: {helper}')
        launchers.append(verify_linux_launcher(root, root / PORTABLE_DESKTOP))
        if snap_launcher is not None:
            launchers.append(verify_linux_launcher(
                root, snap_launcher, snap=True, installed=installed_snap))
        if appstream_version(root / 'share/metainfo/io.busystack.busybooks.metainfo.xml') != f'v{version}':
            raise ValueError('Bundled Linux AppStream identity/version differs')
        metadata = json.loads((root / 'data/flutter_assets/version.json').read_text(encoding='utf-8'))
        if (metadata.get('version'), metadata.get('build_number'), metadata.get('app_name')) != (version, build, 'busybooks'):
            raise ValueError(f'Bundled Flutter application metadata differs: {metadata}')
    # Windows packaging and installed-package qualification validate the native
    # executable's VERSIONINFO using System.Diagnostics.FileVersionInfo. The
    # pinned Windows build does not generate Linux's version.json asset.
    inventory = []
    for path in sorted(root.rglob('*')):
        relative = path.relative_to(root)
        if any(p.lower() in {'.git', '.aws', '.env', 'credentials', 'id_rsa', 'id_ed25519'} for p in relative.parts) or path.suffix.lower() in {'.pfx', '.p12', '.key'}:
            raise ValueError(f'Unexpected credential/development file: {relative}')
        if not path.is_file():
            continue
        # Linux runtime trust stores contain public PEM certificates legitimately.
        if path.suffix.lower() == '.pem' and b'PRIVATE KEY' in path.read_bytes():
            raise ValueError(f'Unexpected private key: {relative}')
        with path.open('rb') as stream:
            verify_native(stream, relative, platform)
        inventory.append(dict(path=relative.as_posix(), bytes=path.stat().st_size, sha256=sha256(path)))
    return dict(platform=platform, architecture='x64', applicationAssets=owned_assets,
                files=inventory, status='passed', **({'launchers': launchers} if launchers else {}))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', required=True, choices=['linux', 'windows'])
    parser.add_argument('--bundle', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    launcher = parser.add_mutually_exclusive_group()
    launcher.add_argument('--snap-launcher', type=Path, help='generated meta/gui desktop entry')
    launcher.add_argument('--installed-snap-launcher', type=Path, help='desktop entry exported by snapd')
    args = parser.parse_args()
    try:
        result = verify(args.bundle.resolve(strict=True), args.platform,
                        snap_launcher=args.snap_launcher or args.installed_snap_launcher,
                        installed_snap=args.installed_snap_launcher is not None)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
        print(f"Verified {len(result['files'])} distribution files ({args.platform} x64)")
    except (ValueError, OSError, configparser.Error, KeyError) as error:
        parser.exit(1, f'Distribution verification failed: {error}\n')


if __name__ == '__main__':
    main()
