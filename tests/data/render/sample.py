#!/usr/bin/env python3
"""A sample module.

It has a docstring over several lines.
"""
import os
from dataclasses import dataclass

LIMIT = 1024  # bytes


@dataclass
class Upload:
    name: str
    size: int = 0

    def describe(self, unit="B") -> str:
        '''Single-quoted docstring.'''
        if self.size > LIMIT and unit != 'B':
            return f"{self.name}: {self.size / LIMIT:.1f} KiB"
        return "%s: %d %s" % (self.name, self.size, unit)


for path in os.listdir("."):
    print(Upload(path, 0x1F).describe(), end="\n")  # trailing comment
