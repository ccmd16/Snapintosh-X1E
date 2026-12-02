#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise the resource report parser without firmware or a boot device."""

import runpy
import unittest
from pathlib import Path

parse_resources = runpy.run_path(Path(__file__).with_name('export-kernel-bundle.py'))['parse_resources']

REPORT = ('MMFR2 EL1 0x0000000001000000\r\n'
          'NV FIELD 0x0000000000000001\r\n'
          'COUNTER HZ 0x0000000003b9aca0\r\n'
          'UEFI RAM CANDIDATE BASE 0x0000000048000000\r\n'
          'UEFI RAM CANDIDATE BYTES 0x0000000030001000\r\n')


class ResourceReportTest(unittest.TestCase):
    def test_supported_encodings_keep_exact_range(self):
        for encoding in ('ascii', 'utf-8-sig', 'utf-16', 'utf-16-le'):
            with self.subTest(encoding=encoding):
                self.assertEqual(parse_resources(REPORT.encode(encoding)),
                                 (0x48000000, 0x30001000, 62_500_000))

    def test_rejects_missing_or_repeated_fields(self):
        for text in (REPORT.split('UEFI RAM CANDIDATE BYTES')[0], REPORT + REPORT):
            with self.subTest(report=text):
                with self.assertRaisesRegex(ValueError, 'resource report needs one'):
                    parse_resources(text.encode('ascii'))

    def test_rejects_bad_values_and_error_reports(self):
        for text, message in (
            (REPORT.replace('3b9aca0', '3b9acaX'), 'invalid COUNTER HZ'),
            (REPORT.replace('1000000', '0000000'), 'NV FIELD does not match'),
            (REPORT.replace('30001000', '30001001'), 'whole number of pages'),
            (REPORT + 'UEFI MEMORY MAP ERROR 0x8000000000000005\r\n', 'no valid UEFI RAM'),
            (REPORT + 'NO ALIGNED UEFI RAM CANDIDATE\r\n', 'no valid UEFI RAM'),
        ):
            with self.subTest(message=message):
                with self.assertRaisesRegex(ValueError, message):
                    parse_resources(text.encode('ascii'))


if __name__ == '__main__':
    unittest.main()
