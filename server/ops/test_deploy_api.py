"""Exercise the SSH entry point with local files, real flock and simulated services."""

import gzip
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("deploy-api.sh")
ARGS = ("0123456789ab", "1234", "2")
ARCHIVE = "zhixin-api.new-" + "-".join(ARGS) + ".gz"

# BASH_ENV leaves the submitted script unchanged. Only redirect its fixed directory,
# the two privileged commands and loopback probes. Run all file operations for real.
HARNESS = r"""
cd() {
    [[ $# == 1 && $1 == /opt/zhixin/bin ]] || exit 95
    builtin cd "$SANDBOX"
}

sudo() {
    case "$*" in
        '/usr/bin/systemctl start zhixin-preflight.service')
            local binary
            binary=$(cat zhixin-api.candidate)
            echo "check $binary" >> events
            [[ $(stat -c %a zhixin-api.candidate) == 555 ]] || return 96
            if [[ $binary == "$TAMPER" ]]; then
                chmod u+w zhixin-api.candidate
                printf 'changed' > zhixin-api.candidate
                chmod 0555 zhixin-api.candidate
            elif [[ $binary == "$WRITABLE" ]]; then
                chmod u+w zhixin-api.candidate
            fi
            [[ $binary != "$REJECT" ]] ;;
        '/usr/bin/systemctl restart zhixin-api')
            local binary
            binary=$(cat zhixin-api)
            echo "restart $binary" >> events
            [[ -x zhixin-api && $binary != "$FAIL_RESTART" ]] || return 1
            echo "$binary" > running ;;
        *) echo "unexpected $*" >> events; return 97 ;;
    esac
}

curl() {
    local output binary
    [[ ${!#} == http://127.0.0.1:8080/readyz ]] || return 98
    while (( $# )); do
        if [[ $1 == -o ]]; then output=$2; break; fi
        shift
    done
    binary=$(cat running)
    echo "probe $binary" >> events
    if [[ $binary == "$DOWN" ]]; then return 7; fi
    if [[ $binary == "$EMPTY" ]]; then echo 200; return 0; fi
    if [[ $binary == "$DELAY" && ! -e retried ]]; then
        touch retried
        return 7
    fi
    if [[ $binary == "$BAD_STATUS" ]]; then
        echo '{"status":"starting"}' > "$output"
    else
        echo '{"status":"ready"}' > "$output"
    fi
    if [[ $binary == "$REDIRECT" ]]; then echo 302; else echo 200; fi
}

sleep() { [[ $* == 1 ]]; }

mv() {
    command mv "$@" || return 1
    if [[ ${!#} != zhixin-api ]]; then return 0; fi
    if [[ $(cat zhixin-api) == "$INTERRUPT" ]]; then
        kill -HUP "$$"
    elif [[ $(cat zhixin-api) == "$REPLACED" ]]; then
        chmod u+w zhixin-api
        printf 'replaced' > zhixin-api
        chmod 0555 zhixin-api
    fi
}
"""


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


