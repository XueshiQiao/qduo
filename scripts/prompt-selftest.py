#!/usr/bin/env python3
"""Runs the input box self-test inside a Debug build
(Sources/App/PromptSelfTest.swift): a plugin's text box in real, invisible
popups, for some three seconds.

While it runs the keyboard is QDuo's for a moment at a time. Ask the person at
the Mac first, and have them not type until it is done.

It runs isolated (QDUO_SELFTEST_ROOT), beside a running QDuo and without its
config or plugins.

    scripts/prompt-selftest.py <QDuo-Debug.app>
"""

import os
import plistlib
import subprocess
import sys
import tempfile


def run_selftest(app_path):
    with open(os.path.join(app_path, "Contents/Info.plist"), "rb") as plist_file:
        program_name = plistlib.load(plist_file)["CFBundleExecutable"]
    program_path = os.path.join(app_path, "Contents/MacOS", program_name)
    with tempfile.TemporaryDirectory(prefix="qduo-prompt.") as scratch_root:
        os.makedirs(os.path.join(scratch_root, "config"))
        test_output = subprocess.run([program_path, "--prompt-selftest"], env={**os.environ, "QDUO_SELFTEST_ROOT": scratch_root},
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=60)
    print(test_output.stdout, end="")
    return test_output.returncode


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(run_selftest(sys.argv[1]))
