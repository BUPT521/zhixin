#!/usr/bin/env bash
# 由部署账号通过 bash -s -- 接收提交、运行编号、重跑次数和未压缩程序的 SHA-256。
# 仅在完整读到脚本末尾时启动换版，避免 SSH 输入中断后只执行前半段。
set -euo pipefail
umask 077

fail() {
    printf '::error::%s\n' "$*" >&2
    exit 1
}

# 上传文件、候选和备份均在同一目录。只核对普通文件，不跟随符号链接。
verified() {
    [[ -f $1 && ! -L $1 && -s $1 ]] &&
        [[ $(stat -c %a -- "$1") == 555 ]] &&
        sha256sum --check --status <<< "$2  $1"
}

preflight() {
    verified "$candidate" "$1" &&
        sudo /usr/bin/systemctl start zhixin-preflight.service &&
        verified "$candidate" "$1"
}

ready() {
    local code
    : > "$work/ready.json" || return 1
    code=$(curl -qfsS --noproxy '*' --max-time 2 -o "$work/ready.json" \
        -w '%{http_code}' http://127.0.0.1:8080/readyz 2>/dev/null) &&
        [[ $code == 200 ]] &&
        python3 -I -c 'import json,sys; sys.exit(json.load(sys.stdin)["status"] != "ready")' \
            < "$work/ready.json" 2>/dev/null
}

restart_ready() {
    local i
    verified "$api" "$1" || return 1
    sudo /usr/bin/systemctl restart zhixin-api || return 1
    for ((i = 0; i < 20; i++)); do
        if ready; then return 0; fi
        if (( i < 19 )); then sleep 1 || return 1; fi
    done
    return 1
}

# 退出处理也用于收到信号的情况。失败的恢复不能再次触发换版或覆盖原备份。
recover() {
    if [[ -z $backup ]]; then
        printf '::error::换版前未确认旧版健康，禁止自动恢复，请管理员检查 zhixin-api 日志。\n' >&2
    elif ! verified "$backup" "$old_sha" ||
         ! cp -- "$backup" "$work/restore" ||
         ! chmod 0555 "$work/restore" ||
         ! mv -fT -- "$work/restore" "$candidate"; then
        printf '::error::无法核对或复制旧版 %s，禁止自动恢复。\n' "$backup" >&2
    elif ! preflight "$old_sha"; then
        printf '::error::旧版 %s 未通过只读预检或不支持 check-schema，禁止自动恢复，请核对 zhixin-preflight.service 日志。\n' "$backup" >&2
    elif ! mv -fT -- "$candidate" "$api"; then
        printf '::error::旧版 %s 未能原子换回，请管理员核对当前文件。\n' "$backup" >&2
    elif ! restart_ready "$old_sha"; then
        printf '::error::已换回 %s，但文件核对、重启或 /readyz 失败，请管理员检查 zhixin-api 日志。\n' "$backup" >&2
    else
        printf '::warning::已恢复 %s 并通过 /readyz，本次发布失败。\n' "$backup" >&2
    fi
}

finish() {
    local rc=$?
    trap - EXIT
    trap '' HUP INT TERM PIPE
    set +e
    if (( rc != 0 )); then
        # 重命名成功到下一条命令之间也可能收到信号。候选仍在时尚未切换。
        if (( switching )) && [[ ! -e $candidate ]]; then
            recover
        fi
        printf '::error::发布未完成，阶段为%s，上传件 %s，预期 SHA-256 %s。\n' "$phase" "$archive" "$expected" >&2
    else
        rm -f -- "$archive"
    fi
    rm -f -- "$candidate" "$work/new" "$work/previous" "$work/restore" "$work/ready.json"
    rmdir -- "$work"
    exit "$rc"
}

deploy() {
    if [[ $# != 4 || ! $1 =~ ^[0-9a-f]{12}$ || ! $2 =~ ^[1-9][0-9]*$ ||
          ! $3 =~ ^[1-9][0-9]*$ || ! $4 =~ ^[0-9a-f]{64}$ ]]; then
        fail '发布参数无效，请核对提交、运行编号、重跑次数和 SHA-256。'
    fi
    cd /opt/zhixin/bin
    api=zhixin-api
    archive=$api.new-$1-$2-$3.gz
    expected=$4
    candidate=$api.candidate
    backup=
    switching=0
    phase=检查上传件
    exec 9>>.zhixin-api.deploy.lock
    flock -n 9 || fail '已有发布正在进行，未改动候选和当前程序。'
    work=$(mktemp -d ./.zhixin-deploy.XXXXXXXX)
    trap finish EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 141' PIPE

    [[ -f $archive && ! -L $archive ]] || fail '未找到有效上传件。'
    gzip -dc -- "$archive" > "$work/new" || fail '上传件解压失败。'
    chmod 0555 "$work/new"
    verified "$work/new" "$expected" || fail '上传件解压后的 SHA-256 或权限不符。'
    mv -fT -- "$work/new" "$candidate"
    phase=新版预检
    preflight "$expected" || fail '新版只读预检或摘要核对失败，未换版，请核对 zhixin-preflight.service 日志。'

    phase=保留健康旧版
    if [[ -f $api && ! -L $api && -x $api ]] && ready; then
        old_sha=$(sha256sum -- "$api")
        old_sha=${old_sha%% *}
        if [[ $old_sha == "$expected" ]]; then
            printf '相同版本已通过 /readyz，无需重启。\n'
            return 0
        fi
        backup=$api.prev-$old_sha
        # 先完成独立副本，再用不覆盖现有目标的链接发布。重跑只核对，不改写。
        if [[ ! -e $backup && ! -L $backup ]]; then
            cp -- "$api" "$work/previous"
            chmod 0555 "$work/previous"
            verified "$work/previous" "$old_sha" || fail '旧版备份摘要不符，未换版。'
            ln -T -- "$work/previous" "$backup"
        fi
        [[ ! $backup -ef $api ]] && verified "$backup" "$old_sha" ||
            fail '已有备份无法独立核对，未覆盖备份，未换版。'
        printf '已核对健康旧版备份 %s。\n' "$backup"
    else
        printf '::warning::当前程序缺失或未通过 /readyz，本次不备份、不自动恢复。\n' >&2
    fi

    phase=原子换版
    verified "$candidate" "$expected" || fail '候选在预检后发生变化，未换版。'
    switching=1
    mv -fT -- "$candidate" "$api"
    phase=新版启动
    restart_ready "$expected" || fail '新版文件核对、重启或 /readyz 失败。'
    switching=0
    printf '已部署 %s，SHA-256 %s，本机 /readyz 正常。\n' "$1" "$expected"
}

deploy "$@"
