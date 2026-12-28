"""Run the pinned analyzer and reject diagnostics outside the Flutter migration."""
from collections import Counter
import subprocess
import sys


# Flutter 3.50 deprecates bundled Material and Cupertino. These ceilings
# allow existing sites to disappear without accepting a different deprecation.
KNOWN = {
    "package:flutter/material.dart": 54,
    "GlobalMaterialLocalizations": 2,
    "GlobalCupertinoLocalizations": 2,
}


def unexpected(lines):
    counts = Counter()
    for line in lines:
        parts = line.split("|", 7)
        if len(parts) == 8 and parts[:3] == ["INFO", "HINT", "DEPRECATED_MEMBER_USE"]:
            symbol = parts[7].partition("' is deprecated")[0].removeprefix("'")
            counts[symbol] += 1
            if counts[symbol] <= KNOWN.get(symbol, 0):
                continue
        if line.strip():
            yield line


def main(dart):
    result = subprocess.run(
        [dart, "analyze", "--format=machine"],
        stdout=subprocess.PIPE, encoding="utf-8", check=False,
    )
    lines = result.stdout.splitlines()
    failures = list(unexpected(lines))
    for line in failures:
        print(line)
    print(f"{len(lines) - len(failures)} known Flutter deprecations, "
          f"{len(failures)} unexpected diagnostics")
    return result.returncode or int(bool(failures))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
