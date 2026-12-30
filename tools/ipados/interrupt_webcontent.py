"""Interrupt one new WebContent process in an otherwise idle disposable simulator."""
import argparse
from pathlib import Path
import os
import signal
import subprocess
import time
from uuid import UUID


def wait(log, marker):
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        if log.exists() and marker in log.read_text().splitlines():
            return
        time.sleep(.1)
    raise TimeoutError(marker)


def processes(simulator):
    listing = subprocess.check_output(['ps', '-A', '-o', 'pid=,ppid=,comm='], text=True)
    rows = [line.strip().split(None, 2) for line in listing.splitlines() if line.strip()]
    apps = [(pid, parent) for pid, parent, name in rows
            if f'/CoreSimulator/Devices/{simulator}/' in name
            and name.endswith('/BusyBooks.app/BusyBooks')]
    if len(apps) != 1:
        raise RuntimeError('expected one BusyBooks process on the specified simulator')
    children = {int(pid) for pid, parent, name in rows
                if parent == apps[0][1] and 'SimulatorRuntime' in name
                and name.endswith('/com.apple.WebKit.WebContent')}
    return apps[0], children


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('simulator', type=UUID)
    parser.add_argument('run_log', type=Path)
    args = parser.parse_args()
    if args.run_log.exists():
        parser.error('start before the runner with a new log path')
    simulator = str(args.simulator).upper()
    print('READY', flush=True)
    wait(args.run_log, 'BEFORE_WEBVIEW')
    app, before = processes(simulator)
    if before:
        parser.error('other WebContent processes are active')
    wait(args.run_log, 'WEBVIEW_OPEN')
    after, opened = processes(simulator)
    if after != app or len(opened) != 1 or (after, opened) != processes(simulator):
        parser.error('cannot isolate the new simulator WebContent process')
    os.kill(opened.pop(), signal.SIGTERM)
    print('Terminated the sole new WebContent process on the dedicated simulator')


if __name__ == '__main__':
    main()
