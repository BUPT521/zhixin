#!/bin/sh
# 仅限管理员在 API 主机上执行，不能由发布账号或工作流调用。
set -eu
test "$(id -u)" = 0
cd "$(dirname "$0")"
test -r /etc/zhixin/check-production-oss.sh
test -r /etc/zhixin/api.env
install -d -o root -g root -m 0755 /usr/local/lib/zhixin
test -x /usr/bin/systemctl
test -x /usr/bin/python3
visudo -cf /etc/sudoers >/dev/null
backup=$(mktemp -d /etc/zhixin/preflight-backup.XXXXXXXX)
echo "原配置备份目录 $backup"
unit=/etc/systemd/system/zhixin-preflight.service
env_check=/usr/local/lib/zhixin/preflight-env.py
rule=/etc/sudoers.d/zhixin-preflight
for path in "$unit" "$env_check" "$rule"; do
    if [ -e "$path" ]; then cp -p "$path" "$backup/"; fi
done
printf '%s\n' 'deploy ALL=(root) NOPASSWD: /usr/bin/systemctl start zhixin-preflight.service' > "$backup/new-rule"
chmod 0440 "$backup/new-rule"
visudo -cf "$backup/new-rule"
install -o root -g root -m 0644 preflight-env.py "$env_check"
install -o root -g root -m 0644 zhixin-preflight.service "$unit"
systemctl daemon-reload
test "$(systemctl show zhixin-preflight.service -p LoadState --value)" = loaded
install -o root -g root -m 0440 "$backup/new-rule" "$rule"
visudo -cf /etc/sudoers >/dev/null
sudo -l -U deploy
