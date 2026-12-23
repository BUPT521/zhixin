"""Regression checks for the separation of production, signing and backup access."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]


class DeploymentTest(unittest.TestCase):
    def test_release_keys_are_environment_scoped(self):
        for workflow, environment, prefix in [
            ("deploy-server", "production", "DEPLOY_"),
            ("release", "signing", "RELEASE_"),
        ]:
            text = (ROOT / ".github" / "workflows" / f"{workflow}.yml").read_text(encoding="utf8")
            self.assertIn(f"if: github.ref == 'refs/heads/main' && github.ref_protected\n    environment: {environment}", text)
            secrets = re.findall(r"secrets\.([A-Z0-9_]+)", text)
            self.assertTrue(any(s.startswith("PROD_" + prefix) for s in secrets))
            self.assertFalse(any(s.startswith(prefix) for s in secrets))
            if environment == "production":
                self.assertIn("vars.PRODUCTION_READY", text)
                self.assertNotIn("install-ops.sh", text)
                self.assertNotIn("source /etc/zhixin", text)
                self.assertEqual(re.findall(r"^ +sudo (.*)$", text, re.M),
                                 ["/usr/bin/systemctl restart zhixin-api"])

    def test_backup_credentials_do_not_use_arguments_or_api_identity(self):
        ops = ROOT / "server" / "ops"
        backup = (ops / "backup-db.sh").read_text(encoding="utf8")
        self.assertIn("/etc/zhixin/backup.env", backup)
        self.assertNotIn("/etc/zhixin/api.env", backup)
        self.assertNotIn("--access-key", backup)
        self.assertIn("OSS_ACCESS_KEY_SECRET=", backup)
        installer = (ops / "install-ops.sh").read_text(encoding="utf8")
        self.assertIn('[ "$#" = 0 ]', installer)
        self.assertIn("trusted_path", installer)

    def test_container_inputs_pinned(self):
        dockerfile = (ROOT / "server" / "Dockerfile").read_text(encoding="utf8")
        for source in re.findall(r"^FROM (\S+)", dockerfile, re.M):
            if ":" in source:
                self.assertRegex(source, r"@sha256:[0-9a-f]{64}$")
        self.assertNotRegex(dockerfile, r"(?m)^COPY \. ")
        self.assertIn("--require-hashes", dockerfile)
