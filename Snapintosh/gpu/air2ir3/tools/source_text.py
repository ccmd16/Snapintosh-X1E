# SPDX-License-Identifier: MIT
"""Read a source file the way the compiler sees it after its split parts are included.

src/air2ir3.cpp and src/air2ir3.v0-prototype.cpp are kept under 1,000 lines per file by moving ordered parts
of them into a directory named after the file's stem (src/air2ir3/, src/air2ir3.v0-prototype/) and
`#include`-ing those parts back in their original order. The compiler still sees one translation unit.
Tools that hash or inspect the sources must cover the parts too.

This is the same reader as Snapintosh's tools/source_text.py (same functions, same rules), kept here so this
repository's tools work without the Snapintosh checkout around it.

    from source_text import read_source, source_files
"""
import re
from pathlib import Path

_QUOTED_INCLUDE = re.compile(r'^[ \t]*#[ \t]*include[ \t]+"([^"]+)"[^\n]*$', re.M)


def part_directory(path):
    """The directory holding the parts of `path`: src/air2ir3.cpp -> src/air2ir3/."""
    path = Path(path)
    return path.parent / path.stem


def read_source(path):
    """Return the text of `path` with its own split parts expanded inline, in include order."""
    path = Path(path)
    text = path.read_text()
    parts = part_directory(path).resolve()

    def expand(match):
        target = (path.parent / match.group(1)).resolve()
        if target.parent != parts or not target.is_file():
            return match.group(0)
        return read_source(target).rstrip('\n')

    return _QUOTED_INCLUDE.sub(expand, text)


def source_files(path):
    """`path` followed by every part file it includes, in include order (for hashing or watching a unit)."""
    path = Path(path).resolve()
    files = [path]
    parts = part_directory(path).resolve()
    for match in _QUOTED_INCLUDE.finditer(path.read_text()):
        target = (path.parent / match.group(1)).resolve()
        if target.parent == parts and target.is_file():
            files.extend(source_files(target))
    return files
