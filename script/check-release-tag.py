#!/usr/bin/env python3
"""Print the exact marketing version for a matching release tag."""

from pathlib import Path
import re
import sys


def main():
    if len(sys.argv) != 2 or not re.fullmatch(r'v[0-9]+(?:\.[0-9]+){1,2}', sys.argv[1]):
        sys.exit('Expected a release tag of the form vX.Y or vX.Y.Z.')
    version = sys.argv[1][1:]
    raw = (Path(__file__).resolve().parents[1] / 'VERSION').read_bytes()
    if raw not in (version.encode(), (version + '\n').encode()):
        sys.exit('Release tag does not exactly match VERSION.')
    print(version)


if __name__ == '__main__':
    main()
