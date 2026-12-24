"""Local checks for the production transfer controls, without external services."""
from datetime import date
from http.client import HTTPConnection
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import time
import unittest

from traffic_budget import check

OPS = Path(__file__).resolve().parent


class TransferTest(unittest.TestCase):
    def test_budget_includes_completed_and_interrupted_responses(self):
        day = date(2026, 12, 24)
        for amount, expected in [(69, 0), (70, 70), (89, 70), (90, 90), (100, 100)]:
            lines = [
                "2026-12-23T15:59:59+00:00 other 200 10 999 1.1",
                "2026-12-23T16:00:00+00:00 file 206 11 20 0.1",
                f"2026-12-24T03:00:00+08:00 package 499 12 {amount - 20} 3.2",
            ]
            level, total, by_group = check(lines, day, 100)
            self.assertEqual((level, total, by_group["file"]), (expected, amount, 20))
        for lines in ([], ["bad"], ["2026-12-23T00:00:00+08:00 sync 200 0 99 0"]):
            with self.assertRaises(ValueError):
                check(lines, day, 100)

    @unittest.skipUnless(os.name == "posix", "Linux production script")
    def test_oss_preflight_checks_region_endpoint_tls_and_referer(self):
        good = dict(REGION="cn-beijing", ENDPOINT="oss-cn-beijing-internal.aliyuncs.com",
                    USE_SSL="1", REFERER="https://zhixin.chensiyuan.work", BUCKET="test")
        for change in [{}, {"REGION": "cn-example"}, {"ENDPOINT": "oss-cn-beijing.aliyuncs.com"},
                       {"USE_SSL": "0"}, {"REFERER": ""}, {"BUCKET": ""}]:
            env = {"ZHIXIN_S3_" + key: val for key, val in (good | change).items()}
            result = subprocess.run(["/bin/sh", OPS / "check-production-oss.sh"],
                                    env=env, capture_output=True)
            self.assertEqual(result.returncode, int(bool(change)))
            self.assertNotIn(b"aliyuncs.com", result.stderr)

    @unittest.skipUnless(shutil.which("nginx") and os.name == "posix", "requires Nginx")
    def test_nginx_download_policy(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            base.chmod(0o755)
            listener = str(base / "site.sock")
            (base / "downloads").mkdir(mode=0o755)
            (base / "downloads/zhixin-1.0.0.apk").write_bytes(b"demo")
            (base / "downloads/private.txt").write_bytes(b"private")
            http = (OPS / "transfer-http.conf").read_text(encoding="utf8")
            site = (OPS / "transfer-site.conf").read_text(encoding="utf8")
            site = site.replace("/opt/zhixin", tmp).replace("/var/log/nginx", tmp)
            config = base / "nginx.conf"
            config.write_text(f"""
                daemon off;
                pid {base}/nginx.pid;
                events {{}}
                http {{
                    {http}
                    client_body_temp_path {base}/body;
                    proxy_temp_path {base}/proxy;
                    fastcgi_temp_path {base}/fastcgi;
                    scgi_temp_path {base}/scgi;
                    uwsgi_temp_path {base}/uwsgi;
                    server {{
                        listen unix:{listener};
                        server_name localhost;
                        {site}
                    }}
                }}
            """, encoding="utf8")
            cmd = ["nginx", "-p", tmp, "-c", str(config), "-e", "stderr"]
            subprocess.run(cmd + ["-t"], check=True, capture_output=True)
            nginx = subprocess.Popen(cmd, stderr=subprocess.PIPE)
            try:
                for _ in range(100):
                    pid = base / "nginx.pid"
                    if pid.exists() and pid.read_text().strip() == str(nginx.pid):
                        break
                    time.sleep(0.01)
                client = HTTPConnection("localhost", timeout=2)
                client.sock = socket.socket(socket.AF_UNIX)
                self.addCleanup(client.close)
                client.sock.settimeout(2)
                client.sock.connect(listener)
                client.request("GET", "/downloads/zhixin-1.0.0.apk?test=hidden",
                               headers={"Range": "bytes=0-1"})
                with client.getresponse() as response:
                    self.assertEqual((response.status, response.read()), (206, b"de"))
                    self.assertEqual(response.headers["Strict-Transport-Security"], "max-age=31536000")
                client.request("GET", "/downloads/private.txt")
                with client.getresponse() as response:
                    self.assertEqual(response.status, 404)
                    response.read()
                for _ in range(5):
                    client.request("HEAD", "/downloads/zhixin-1.0.0.apk")
                    with client.getresponse() as response:
                        if response.status == 429:
                            break
                        self.assertEqual(response.status, 200)
                else:
                    self.fail("missing public download rate limit")
                client.close()
                log = (base / "zhixin-traffic.log").read_text()
                self.assertIn(" package 206 ", log)
                self.assertNotIn("hidden", log)
                self.assertNotIn("private", log)
            finally:
                nginx.terminate()
                _, errors = nginx.communicate(timeout=5)
                self.assertEqual(nginx.returncode, 0, errors.decode())
