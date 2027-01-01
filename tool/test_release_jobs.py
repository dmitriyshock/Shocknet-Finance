"""Run the same jq gate used for delivery against historical action matrices."""

import json
from pathlib import Path
import shutil
import subprocess
import unittest


@unittest.skipUnless(shutil.which("jq"), "Release packaging requires jq")
class ReleaseGateTest(unittest.TestCase):
    def accepts(self, tag, jobs, failed=None):
        data = {"jobs": [
            {"name": name, "conclusion": "failure" if failed == name else "success"}
            for name in jobs
        ]}
        path = Path(__file__).with_name("release_jobs.jq")
        result = subprocess.run(
            ["jq", "-e", "--arg", "tag", tag, "-f", str(path)],
            input=json.dumps(data), capture_output=True, text=True, check=False,
        )
        self.assertIn(result.returncode, [0, 1], result.stderr)
        return result.returncode == 0

    def test_release_requires_all_devices_in_its_matrix(self):
        names = ["smoke", "documents", "backup", "export", "statement",
                 "voice", "analytics", "ledger", "shares", "bank-pdf"]
        for tag, count in (("v1.0.0", 0), ("v1.0.1", 3), ("v1.0.2", 8),
                           ("v1.0.3", 9), ("v1.0.4", 10), ("v2.0.0", 10)):
            with self.subTest(tag=tag):
                jobs = ["verify"] + ([f"device ({name})" for name in names[:count]]
                                     if count else ["device"])
                self.assertTrue(self.accepts(tag, jobs))
                self.assertFalse(self.accepts(tag, jobs[:-1]))
                for job in jobs:
                    self.assertFalse(self.accepts(tag, jobs, failed=job))
