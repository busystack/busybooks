"""Check WebContent ownership on a physical iPad using public CoreDevice process information."""

import argparse
import json
from pathlib import Path, PurePosixPath
import subprocess
import time
from urllib.parse import urlsplit


def process_ids(device):
    args = [
        'xcrun', 'devicectl', 'device', 'info', 'processes', '--device', device,
        '--timeout', '5', '--quiet', '--json-output', '-',
    ]
    result = subprocess.run(args, capture_output=True, check=True, text=True)
    applications, renderers = set(), set()
    for row in json.loads(result.stdout)['result']['runningProcesses']:
        program = PurePosixPath(urlsplit(row['executable']).path)
        pid = row['processIdentifier']
        if program.name == 'BusyBooks' and program.parent.name == 'BusyBooks.app':
            applications.add(pid)
        if program.name == 'com.apple.WebKit.WebContent':
            renderers.add(pid)
    return applications, renderers


def observe(device, log, marker, matches, *, startup=False):
    deadline = time.monotonic() + (120 if startup else 25)
    while time.monotonic() < deadline:
        if log.is_file() and marker in log.read_text(errors='replace').splitlines():
            apps, renderers = process_ids(device)
            if len(apps) == 1 and matches(apps, renderers):
                print(marker, 'BusyBooks:', len(apps), 'WebContent:', len(renderers), flush=True)
                return apps, renderers
        time.sleep(.5)
    raise TimeoutError(f'Could not establish process ownership at {marker}')


def verify_owner(device, log):
    def watch(marker, predicate, *, startup=False):
        return observe(device, log, marker, predicate, startup=startup)

    app, _ = watch('WEBPROOF_HOME', lambda _, renderers: not renderers, startup=True)
    _, opened = watch(
        'WEBPROOF_READER',
        lambda apps, renderers: apps == app and len(renderers) == 1,
    )
    watch('WEBPROOF_CLOSED', lambda apps, renderers: apps == app and not renderers)
    _, reopened = watch(
        'WEBPROOF_REOPENED',
        lambda apps, renderers: apps == app and len(renderers) == 1
        and renderers.isdisjoint(opened),
    )
    if process_ids(device) != (app, reopened):
        raise RuntimeError('Process set changed after the ownership check')
    renderer, = reopened
    print('Verified a single new WebContent process across two reader lifetimes.', flush=True)
    return app, renderer


def interrupt(device, app, renderer):
    args = [
        'xcrun', 'devicectl', 'device', 'process', 'signal', '--device', device,
        '--pid', str(renderer), '--signal', '15', '--timeout', '5', '--quiet',
    ]
    if subprocess.run(args, capture_output=True).returncode:
        raise RuntimeError('CoreDevice refused SIGTERM for the verified process')
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        active, renderers = process_ids(device)
        if active == app and renderer not in renderers:
            print('Verified WebContent exited and the BusyBooks process stayed running.', flush=True)
            return
        if active != app:
            raise RuntimeError('BusyBooks exited during the WebContent check')
        time.sleep(.2)
    raise TimeoutError('The verified renderer did not exit')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device')
    parser.add_argument('run_log', type=Path)
    parser.add_argument('--interrupt', action='store_true')
    args = parser.parse_args()
    if args.run_log.exists():
        parser.error('Start before XCTest with a fresh output path')

    print('READY', flush=True)
    app, renderer = verify_owner(args.device, args.run_log)
    if args.interrupt:
        interrupt(args.device, app, renderer)


if __name__ == '__main__':
    main()
