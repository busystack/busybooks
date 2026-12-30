"""Keep local qualification output external and check staged or tracked paths."""
import argparse
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def external(path, root=ROOT):
    target = Path(path).expanduser().resolve()
    if target == root or root in target.parents:
        raise ValueError('choose an output directory outside the source checkout')
    return target


def output(component):
    # CI packaging consumes these receipts from a disposable build tree.
    if os.environ.get('GITHUB_ACTIONS') == 'true':
        return ROOT / 'build' / 'release' / component
    base = os.environ.get('BUSYBOOKS_QUALIFICATION_DIR') or (
        Path.home() / 'busystack-qualification' / 'busybooks')
    return external(Path(base) / component)


def generated(name):
    p = Path(name.lower())
    return (p.parts[0] in {'build', 'delivery', 'coverage', 'test-results', 'qualification'}
            or any(segment in {'evidence', 'xcuserdata', 'deriveddata'}
                   or segment.endswith(('.xcresult', '.trace')) for segment in p.parts)
            or p.suffix in {'.log', '.xcactivitylog', '.mobileprovision', '.p12', '.ips',
                            '.profraw', '.ipa', '.xcresult', '.trace', '.dmg'}
            or (p.parts[0] in {'docs', 'tools'} and (
                p.suffix in {'.mov', '.mp4', '.webm', '.png', '.jpeg', '.jpg'}
                or p.name.endswith(('-results.json', '-verification.json', '-timings.csv',
                                    '-rss.csv', 'reader-profile.csv')))))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('component', nargs='?', choices=['linux', 'standalone', 'snap', 'windows'])
    parser.add_argument('--check', action='store_true')
    parser.add_argument('--validate', type=Path)
    args = parser.parse_args()
    if args.validate:
        try:
            external(args.validate)
        except ValueError as error:
            parser.error(str(error))
    elif args.check:
        names = subprocess.check_output(['git', 'ls-files', '-z'], cwd=ROOT).decode().split('\0')
        blocked = [s for s in names if s and generated(s)]
        if blocked:
            parser.error('qualification output in the index:\n' + '\n'.join(blocked))
    elif args.component:
        try:
            print(output(args.component))
        except ValueError as error:
            parser.error(str(error))
    else:
        parser.error('specify a component or --check')


if __name__ == '__main__':
    main()
