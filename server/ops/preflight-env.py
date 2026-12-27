"""在服务的受限环境中核对生产依赖。错误只写入服务日志，配置值不传给发布账号。"""
import os
import shutil
import subprocess
import sys
import tempfile


def check():
    if os.environ.get("ZHIXIN_APPLY_SCHEMA", "0").lower() not in ("0", "false"):
        sys.exit("部署前须关闭空库初始化")
    attachment = int(os.environ.get("ZHIXIN_MAX_ATTACHMENT_BYTES", 536870912))
    backup = int(os.environ.get("ZHIXIN_MAX_BACKUP_BYTES", 1073741824))
    largest = max(attachment, backup)
    budget = int(os.environ.get("ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES", largest * 4))
    account = int(os.environ.get("ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES", 2147483648))
    if min(attachment, backup) <= 0 or budget < largest or account < attachment:
        sys.exit("附件、备份、上传预算或账号上限不匹配")
    if attachment < 536870912 or backup < 1073741824:
        print("警告：附件或备份上限低于默认值", file=sys.stderr)
    if os.environ.get("ZHIXIN_PDF_PARSER_TIMEOUT") != "10m":
        print("请核对 PDF 解析时限，生产建议 10m", file=sys.stderr)
    # 两个解析任务各保留原件和拆分结果，再预留 1 GiB。
    target = os.environ.get("TMPDIR") or "/tmp"
    with tempfile.TemporaryFile(dir=target):
        if shutil.disk_usage(target).free < budget + 2 * (536870912 + 671088640) + 1073741824:
            sys.exit("临时目录剩余空间不足")
    fs = subprocess.check_output(["findmnt", "-n", "-o", "FSTYPE", "-T", target], text=True)
    if fs.strip() in ("tmpfs", "ramfs"):
        print("警告：临时目录使用内存盘", file=sys.stderr)
    subprocess.run([
        os.environ.get("ZHIXIN_PDF_PYTHON") or "python3", "-I", "-c",
        "import pypdfium2, PIL.Image; pypdfium2.PdfDocument.new().close()",
    ], check=True, timeout=12)


if __name__ == "__main__":
    check()
