"""Regression checks for the separation of production, signing and backup access."""
import os
from pathlib import Path
import re
import runpy
import tempfile
import unittest
from unittest import mock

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
                self.assertNotIn("/etc/zhixin/api.env", text)
                self.assertNotIn("sudo ", text)
                self.assertIn("< server/ops/deploy-api.sh", text)
                self.assertIn("github.run_attempt", text)
                self.assertIn("sha256sum server/zhixin-api", text)
                self.assertIn("git ls-remote --exit-code origin refs/heads/main", text)
                script = (ROOT / "server/ops/deploy-api.sh").read_text(encoding="utf8")
                self.assertEqual(re.findall(r"sudo (.*?)(?: &&| \|\||$)", script, re.M), [
                    "/usr/bin/systemctl start zhixin-preflight.service",
                    "/usr/bin/systemctl restart zhixin-api",
                ])

    def test_preflight_is_isolated_from_the_running_api(self):
        ops = ROOT / "server/ops"
        unit = (ops / "zhixin-preflight.service").read_text(encoding="utf8")
        for line in ("Type=oneshot", "User=zhixin", "ProtectSystem=strict",
                     "NoNewPrivileges=yes", "EnvironmentFile=/etc/zhixin/api.env",
                     "ExecStart=/opt/zhixin/bin/zhixin-api.candidate check-schema"):
            self.assertIn(line, unit.splitlines())
        self.assertNotIn("Conflicts=", unit)
        self.assertNotIn("ExecStop=", unit)
        self.assertNotIn("RemainAfterExit=yes", unit)
        self.assertNotIn("ZHIXIN_APPLY_SCHEMA=1", unit)

    def test_preflight_checks_real_service_limits_and_interpreter(self):
        check = runpy.run_path(str(ROOT / "server/ops/preflight-env.py"))["check"]
        with tempfile.TemporaryDirectory() as directory, mock.patch.dict(os.environ, {
            "TMPDIR": directory, "ZHIXIN_PDF_PYTHON": "/opt/test/bin/python3",
            "ZHIXIN_PDF_PARSER_TIMEOUT": "10m",
        }, clear=True), mock.patch("shutil.disk_usage") as disk, \
                mock.patch("subprocess.check_output", return_value="ext4\n"), \
                mock.patch("subprocess.run") as pdf:
            disk.return_value.free = 8 * 1024**3
            for key, value in [
                ("ZHIXIN_APPLY_SCHEMA", "1"),
                ("ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES", "1024"),
                ("ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES", "1024"),
            ]:
                with self.subTest(key=key), mock.patch.dict(os.environ, {key: value}):
                    with self.assertRaises(SystemExit):
                        check()
            disk.return_value.free = 1
            with self.assertRaises(SystemExit):
                check()
            pdf.assert_not_called()
            disk.return_value.free = 8 * 1024**3
            check()
            disk.assert_called_with(directory)
            self.assertEqual(pdf.call_args.args[0][:2], ["/opt/test/bin/python3", "-I"])
            self.assertTrue(pdf.call_args.kwargs["check"])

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
