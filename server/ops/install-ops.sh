#!/bin/sh
# 以 root 安装离站备份的运维脚本与 systemd 单元，见运维手册 §4.3。
#
# 管理员从独立审核的 root 私有目录直接运行，禁止授权部署身份调用。
# 做四件事：先校验源文件齐全且语法通过；把脚本装到 /opt/zhixin/ops（root:root 700）；
# 把单元装成既有的 zhixin-backup.service 与 zhixin-backup.timer（644），沿用旧单元名
# 让日志与手册里的 systemctl 命令不用改；daemon-reload 之后
# enable --now zhixin-backup.timer。备份口令 /etc/zhixin/backup.key 不在这里创建。
set -eu
umask 077

die() {
  echo "install-ops: $*" >&2
  exit 1
}

[ "$(id -u)" = "0" ] || die "must run as root"
command -v systemctl >/dev/null 2>&1 || die "systemctl not found; this installer targets systemd hosts"

[ "$#" = 0 ] || die "source directory arguments are not allowed"
[ -z "${SUDO_USER:-}" ] || [ "$SUDO_USER" = root ] || die "run in an administrator root session"
src=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
trusted_path() {
  test ! -L "$1" && test "$(stat -c %u "$1")" = 0 && test "$((0$(stat -c %a "$1") & 022))" = 0
}
for dir in "$src" /opt/zhixin /etc/systemd/system; do
  while [ "$dir" != / ]; do
    trusted_path "$dir" || die "unsafe ownership or mode: $dir"
    dir=$(dirname -- "$dir")
  done
done

ops=/opt/zhixin/ops
backup=/opt/zhixin/backup
units=/etc/systemd/system

scripts="backup-db.sh restore-filter.sh verify-backup.sh migrate-legacy-backup.sh install-ops.sh"
data="backup_crypt.py"
service='backup-db.service'
timer='backup-db.timer'

# 1. 校验源文件：八个文件齐全、shell 语法通过、Python 能解析、单元内容对得上名字。
for f in $scripts $data $service $timer; do
  trusted_path "$src/$f" || die "untrusted $f"
  [ -f "$src/$f" ] || die "missing $src/$f"
done
for f in $scripts; do
  sh -n "$src/$f" || die "$src/$f failed sh -n"
done
python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$src/$data" \
  || die "$src/$data is not valid Python"
grep -q '^ExecStart=/opt/zhixin/ops/backup-db.sh$' "$src/$service" \
  || die "$src/$service does not run /opt/zhixin/ops/backup-db.sh"
grep -q '^OnCalendar=' "$src/$timer" || die "$src/$timer has no OnCalendar"
grep -q '^Persistent=true$' "$src/$timer" || die "$src/$timer must be persistent"
grep -q '^Unit=zhixin-backup.service$' "$src/$timer" || die "$src/$timer must trigger zhixin-backup.service"

# 2. 安装脚本与数据文件：目录 700，文件 700，属主 root:root。先写同目录临时文件再
#    原子替换，因为工作流会用这个脚本覆盖安装它自己，直接写目标可能让正在执行的
#    脚本读到半新半旧的内容。
[ ! -L "$ops" ] && [ ! -L "$backup" ] || die "symlink destination"
install -d -m 700 -o root -g root "$ops"
install -d -m 700 -o root -g root "$backup"
install_tmp=
cleanup() {
  [ -n "$install_tmp" ] && rm -f "$install_tmp"
  return 0
}
trap cleanup EXIT
trap 'cleanup; exit 1' HUP INT TERM
install_atomic() {
  name=$1
  target=$2
  mode=$3
  install_tmp="$target.tmp.$$"
  install -o root -g root -m "$mode" "$src/$name" "$install_tmp" \
    || die "failed to install $name to $target"
  mv -f "$install_tmp" "$target"
  install_tmp=
}
for f in $scripts $data; do
  install_atomic "$f" "$ops/$f" 700
done

# 3. 安装单元：仓库里的文件名是 backup-db.*，装进系统时沿用既有的 zhixin-backup.*，
#    手工排障命令因此不用改；单元里的 Unit= 与 ExecStart 也按这个名字写。
install_atomic "$service" "$units/zhixin-backup.service" 644
install_atomic "$timer" "$units/zhixin-backup.timer" 644

# 4. 重载并启用。Persistent=true 在首次启用时会立刻补跑一次；把时间戳文件先建好，
#    让管理员核对配置后手动启动首次备份，避免两轮同时抢锁。
install -d -m 755 /var/lib/systemd/timers
touch /var/lib/systemd/timers/stamp-zhixin-backup.timer
systemctl daemon-reload
systemctl enable --now zhixin-backup.timer

systemctl --no-pager --lines=0 status zhixin-backup.timer || true
echo "installed ops files in $ops (0700), units zhixin-backup.{service,timer}"
echo "run one backup with: systemctl start zhixin-backup.service"
echo "then verify: /opt/zhixin/ops/verify-backup.sh --latest"