@unittest.skipUnless(sys.platform.startswith("linux"), "Linux deployment script")
class DeployApiTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.api = self.root / "zhixin-api"
        self.candidate = self.root / "zhixin-api.candidate"
        self.backup = self.root / ("zhixin-api.prev-" + digest("old"))
        self.archive = self.root / ARCHIVE
        self.events = self.root / "events"
        self.harness = self.root / "harness"
        self.harness.write_text(HARNESS)
        self.api.write_text("old")
        self.api.chmod(0o555)
        (self.root / "running").write_text("old")
        self.archive.write_bytes(gzip.compress(b"new"))

    def deploy(self, args=(*ARGS, digest("new")), **conditions):
        self.events.write_text("")
        env = dict.fromkeys(
            ("TAMPER", "REJECT", "FAIL_RESTART", "DOWN", "DELAY", "BAD_STATUS",
             "REDIRECT", "INTERRUPT", "WRITABLE", "EMPTY", "REPLACED"), ""
        )
        env.update(conditions)
        env.update(PATH="/usr/bin:/bin", BASH_ENV=str(self.harness), SANDBOX=str(self.root))
        result = subprocess.run(
            ["bash", "-s", "--", *args], input=SCRIPT.read_bytes(), env=env,
            cwd=self.root, capture_output=True, timeout=15,
        )
        self.log = self.events.read_text().splitlines()
        self.output = (result.stdout + result.stderr).decode()
        self.assertFalse(list(self.root.glob(".zhixin-deploy.*")), self.output)
        return result.returncode

    def test_replace_then_rerun_preserves_independent_backup(self):
        with self.api.open() as old:
            self.assertEqual(self.deploy(DELAY="new"), 0, self.output)
            self.assertEqual(old.read(), "old")
            self.assertNotEqual(os.fstat(old.fileno()).st_ino, self.backup.stat().st_ino)
        self.assertEqual(self.log, ["check new", "probe old", "restart new", "probe new", "probe new"])
        self.assertEqual(self.api.read_text(), "new")
        self.assertEqual(self.backup.read_text(), "old")
        self.assertFalse(self.archive.exists())
        self.assertFalse(self.candidate.exists())
        before = self.backup.stat()
        self.archive.write_bytes(gzip.compress(b"new"))
        self.assertEqual(self.deploy(), 0, self.output)
        self.assertEqual(self.log, ["check new", "probe new"])
        self.assertEqual(self.backup.stat().st_ino, before.st_ino)
        self.assertEqual(self.backup.stat().st_mtime_ns, before.st_mtime_ns)
        self.assertEqual(list(self.root.glob("zhixin-api.prev-*")), [self.backup])

    def test_bad_arguments_bad_archive_or_wrong_checksum_never_run_candidate(self):
        for args in [(), ("../invalid", *ARGS[1:], digest("new")),
                     (ARGS[0], "1/2", "1", digest("new")), (*ARGS, "invalid"),
                     (*ARGS, digest("other"))]:
            with self.subTest(args=args):
                self.assertNotEqual(self.deploy(args), 0)
                self.assertEqual(self.log, [])
                self.assertEqual(self.api.read_text(), "old")
        self.archive.write_bytes(gzip.compress(b"new")[:-2])
        self.assertNotEqual(self.deploy(), 0)
        self.assertEqual(self.log, [])
        self.assertEqual(self.api.read_text(), "old")
        self.assertFalse(self.candidate.exists())

    def test_contended_lock_leaves_other_run_alone(self):
        import fcntl
        self.candidate.write_text("other")
        with (self.root / ".zhixin-api.deploy.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertNotEqual(self.deploy(), 0)
        self.assertEqual(self.log, [])
        self.assertEqual(self.candidate.read_text(), "other")
        self.assertTrue(self.archive.exists())

    def test_preflight_refusal_or_changed_candidate_keeps_current_process(self):
        for key in ("REJECT", "TAMPER", "WRITABLE"):
            with self.subTest(key=key):
                self.assertNotEqual(self.deploy(**{key: "new"}), 0)
                self.assertEqual(self.log, ["check new"])
                self.assertEqual(self.api.read_text(), "old")
                self.assertFalse(self.backup.exists())
                self.assertFalse(self.candidate.exists())
                self.assertTrue(self.archive.exists())

    def test_bad_existing_backup_is_not_overwritten(self):
        self.backup.write_text("different")
        self.assertNotEqual(self.deploy(), 0)
        self.assertEqual(self.backup.read_text(), "different")
        self.assertEqual(self.api.read_text(), "old")
        self.assertEqual(self.log, ["check new", "probe old"])

    def test_restart_failure_or_unready_rolls_back_only_after_old_check(self):
        inode = None
        for reason in ("FAIL_RESTART", "DOWN", "BAD_STATUS", "REDIRECT", "EMPTY"):
            with self.subTest(reason=reason):
                self.assertNotEqual(self.deploy(**{reason: "new"}), 0)
                self.assertEqual(self.log[:3], ["check new", "probe old", "restart new"])
                self.assertEqual(self.log[-3:], ["check old", "restart old", "probe old"])
                self.assertEqual(self.log.count("probe new"), 0 if reason == "FAIL_RESTART" else 20)
                self.assertEqual(self.api.read_text(), "old")
                self.assertIn("已恢复", self.output)
                self.assertTrue(self.archive.exists())
                self.assertFalse(self.candidate.exists())
                self.assertEqual(self.backup.read_text(), "old")
                if inode is not None:
                    self.assertEqual(self.backup.stat().st_ino, inode)
                inode = self.backup.stat().st_ino

    def test_signal_between_rename_and_restart_is_also_recovered(self):
        self.assertEqual(self.deploy(INTERRUPT="new"), 129, self.output)
        self.assertEqual(self.log, ["check new", "probe old", "check old", "restart old", "probe old"])
        self.assertEqual(self.api.read_text(), "old")

    def test_changed_program_is_not_started_after_rename(self):
        self.assertNotEqual(self.deploy(REPLACED="new"), 0)
        self.assertEqual(self.log, ["check new", "probe old", "check old", "restart old", "probe old"])
        self.assertEqual(self.api.read_text(), "old")

    def test_unhealthy_previous_version_is_not_backed_up_or_restored(self):
        self.assertNotEqual(self.deploy(DOWN="old", FAIL_RESTART="new"), 0)
        self.assertEqual(self.log, ["check new", "probe old", "restart new"])
        self.assertFalse(self.backup.exists())
        self.assertEqual(self.api.read_text(), "new")
        self.assertIn("禁止自动恢复", self.output)

    def test_incompatible_or_altered_old_binary_is_not_restored(self):
        for key in ("REJECT", "TAMPER"):
            with self.subTest(key=key):
                self.assertNotEqual(self.deploy(FAIL_RESTART="new", **{key: "old"}), 0)
                self.assertEqual(self.log, ["check new", "probe old", "restart new", "check old"])
                self.assertIn("check-schema", self.output)
                self.assertEqual(self.api.read_text(), "new")
                self.assertEqual(self.backup.read_text(), "old")
                self.assertFalse(self.candidate.exists())
                # Simulate the operator restoring a healthy program before the next run.
                self.api.unlink()
                self.api.write_text("old")
                self.api.chmod(0o555)

    def test_failed_rollback_is_distinct_from_failed_release(self):
        self.assertNotEqual(self.deploy(DOWN="new", FAIL_RESTART="old"), 0)
        self.assertEqual(self.log[-2:], ["check old", "restart old"])
        self.assertIn("已换回", self.output)
        self.assertNotIn("已恢复", self.output)
        self.assertEqual(self.backup.read_text(), "old")


if __name__ == "__main__":
    unittest.main()
