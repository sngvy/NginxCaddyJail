#!/bin/bash
# Тихий запуск неинтерактивной операции. INSTALL_VERBOSE=1 — полный вывод.
# Рабочая команда остаётся на переднем плане; отдельный процесс только рисует спиннер.
run_with_progress() (
    trap - EXIT ERR
    progress_label=$1; shift
    progress_start=$SECONDS
    progress_log=''
    progress_pid=''
    progress_finish() {
        progress_rc=$?
        trap - EXIT INT TERM HUP
        if [[ -n $progress_pid ]]; then
            kill "$progress_pid" 2>/dev/null || :
            wait "$progress_pid" 2>/dev/null || :
            printf '\r\033[K'
        fi
        if ((progress_rc == 0)); then
            printf '[OK] %s (%s с)\n' "$progress_label" "$((SECONDS-progress_start))"
        else
            printf '[ERROR] %s (код %s)\n' "$progress_label" "$progress_rc" >&2
            [[ -z $progress_log ]] || cat -- "$progress_log" >&2 || :
        fi
        [[ -z $progress_log ]] || rm -f -- "$progress_log" || :
        exit "$progress_rc"
    }
    trap progress_finish EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    if [[ ${INSTALL_VERBOSE:-0} == 1 || ${SNOWY_INSTALL_VERBOSE:-0} == 1 ]] || ! progress_log=$(mktemp "${TMPDIR:-/tmp}/installer-progress.XXXXXXXX"); then
        printf '[INFO] %s...\n' "$progress_label"
        "$@" || exit "$?"
        exit 0
    fi
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
        progress_parent=$BASHPID
        (
            trap - EXIT ERR
            trap 'exit 0' INT TERM HUP
            frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
            i=0
            while kill -0 "$progress_parent" 2>/dev/null; do
                elapsed=$((SECONDS-progress_start))
                printf '\r\033[K\033[0;36m%s\033[0m %s [%02d:%02d]' "${frames[i]}" "$progress_label" "$((elapsed/60))" "$((elapsed%60))"
                i=$(((i+1)%${#frames[@]}))
                sleep 0.12
            done
        ) &
        progress_pid=$!
    else
        printf '[INFO] %s...\n' "$progress_label"
    fi
    "$@" > "$progress_log" 2>&1 || exit "$?"
    exit 0
)

# Главное меню: только при интерактивном запуске без аргументов.
if [[ $# == 0 && -t 0 ]]; then
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
        printf '\033[1;36m%s\n%s\033[0m\n%s\n\033[1;36m%s\033[0m\n\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'NginxCaddyJail' 'Защита Nginx и Caddy через Fail2Ban' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
    else
        printf '%s\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'NginxCaddyJail' 'Защита Nginx и Caddy через Fail2Ban' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' ''
    fi
    printf '%s\n' '  1. Установить / обновить' '  2. Удалить' '  0. Выход'
    read -r -p 'Выберите действие [0–2]: ' _ui_action || exit 1
    case "$_ui_action" in 1) ;; 2) set -- --uninstall ;; 0) exit 0 ;; *) printf '[ERROR] Неверный выбор.\n' >&2; exit 2 ;; esac
    unset _ui_action
fi
# NginxCaddyJail: Fail2Ban + ipset + RAW. Ubuntu 22.04 / Debian 12.
set -Eeuo pipefail
export LC_ALL=C PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077
BOLD='\033[1m'; CYAN='\033[1;36m'; GREEN='\033[1;32m'; YELLOW='\033[1;33m'; RED='\033[1;31m'; NC='\033[0m'
if [[ ! -t 1 || ${TERM:-dumb} == dumb || -n ${NO_COLOR+x} ]]; then
    BOLD=''; CYAN=''; GREEN=''; YELLOW=''; RED=''; NC=''
fi
info(){ printf '%b %s\n' "${CYAN}[INFO]${NC}" "$*"; }; ok(){ printf '%b %s\n' "${GREEN}[OK]${NC}" "$*"; }; warn(){ printf '%b %s\n' "${YELLOW}[WARN]${NC}" "$*" >&2; }; die(){ printf '%b %s\n' "${RED}[ERROR]${NC}" "$*" >&2; exit 1; }
yes(){ local a; read -r -p "$1 [y/N]: " a && [[ $a =~ ^[Yy]$ ]]; }
[[ $EUID == 0 ]] || die 'Запустите от имени root.'
[[ -d /run/systemd/system ]] || die 'Требуется systemd.'
exec 8>/run/lock/nginxcaddyjail-install.lock; flock -n 8 || die 'Установщик уже работает.'
D=/etc/nginxcaddyjail; H=/usr/local/sbin/nginxcaddyjail-ctl; F=/etc/fail2ban; U=/etc/systemd/system
J=$F/jail.d/custom-rate-limit.conf; A=$F/action.d/nginxcaddyjail.conf; N=$F/filter.d/nginxcaddyjail-nginx.conf; C=$F/filter.d/nginxcaddyjail-caddy.conf; NS=$F/filter.d/nginxcaddyjail-nginx-exploit.conf; CS=$F/filter.d/nginxcaddyjail-caddy-exploit.conf
SETUNIT=nginxcaddyjail-sets.service; RULEUNIT=nginxcaddyjail-rules.service; TIMER=nginxcaddyjail-rules.timer
DROPIN=$U/fail2ban.service.d/90-nginxcaddyjail.conf
# Служебный маркер принадлежности не переводим: он используется для проверки ранее установленных файлов.
MARK='# Managed by NginxCaddyJail v2'; CHAIN=NCJ-WEB-GUARD
trusted_dir(){ local m; [[ -d $1 && ! -L $1 && $(stat -c %u "$1") == 0 ]] && m=$(stat -c %a "$1") && (( (8#$m & 0022)==0 )); }
safe_file(){ local m; [[ ! -L $1 ]] || return 1; [[ -e $1 ]] || return 0; [[ -f $1 && $(stat -c %u "$1") == 0 && $(stat -c %h "$1") == 1 ]] && m=$(stat -c %a "$1") && (( (8#$m & 0022)==0 )); }
ensure_dir(){ [[ ! -L $1 ]] || die "Ссылка: $1"; [[ -e $1 ]] || mkdir -m 755 -- "$1"; trusted_dir "$1" || die "Небезопасный каталог: $1"; }
atomic(){ local t; safe_file "$2" && trusted_dir "$(dirname "$2")" || return 1; t=$(mktemp "$2.tmp.XXXXXXXX") || return 1; if ! install -m "$3" -- "$1" "$t" || ! mv -fT -- "$t" "$2"; then rm -f -- "$t"; return 1; fi; }


uninstall_ncj() (
    local p u f j a i n rc=0 backup work fragment dropins
    for p in /run/nginxcaddyjail "$D" /var/backups/nginxcaddyjail; do
        [[ ! -e $p && ! -L $p ]] || { trusted_dir "$p" && awk -v p="$p" '$5==p || index($5,p "/")==1 {found=1} END{exit found?1:0}' /proc/self/mountinfo; } || die "Небезопасный каталог или точка монтирования $p"
    done
    local -a managed=("$D/config" "$H" "$J" "$A" "$N" "$C" "$NS" "$CS" "$U/$SETUNIT" "$U/$RULEUNIT" "$U/$TIMER" "$DROPIN")
    local -a units=("$TIMER" "$RULEUNIT" "$SETUNIT") changed=() destroyed=() setnames=()
    local -A enabled=() active=()
    for p in /etc /usr/local/sbin /etc/systemd/system /var/backups; do trusted_dir "$p" || die "Небезопасный каталог $p"; done
    if [[ ! -e $D/config && ! -e $H ]]; then
        local found=0
        for p in "${managed[@]}"; do [[ ! -e $p && ! -L $p ]] || found=1; done
        if ((found==0)); then
            # Без helper нельзя безопасно снимать остаточные правила: не объявляем успех вслепую.
            local listing sets config_path unit_state
            for config_path in /etc/iptables/rules.v4 /etc/iptables/rules.v6 /etc/iptables/ipsets /etc/ufw/before.rules /etc/ufw/before6.rules /etc/ufw/user.rules /etc/ufw/user6.rules /etc/ufw/after.rules /etc/ufw/after6.rules; do
                safe_file "$config_path" || die "Небезопасный файл $config_path"
                if [[ -f $config_path ]] && grep -Eq 'NCJ-WEB-GUARD|nginxcaddyjail_' "$config_path"; then die "Остались сохранённые ссылки в $config_path"; fi
            done
            for config_path in iptables-save ip6tables-save; do
                listing=$("$config_path") || die "Не удалось проверить $config_path"
                if grep -Eq 'NCJ-WEB-GUARD|nginxcaddyjail_' <<< "$listing"; then die 'Остались правила; требуется восстановление штатного helper.'; fi
            done
            sets=$(ipset list -n) || die 'Не удалось проверить ipset.'
            if grep -Eq '^(nginxcaddyjail_)' <<< "$sets"; then die 'Остались наборы; требуется проверка принадлежности.'; fi
            for u in "${units[@]}"; do
                unit_state=$(systemctl show -p LoadState --value "$u" 2>/dev/null || :)
                if [[ $unit_state != not-found ]] && { systemctl is-active --quiet "$u" || systemctl is-enabled --quiet "$u"; }; then die "Осталась служба $u"; fi
            done
            yes 'Удалить оставшиеся собственные каталоги и копии' || return 0
            for p in /run/nginxcaddyjail "$D" /var/backups/nginxcaddyjail; do [[ ! -e $p && ! -L $p ]] || { trusted_dir "$p" && ! mountpoint -q "$p" && rm -rf --one-file-system -- "$p"; } || die "Не удалён $p"; done
            ok 'Собственные файлы отсутствуют; остаточные каталоги очищены.'; return 0
        fi
    fi
    [[ -f $D/config && -f $H ]] || die 'Неполная установка: сначала восстановите собственный helper и конфигурацию.'
    for p in "${managed[@]}"; do
        safe_file "$p" || die "Небезопасный файл $p"
        [[ ! -e $p ]] || { trusted_dir "$(dirname "$p")" && grep -Fxq "$MARK" "$p"; } || die "Посторонний файл $p"
    done
    for u in "${units[@]}"; do
        fragment=$(systemctl show -p FragmentPath --value "$u" 2>/dev/null || :)
        dropins=$(systemctl show -p DropInPaths --value "$u" 2>/dev/null || :)
        [[ -z $dropins && ( -z $fragment || $fragment == "$U/$u" ) ]] || die "Посторонняя конфигурация $u"
        enabled[$u]=0; active[$u]=0
        systemctl is-enabled --quiet "$u" && enabled[$u]=1 || :
        systemctl is-active --quiet "$u" && active[$u]=1 || :
    done
    command -v fail2ban-client >/dev/null || die 'Не найден fail2ban-client.'
    local f2b=0
    if systemctl is-active --quiet fail2ban.service; then
        fail2ban-client ping >/dev/null || die 'Fail2Ban не отвечает.'
        f2b=1
    fi
    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
    # Формируем план только для известных правил собственной цепочки.
    cat > "$work/plan.py" <<'NCJ_UNINSTALL_PY'
import re, shlex, sys
from pathlib import Path
C='NCJ-WEB-GUARD'
M='nginxcaddyjail-v2'
sets={f'nginxcaddyjail_{k}_v{v}' for k in ('nginx','caddy','nginx_exploit','caddy_exploit','nginx_slow','caddy_slow') for v in (4,6)}
def owned(v,table,a):
    if table!='raw' or len(a)<3 or a[0]!='-A': return False
    if a==['-A','PREROUTING','-m','comment','--comment',M,'-j',C]: return True
    if a[1]!=C: return False
    r=a[2:]
    if r == ['-m','comment','--comment',M,'-j','RETURN']: return True
    allowed=[s for s in sets if s.endswith(f'_v{v}')]
    for s in allowed:
        tail=['-m','set','--match-set',s,'src','-j','DROP']
        if r==tail: return True
        if len(r)==len(tail)+6 and r[:2] in (['-p','tcp'],['-p','udp']) and r[2:5]==['-m','multiport','--dports'] and re.fullmatch(r'[0-9]+(?:,[0-9]+)*',r[5]) and r[6:]==tail: return True
    return False
def clean(text,v):
    out=[]; table=None; chain=False; marker=False
    for line in text.splitlines(keepends=True):
        t=line.strip()
        if t.startswith('*'): table=t[1:]
        if t.startswith(':'+C+' '):
            if table!='raw' or not re.fullmatch(r':NCJ-WEB-GUARD - \[\d+:\d+\]',t): raise ValueError('Неизвестная декларация '+t)
            chain=True; continue
        if t.startswith('-A '):
            a=shlex.split(t)
            if set(a)&(sets|{C,M}):
                if not owned(v,table,a): raise ValueError('Стороннее правило '+t)
                if a==['-A',C,'-m','comment','--comment',M,'-j','RETURN']: marker=True
                continue
        elif t and not t.startswith('#') and set(t.split())&(sets|{C,M}):
            raise ValueError('Сторонняя ссылка '+t)
        out.append(line)
        if t=='COMMIT': table=None
    if chain!=marker: raise ValueError('Не подтверждена принадлежность цепочки')
    return ''.join(out)
v=int(sys.argv[1]); f=Path(sys.argv[2]); data=f.read_text()
new=clean(data,v)
if len(sys.argv)>3: Path(sys.argv[3]).write_text(new)
elif new!=data: raise ValueError(f'Сторонняя сохранённая ссылка: {f}')
NCJ_UNINSTALL_PY
    # Проверяем живые таблицы и сохранённые конфигурации, не меняя общий firewall.
    local v cmd restore path out
    for v in 4 6; do
        cmd=iptables-save; restore=iptables-restore; [[ $v == 4 ]] || { cmd=ip6tables-save; restore=ip6tables-restore; }
        "$cmd" > "$work/live.$v" && python3 "$work/plan.py" "$v" "$work/live.$v" "$work/live.clean.$v" || die "Неоднозначные правила IPv$v"
        path="/etc/iptables/rules.v$v"
        if [[ -e $path || -L $path ]]; then
            safe_file "$path" && python3 "$work/plan.py" "$v" "$path" "$work/persist.$v" || die "Неоднозначный persistent IPv$v"
            if ! cmp -s "$path" "$work/persist.$v"; then "$restore" -w 10 --test < "$work/persist.$v" || die "Ошибка проверки persistent IPv$v"; fi
        fi
        for path in /etc/ufw/before$([[ $v == 6 ]] && echo 6 || :).rules /etc/ufw/user$([[ $v == 6 ]] && echo 6 || :).rules /etc/ufw/after$([[ $v == 6 ]] && echo 6 || :).rules; do
            safe_file "$path" || die "Небезопасный путь $path"
            [[ ! -f $path ]] || python3 "$work/plan.py" "$v" "$path" || die "Ссылка в $path"
        done
    done
    for p in /etc/iptables/ipsets; do
        safe_file "$p" || die "Небезопасный путь $p"
        if [[ -f $p ]] && grep -Eq '(^|[[:space:]])(nginxcaddyjail_[a-z0-9_]+)([[:space:]]|$)' "$p"; then die "Сторонняя сохранённая ссылка $p"; fi
    done
    # Не отключаем jail, если тот же action используется другой конфигурацией.
    for p in "$F"/jail.conf "$F"/jail.local "$F"/jail.d/*.conf "$F"/jail.d/*.local; do
        [[ -f $p && $p != "$J" ]] || continue
        if grep -Eq '^[[:space:]]*[^#;].*(nginxcaddyjail|\[(nginx|caddy)-(any-request|exploit-scan|slow-scan)\])' "$p"; then die "Сторонняя конфигурация $p"; fi
    done
    info 'Удаляются собственные jail, RAW-правила, ipset, службы, конфигурация, состояние и все копии. Общий Fail2Ban и bad_ips сохраняются.'
    yes 'Подтвердите удаление' || { info 'Удаление отменено.'; return 0; }
    ensure_dir /var/backups/nginxcaddyjail; chmod 700 /var/backups/nginxcaddyjail
    backup=$(mktemp -d /var/backups/nginxcaddyjail/uninstall.XXXXXXXX)
    for i in "${!managed[@]}"; do p=${managed[i]}; [[ ! -f $p ]] || cp -a -- "$p" "$backup/file.$i"; done
    for v in 4 6; do
        cp "$work/live.$v" "$backup/live.$v"
        p=/etc/iptables/rules.v$v
        [[ ! -f $p ]] || cp -a -- "$p" "$backup/persist.$v"
    done
    ipset list -n > "$work/sets"
    for n in nginxcaddyjail_nginx_v4 nginxcaddyjail_nginx_v6 nginxcaddyjail_caddy_v4 nginxcaddyjail_caddy_v6 nginxcaddyjail_nginx_exploit_v4 nginxcaddyjail_nginx_exploit_v6 nginxcaddyjail_caddy_exploit_v4 nginxcaddyjail_caddy_exploit_v6 nginxcaddyjail_nginx_slow_v4 nginxcaddyjail_nginx_slow_v6 nginxcaddyjail_caddy_slow_v4 nginxcaddyjail_caddy_slow_v6; do
        if grep -Fxq "$n" "$work/sets"; then ipset save "$n" > "$backup/$n.save"; setnames+=("$n"); fi
    done
    ncj_uninstall_rollback(){
        local rc=$? p i u n v
        trap - EXIT INT TERM
        set +e
        if ((rc)); then
            warn "Удаление не завершено. Восстанавливаю конфигурацию из $backup"
            for n in "${setnames[@]}"; do ipset restore -exist < "$backup/$n.save" || warn "Не восстановлен $n"; done
            for i in "${!managed[@]}"; do p=${managed[i]}; [[ ! -f $backup/file.$i ]] || atomic "$backup/file.$i" "$p" "$(stat -c %a "$backup/file.$i")" || warn "Не восстановлен $p"; done
            for v in 4 6; do
                p=/etc/iptables/rules.v$v
                if [[ -f $backup/persist.$v && -f $work/persist.$v ]] && cmp -s "$p" "$work/persist.$v"; then atomic "$backup/persist.$v" "$p" "$(stat -c %a "$backup/persist.$v")" || warn "Не восстановлен $p"; fi
            done
            systemctl daemon-reload || :
            "$H" ensure || warn 'Не восстановлены собственные RAW-правила'
            if ((f2b)); then fail2ban-client reload || warn 'Не восстановлен Fail2Ban'; fi
            for u in "${units[@]}"; do
                ((enabled[$u]==0)) || systemctl enable "$u" || :
                ((active[$u]==0)) || systemctl start --no-block "$u" || :
            done
        fi
        rm -rf -- "$work"
        exit "$rc"
    }
    trap ncj_uninstall_rollback EXIT; trap 'exit 130' INT; trap 'exit 143' TERM
    for u in "${units[@]}"; do [[ ! -f $U/$u ]] || { systemctl stop "$u" && systemctl disable "$u"; } || die "Не отключён $u"; done
    # Сначала удаляем конфигурацию jail, пока action/helper доступны.
    rm -f -- "$J"
    fail2ban-client -t || die 'Конфигурация Fail2Ban не прошла проверку.'
    if ((f2b)); then
        fail2ban-client reload || die 'Не удалось перечитать Fail2Ban.'
        fail2ban-client ping >/dev/null || die 'Fail2Ban не отвечает.'
        for j in nginx-any-request caddy-any-request nginx-exploit-scan caddy-exploit-scan nginx-slow-scan caddy-slow-scan; do if fail2ban-client status "$j" >/dev/null 2>&1; then die "Jail $j остался активным"; fi; done
    fi
    for v in 4 6; do
        p=/etc/iptables/rules.v$v
        if [[ -f $work/persist.$v ]]; then
            cmp -s "$p" "$backup/persist.$v" || die "Изменился $p"
            if ! cmp -s "$p" "$work/persist.$v"; then atomic "$work/persist.$v" "$p" "$(stat -c %a "$p")" || die "Не изменён $p"; fi
        fi
        cmd=iptables-save; [[ $v == 4 ]] || cmd=ip6tables-save
        "$cmd" > "$work/check.$v" && python3 "$work/plan.py" "$v" "$work/check.$v" "$work/check.clean.$v" || die "Неоднозначные правила IPv$v"
    done
    "$H" detach || die 'Не удалены собственные RAW-правила.'
    # После detach проверяем живой ruleset, прежде чем уничтожить наборы.
    for v in 4 6; do cmd=iptables-save; [[ $v == 4 ]] || cmd=ip6tables-save; "$cmd" > "$work/detached.$v" && python3 "$work/plan.py" "$v" "$work/detached.$v" || die "Остались правила IPv$v"; done
    for n in "${setnames[@]}"; do ipset list -t "$n" | grep -Eq '^References:[[:space:]]*0[[:space:]]*$' || die "Сторонняя ссылка $n"; done
    for n in "${setnames[@]}"; do ipset destroy "$n" || die "Не удалён $n"; done
    for p in "${managed[@]}"; do safe_file "$p" && rm -f -- "$p" || die "Не удалён $p"; done
    systemctl daemon-reload && fail2ban-client -t || die 'Итоговая проверка конфигурации не пройдена.'
    for u in "${units[@]}"; do if systemctl is-active --quiet "$u" || systemctl is-enabled --quiet "$u"; then die "Осталась служба $u"; fi; done
    for v in 4 6; do cmd=iptables-save; [[ $v == 4 ]] || cmd=ip6tables-save; "$cmd" > "$work/final.$v" && python3 "$work/plan.py" "$v" "$work/final.$v" || die "Остались правила IPv$v"; done
    # Фиксируем успешное удаление до очистки снимков.
    trap 'rm -rf -- "$work"' EXIT
    for p in /run/nginxcaddyjail "$D" /var/backups/nginxcaddyjail; do
        [[ ! -e $p && ! -L $p ]] || { trusted_dir "$p" && ! mountpoint -q "$p" && rm -rf --one-file-system -- "$p"; } || die "Не удалось удалить $p"
    done
    rmdir "$U/fail2ban.service.d" 2>/dev/null || :
    ok 'NginxCaddyJail и собственные данные удалены.'
)
if [[ ${1:-} == --uninstall ]]; then [[ $# == 1 ]] || die 'Лишние аргументы.'; uninstall_ncj; exit $?; fi
[[ $# == 0 ]] || die 'Использование: NginxCaddyJail.sh [--uninstall]'

for p in /etc /usr/local/sbin /etc/systemd/system /var/backups; do trusted_dir "$p" || die "Небезопасный каталог: $p"; done
ensure_dir "$D"; ensure_dir /var/backups/nginxcaddyjail; chmod 700 /var/backups/nginxcaddyjail
B=$(mktemp -d /var/backups/nginxcaddyjail/install.XXXXXXXX); T=$(mktemp -d); committed=0; changed=0; live_changed=0; old_active=0; old_timer=0; old_timer_enabled=0; old_f2b_enabled=0; old_rules=0
# Однократный вывод общего набора из эксплуатации после перехода обоих потребителей.
retire_bad_ips(){ (
    local d=$1 p i=0 f mode listing table n live4 live6
    local -a changed=() prepared=() originals=()
    mkdir -m 700 -- "$d" || return 1
    safe_file /run/lock/bad-ips-migration.lock || return 1
    exec 6>/run/lock/bad-ips-migration.lock
    flock -w 60 6 || return 1
    # Если второй старый установщик ещё работает с общим набором, не отключаем его защиту.
    p=/usr/local/bin/update-blocklist.sh
    if [[ -f $p ]] && grep -q 'bad_ips' "$p" && ! grep -Fxq 'SET4=ipsum_v4' "$p"; then
        warn 'bad_ips пока используется старым IPSUM. Обновите IPSUMInstaller для завершения миграции.'
        return 0
    fi
    for p in /etc/fail2ban/jail.conf /etc/fail2ban/jail.local /etc/fail2ban/jail.d/*.conf /etc/fail2ban/jail.d/*.local; do
        [[ -f $p ]] || continue
        if awk '$0 !~ /^[[:space:]]*([#;]|$)/ && /(^|[^[:alnum:]_])bad_ips([^[:alnum:]_]|$)/ {found=1} END{exit !found}' "$p"; then
            warn 'bad_ips пока указан в конфигурации Fail2Ban. Обновите NginxCaddyJail для завершения миграции.'
            return 0
        fi
    done
    # Разрешены только два точных правила прежних установщиков и записи самого ipset.
    clean_bad_ips(){ awk -v kind="$1" -v ver="$2" '
        /^\*/ {t=substr($0,2)}
        /^[[:space:]]*#/ {print;next}
        {
            ref=0
            for(i=1;i<=NF;i++){x=$i;gsub(/"/,"",x);if(x=="bad_ips")ref=1}
            if(ref){
                if(kind=="sets" && ($1=="create"||$1=="add") && $2=="bad_ips")next
                if(kind=="rules" && ver==4 && ((t=="raw"&&$0=="-A PREROUTING -m set --match-set bad_ips src -j DROP")||(t=="filter"&&$0=="-A ufw-before-input -m set --match-set bad_ips src -j DROP")))next
                print "Неизвестная ссылка на bad_ips: "$0 > "/dev/stderr";exit 1
            }
            print;if($0=="COMMIT")t=""
        }' "$3" > "$4"; }
    live4=$d/live.v4; live6=$d/live.v6
    iptables-save > "$live4" && ip6tables-save > "$live6" || return 1
    clean_bad_ips rules 4 "$live4" "$d/live.clean.v4" && clean_bad_ips rules 6 "$live6" "$d/live.clean.v6" || return 1
    for p in /etc/iptables/rules.v4 /etc/iptables/rules.v6 /etc/iptables/ipsets /etc/ufw/before.rules /etc/ufw/before6.rules /etc/ufw/user.rules /etc/ufw/user6.rules /etc/ufw/after.rules /etc/ufw/after6.rules; do
        safe_file "$p" || return 1
        [[ -f $p ]] || continue
        cp -a -- "$p" "$d/orig.$i" || return 1
        mode=rules; f=4
        case "$p" in */ipsets) mode=sets;; *6.rules|*.v6) f=6;; esac
        clean_bad_ips "$mode" "$f" "$d/orig.$i" "$d/new.$i" || return 1
        if ! cmp -s "$d/orig.$i" "$d/new.$i"; then
            changed+=("$p"); originals+=("$d/orig.$i"); prepared+=("$d/new.$i")
        fi
        i=$((i+1))
    done
    listing=$(ipset list -n) || return 1
    if grep -Fxq bad_ips <<< "$listing"; then
        ipset save bad_ips > "$d/bad_ips.save" || return 1
    fi
    for i in "${!changed[@]}"; do
        p=${changed[i]}
        cmp -s "$p" "${originals[i]}" || return 1
        atomic "${prepared[i]}" "$p" "$(stat -c %a "$p")" || return 1
    done
    for table in raw filter; do
        if [[ $table == raw ]]; then f=PREROUTING; else f=ufw-before-input; fi
        n=$(awk -v t="$table" -v h="$f" '/^\*/{s=substr($0,2)} s==t&&$0=="-A "h" -m set --match-set bad_ips src -j DROP"{n++} END{print n+0}' "$live4") || return 1
        for ((i=0;i<n;i++)); do
            iptables -w 10 -t "$table" -D "$f" -m set --match-set bad_ips src -j DROP || return 1
        done
    done
    listing=$(ipset list -n) || return 1
    if grep -Fxq bad_ips <<< "$listing"; then
        # Не очищаем набор перед destroy: при сторонней ссылке ядро сохранит его целиком.
        ipset destroy bad_ips || return 1
        ok 'Старый общий набор bad_ips уничтожен.'
    fi
    listing=$(ipset list -n) || return 1
    if grep -Fxq bad_ips <<< "$listing"; then return 1; fi
    return 0
); }

restarted_jails=()
paths=("$D/config" "$H" "$J" "$A" "$N" "$C" "$NS" "$CS" "$U/$SETUNIT" "$U/$RULEUNIT" "$U/$TIMER" "$DROPIN" )
for p in "${paths[@]}"; do safe_file "$p" || die "Небезопасный файл: $p"; done
# Собственные файлы не подменяют посторонние. Старый jail распознаётся отдельно.
for p in "$D/config" "$H" "$A" "$N" "$C" "$NS" "$CS" "$U/$SETUNIT" "$U/$RULEUNIT" "$U/$TIMER" "$DROPIN"; do
    [[ ! -e $p ]] || grep -Fxq "$MARK" "$p" || die "Посторонний файл: $p"
done
if [[ -f $J ]] && ! grep -Fxq "$MARK" "$J"; then
    awk '/^[[:space:]]*\[/ {if($0 !~ /^\[(nginx|caddy)-any-request\][[:space:]]*$/)exit 1; n++} END{if(!n)exit 1}' "$J" && grep -Eq '^banaction[[:space:]]*=[[:space:]]*ipset-allports\[name=bad_ips\]' "$J" || die "Неизвестная конфигурация $J. Не перезаписываю."
    yes 'Найдена старая конфигурация NginxCaddyJail. Мигрировать её?' || die 'Отменено.'
fi
for i in "${!paths[@]}"; do p=${paths[i]}; if [[ -e $p ]]; then cp -a -- "$p" "$B/file.$i"; fi; printf '%s\t%s\n' "$i" "$p" >> "$B/manifest"; done
systemctl is-active --quiet fail2ban.service && old_active=1 || :
systemctl is-enabled --quiet fail2ban.service && old_f2b_enabled=1 || :
systemctl is-active --quiet "$TIMER" && old_timer=1 || :
systemctl is-enabled --quiet "$TIMER" && old_timer_enabled=1 || :
[[ ! -f $D/config ]] || old_rules=1
rollback(){ local rc=$? i p; trap - EXIT INT TERM; set +e
    if ((rc && !committed)); then
        warn "Установка не завершена. Резервные копии: $B"
        if ((changed)); then
            flock -u 7 2>/dev/null || :
            systemctl stop "$TIMER" >/dev/null 2>&1
            # Восстанавливаем прежнюю конфигурацию и снимок общего набора при откате.
            if [[ -s $B/bad_ips.save ]]; then ipset restore -exist < "$B/bad_ips.save" || warn 'Не удалось восстановить старый bad_ips'; fi
            if ((live_changed && !old_rules)) && [[ -x $H ]]; then
                if "$H" detach; then
                    for p in nginxcaddyjail_nginx_v4 nginxcaddyjail_nginx_v6 nginxcaddyjail_caddy_v4 nginxcaddyjail_caddy_v6 nginxcaddyjail_nginx_exploit_v4 nginxcaddyjail_nginx_exploit_v6 nginxcaddyjail_caddy_exploit_v4 nginxcaddyjail_caddy_exploit_v6 nginxcaddyjail_nginx_slow_v4 nginxcaddyjail_nginx_slow_v6 nginxcaddyjail_caddy_slow_v4 nginxcaddyjail_caddy_slow_v6; do
                        ipset destroy "$p" 2>/dev/null || :
                    done
                else warn 'Не удалось убрать новые RAW-правила'; fi
            fi
            if (( !old_rules )); then systemctl disable --now "$TIMER" >/dev/null 2>&1; systemctl stop "$RULEUNIT" "$SETUNIT" >/dev/null 2>&1; systemctl disable "$SETUNIT" "$RULEUNIT" >/dev/null 2>&1; fi
            for i in "${!paths[@]}"; do p=${paths[i]}; if [[ -f $B/file.$i ]]; then atomic "$B/file.$i" "$p" "$(stat -c %a "$B/file.$i")" || warn "Не удалось восстановить $p"; else rm -f -- "$p" || warn "Не удалось удалить $p"; fi; done
            systemctl daemon-reload || warn 'Ошибка daemon-reload при откате'
            if ((old_rules)); then "$H" ensure || warn 'Ошибка восстановления прежних правил'; else systemctl disable "$SETUNIT" "$RULEUNIT" "$TIMER" >/dev/null 2>&1; fi
            if ((old_active)); then
                fail2ban-client reload || warn 'Не удалось восстановить конфигурацию Fail2Ban'
                for p in "${restarted_jails[@]}"; do
                    if fail2ban-client status "$p" >/dev/null 2>&1; then
                        fail2ban-client reload --restart "$p" || warn "Не удалось восстановить action прежнего jail $p"
                    fi
                done
            else systemctl stop fail2ban.service || :; fi
            if ((old_rules && live_changed)) && [[ -f $B/sets.before ]]; then
                for p in nginxcaddyjail_nginx_exploit_v4 nginxcaddyjail_nginx_exploit_v6 nginxcaddyjail_caddy_exploit_v4 nginxcaddyjail_caddy_exploit_v6 nginxcaddyjail_nginx_slow_v4 nginxcaddyjail_nginx_slow_v6 nginxcaddyjail_caddy_slow_v4 nginxcaddyjail_caddy_slow_v6; do
                    grep -Fxq "$p" "$B/sets.before" || { ipset destroy "$p" 2>/dev/null || :; }
                done
            fi
            ((old_f2b_enabled)) || systemctl disable fail2ban.service >/dev/null 2>&1
            ((old_timer_enabled)) || systemctl disable "$TIMER" >/dev/null 2>&1
            ((old_timer)) && systemctl start "$TIMER" || :
        fi
        if (( ${caddy_changed:-0} || ${caddy_stopped:-0} )); then
            if (( ${caddy_changed:-0} )); then
                if [[ -f $B/Caddyfile ]] && safe_file "$caddyfile" && cmp -s "$T/Caddyfile" "$caddyfile"; then
                    local restore
                    restore=$(mktemp /etc/caddy/.ncj.restore.XXXXXXXX)
                    if cp --preserve=mode,ownership -- "$B/Caddyfile" "$restore" && mv -fT -- "$restore" "$caddyfile"; then
                        :
                    else rm -f -- "$restore"; warn 'Не удалось восстановить Caddyfile.'; fi
                else warn 'Caddyfile изменён извне или недоступен. Исходная копия сохранена.'; fi
            fi
            systemctl stop caddy.service && systemctl start caddy.service && systemctl is-active --quiet caddy.service || warn 'Не удалось запустить Caddy после отката.'
        fi
        warn 'Пакеты APT, файлы access.log, права каталогов и сертификатов, группы пользователей и чужие правила автоматически не откатываются. Проверьте диагностику.'
    fi
    if [[ -n ${caddy_stage:-} ]]; then rm -f -- "$caddy_stage"; fi
    rm -rf -- "$T"; exit "$rc"
}
trap rollback EXIT; trap 'exit 130' INT; trap 'exit 143' TERM
# Экран установки.
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
    printf '\033[1;36m%s\n%s\033[0m\n%s\n\033[1;36m%s\033[0m\n\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'NginxCaddyJail' 'Защита Nginx и Caddy через Fail2Ban' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
else
    printf '%s\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'NginxCaddyJail' 'Защита Nginx и Caddy через Fail2Ban' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' ''
fi
prev_mode=1; if [[ $(systemctl show -p LoadState --value caddy.service 2>/dev/null || :) == loaded ]]; then prev_mode=2; [[ ! -f /var/log/nginx/access.log ]] || prev_mode=3; fi; prev_scope=all; prev_ports=80,443
if [[ -f $D/config ]]; then
    prev_mode=$(sed -n 's/^mode=//p' "$D/config"); prev_scope=$(sed -n 's/^scope=//p' "$D/config"); prev_ports=$(sed -n 's/^ports=//p' "$D/config")
elif [[ -f $J ]]; then
    if grep -q '^\[nginx-any-request\]' "$J"; then prev_mode=1; grep -q '^\[caddy-any-request\]' "$J" && prev_mode=3 || :; else prev_mode=2; fi
fi
printf '%s\n' '1) Nginx (access.log)' '2) Caddy (access.log)' '3) Оба сервера'
read -r -p "Режим [1-3, Enter=$prev_mode]: " choice; choice=${choice:-$prev_mode}; [[ $choice =~ ^[123]$ ]] || die 'Неверный режим.'
read -r -p "Область блокировки all/web/custom [Enter=$prev_scope]: " scope; scope=${scope:-$prev_scope}; [[ $scope =~ ^(all|web|custom)$ ]] || die 'Неверная область.'
ports=80,443
if [[ $scope == custom ]]; then read -r -p "TCP/UDP-порты через запятую (до 15) [Enter=$prev_ports]: " ports; ports=${ports:-$prev_ports}; fi
[[ $ports =~ ^[0-9]{1,5}(,[0-9]{1,5}){0,14}$ ]] || die 'Некорректные порты.'
IFS=, read -ra pp <<< "$ports"; for p in "${pp[@]}"; do ((10#$p>=1 && 10#$p<=65535)) || die 'Порт вне диапазона.'; done
ports=$(printf '%s\n' "${pp[@]}" | awk '{print $0+0}' | sort -nu | paste -sd,)
[[ $scope != all ]] || warn 'Режим all блокирует весь входящий и транзитный трафик IP, включая SSH/VPN и ответы на исходящие соединения.'
nginx_log=/var/log/nginx/access.log
if [[ $choice != 2 ]]; then
    [[ -f $nginx_log && -r $nginx_log ]] || die "Файл $nginx_log отсутствует или недоступен для чтения."
fi
# Caddy: только JSON access.log. Применяем Caddyfile через stop, fmt, validate и start.
caddy_log=/var/log/caddy/access.log
caddyfile=/etc/caddy/Caddyfile
caddy_changed=0; caddy_stopped=0; caddy_stage=''; caddy_was_file=1
caddy_logpath_matches(){
    local paths
    paths=$(fail2ban-client get "${1:-caddy-any-request}" logpath 2>/dev/null) || return 1
    awk -v p="$caddy_log" '$NF==p {found=1} END{exit !found}' <<< "$paths"
}
configure_caddy(){
    local user group d=/var/log/caddy fmt_rc=0
    [[ $(systemctl show -p LoadState --value caddy.service) == loaded ]] || die 'caddy.service не найден.'
    systemctl is-active --quiet caddy.service || die 'Caddy должен быть запущен.'
    command -v caddy >/dev/null && command -v runuser >/dev/null || die 'Требуются caddy и runuser.'
    if ! command -v python3 >/dev/null; then
        info 'Установка Python 3...'
        run_with_progress 'Обновление индексов APT' apt-get update -qq && DEBIAN_FRONTEND=noninteractive run_with_progress 'Установка Python 3' apt-get install -y --no-install-recommends python3 || die 'Не удалось установить Python 3.'
    fi
    command -v python3 >/dev/null || die 'Не найдена команда python3.'
    trusted_dir /etc/caddy && safe_file "$caddyfile" && [[ -f $caddyfile ]] || die 'Небезопасный или отсутствующий /etc/caddy/Caddyfile.'
    user=$(systemctl show -p User --value caddy.service); user=${user:-root}
    group=$(systemctl show -p Group --value caddy.service); group=${group:-$(id -gn "$user")}
    cp -a -- "$caddyfile" "$B/Caddyfile" || die 'Не удалось сохранить Caddyfile.'
    # Вставляем блок log непосредственно перед закрывающей скобкой каждого сайта.
    python3 - "$B/Caddyfile" "$T/Caddyfile" "$caddy_log" <<'NCJ_CADDY_PY'
import re, sys
from pathlib import Path
src, dst, logpath = sys.argv[1:]
lines = Path(src).read_text().splitlines(keepends=True)
# Скобки Caddyfile являются отдельными токенами; плейсхолдеры и строки не учитываем.
def code(line):
    tokens = re.findall(r'"(?:\\.|[^"\\])*"|\x60[^\x60]*\x60|#[^\n]*|[^\s]+', line)
    return [t for t in tokens if not t.startswith('#')]
out, depth, start, sites = [], 0, 0, 0
for i, line in enumerate(lines):
    ts = code(line)
    if depth == 0 and ts:
        start = i
    depth += ts.count('{') - ts.count('}')
    if depth < 0:
        sys.exit('Некорректные скобки Caddyfile.')
    if ts == ['}'] and depth == 0:
        head = code(lines[start])
        if head and head[0] != '{' and not head[0].startswith(('(', '&')):
            sites += 1
            body = lines[start+1:i]
            indent = next((re.match(r'^[ \t]*', l).group() for l in body if code(l)), '\t') or '\t'
            block = [indent+'log {\n', indent*2+f'output file {logpath}\n', indent*2+'format json\n', indent*2+'level INFO\n', indent+'}\n']
            logs, nested = [], 0
            for n,l in enumerate(body):
                t = code(l)
                if nested == 0 and t[:1] == ['log']:
                    logs.append(n)
                nested += t.count('{') - t.count('}')
            if not logs:
                out.extend(block)
            elif len(logs) == 1:
                n = logs[0]
                first = code(body[n])
                end = n
                if first == ['log','{']:
                    end = next((k for k in range(n+1,len(body)) if code(body[k]) == ['}']), -1)
                    if end < 0:
                        sys.exit('Не закрыт блок log.')
                opts = [code(l) for l in body[n+1:end] if code(l)]
                if first == ['log','{'] and ['output','file',logpath] in opts and ['format','json'] in opts and not any(o[0] == 'level' and o[1:] not in (['INFO'],['DEBUG']) for o in opts):
                    pass
                elif first in (['log'],['log','{']) and all(o in (['output','stderr'],['output','stdout'],['format','json'],['format','console'],['level','INFO'],['level','DEBUG']) for o in opts):
                    pos = len(out) - len(body) + n
                    out[pos:pos+end-n+1] = block
                else:
                    sys.exit('Существующий нестандартный log: настройте его вручную.')
            else:
                sys.exit('Несколько блоков log: настройте их вручную.')
    out.append(line)
if depth or not sites:
    sys.exit('Не найдены закрытые блоки сайтов Caddyfile.')
Path(dst).write_text(''.join(out))
NCJ_CADDY_PY
    # Кандидат размещается рядом с исходным конфигом, с прежним владельцем и режимом.
    caddy_stage=$(mktemp /etc/caddy/.ncj.XXXXXXXX)
    cp --preserve=mode,ownership -- "$B/Caddyfile" "$caddy_stage"
    cat "$T/Caddyfile" > "$caddy_stage"
    [[ ! -L $d && ! -L $caddy_log ]] || die 'Ссылка вместо каталога или access.log Caddy.'
    if [[ ! -e $d ]]; then install -d -m 0750 -o "$user" -g "$group" -- "$d"; fi
    [[ -d $d ]] || die 'Вместо каталога /var/log/caddy найден другой объект.'
    if ! runuser -u "$user" -g "$group" -- test -w "$d"; then
        # Исправляем только пустой root-owned каталог, либо каталог с единственным access.log.
        if trusted_dir "$d" && [[ -z $(find "$d" -mindepth 1 -maxdepth 1 ! -name access.log -print -quit) ]]; then
            chown "$user:$group" "$d" && chmod 0750 "$d" || die 'Не удалось настроить каталог логов Caddy.'
        fi
    fi
    runuser -u "$user" -g "$group" -- test -w "$d" || die 'Каталог /var/log/caddy недоступен для записи службе Caddy.'
    if [[ ! -e $caddy_log ]]; then
        runuser -u "$user" -g "$group" -- bash -c 'umask 077; set -o noclobber; : > "$1"' _ "$caddy_log" || die 'Не удалось создать access.log Caddy.'
    fi
    if [[ -f $caddy_log && ! -L $caddy_log ]] && ! runuser -u "$user" -g "$group" -- test -w "$caddy_log"; then
        # Старый пустой файл мог быть создан от root; содержимое и чужие файлы не трогаем.
        if safe_file "$caddy_log" && [[ ! -s $caddy_log ]]; then
            chown "$user:$group" "$caddy_log" && chmod 0600 "$caddy_log" || die 'Не удалось настроить access.log Caddy.'
        fi
    fi
    [[ -f $caddy_log && ! -L $caddy_log && -r $caddy_log ]] && runuser -u "$user" -g "$group" -- test -w "$caddy_log" || die 'Access.log Caddy недоступен.'
    # Ручные TLS-сертификаты Let's Encrypt должны быть доступны пользователю службы.
    if [[ $user != root ]] && grep -Eq '/etc/letsencrypt/(live|archive)/' "$caddy_stage"; then
        info 'Настройка доступа Caddy к сертификатам Let'\''s Encrypt...'
        groupadd -f ssl-cert && usermod -aG ssl-cert "$user" || die 'Не удалось настроить группу ssl-cert.'
        chgrp -R ssl-cert /etc/letsencrypt/live /etc/letsencrypt/archive &&
            chmod -R g+rX /etc/letsencrypt/live /etc/letsencrypt/archive || die 'Не удалось настроить права сертификатов.'
    fi
    if ! cmp -s "$B/Caddyfile" "$caddyfile"; then die 'Caddyfile изменён во время установки.'; fi
    info 'Остановка Caddy для применения конфигурации...'
    caddy_stopped=1
    systemctl stop caddy.service || die 'Не удалось остановить Caddy.'
    if ! cmp -s "$B/Caddyfile" "$caddyfile"; then die 'Caddyfile изменён во время остановки.'; fi
    mv -fT -- "$caddy_stage" "$caddyfile" || die 'Не удалось обновить Caddyfile.'
    caddy_changed=1
    caddy_stage=''
    caddy fmt --overwrite "$caddyfile" || fmt_rc=$?
    # Снимок после fmt нужен для отката даже при ошибке форматирования.
    cp -- "$caddyfile" "$T/Caddyfile" || die 'Не удалось сохранить состояние Caddyfile.'
    ((fmt_rc == 0)) || die 'Не удалось форматировать Caddyfile.'
    chmod --reference="$B/Caddyfile" "$caddyfile"
    chown --reference="$B/Caddyfile" "$caddyfile"
    caddy validate --config "$caddyfile" || die 'Проверка Caddyfile не пройдена.'
    run_with_progress 'Запуск Caddy' systemctl start caddy.service || die 'Не удалось запустить Caddy.'
    systemctl is-active --quiet caddy.service || die 'Caddy не запущен после применения конфигурации.'
    caddy_stopped=0
    ok "Caddy: JSON access.log ($caddy_log)."
}
warn 'RAW видит сетевого отправителя, а не X-Forwarded-For. За CDN/reverse proxy используйте блокировку на самом прокси.'
yes 'Подтверждаете, что выбранные логи содержат прямой IP сетевого клиента?' || die 'Безопасная привязка IP не подтверждена.'
if [[ $choice != 1 ]]; then
    if ((old_active)) && fail2ban-client status caddy-any-request >/dev/null 2>&1; then
        caddy_logpath_matches || caddy_was_file=0
    fi
    configure_caddy
fi
# Не устанавливаем iptables-persistent и не меняем UFW.
packages=(); command -v ipset >/dev/null || packages+=(ipset); command -v iptables >/dev/null && command -v ip6tables >/dev/null || packages+=(iptables); command -v fail2ban-client >/dev/null && command -v fail2ban-regex >/dev/null || packages+=(fail2ban)
dpkg-query -W -f='${Status}' python3-systemd 2>/dev/null | grep -qx 'install ok installed' || packages+=(python3-systemd)
if ((${#packages[@]})); then info 'Установка недостающих пакетов...'; run_with_progress 'Обновление индексов APT' apt-get update -qq && DEBIAN_FRONTEND=noninteractive run_with_progress 'Установка зависимостей' apt-get install -y -- "${packages[@]}" || die 'Ошибка APT.'; fi
for p in ipset iptables ip6tables iptables-restore ip6tables-restore iptables-save ip6tables-save fail2ban-client fail2ban-regex systemd-analyze; do command -v "$p" >/dev/null || die "Нет $p"; done
v=$(fail2ban-client -V 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1); [[ -n $v ]] && dpkg --compare-versions "$v" ge 0.11.1 || die 'Нужен Fail2Ban >= 0.11.1.'
for p in "$F" "$F/jail.d" "$F/action.d" "$F/filter.d"; do trusted_dir "$p" || die "Небезопасный каталог $p"; done
ensure_dir "$U/fail2ban.service.d"
# Не захватываем чужие наборы с совпавшими именами.
ipset list -n > "$B/sets.before" || die 'Не удалось прочитать ipset.'
if ((old_rules)); then
    for p in nginxcaddyjail_nginx_exploit_v4 nginxcaddyjail_nginx_exploit_v6 nginxcaddyjail_caddy_exploit_v4 nginxcaddyjail_caddy_exploit_v6 nginxcaddyjail_nginx_slow_v4 nginxcaddyjail_nginx_slow_v6 nginxcaddyjail_caddy_slow_v4 nginxcaddyjail_caddy_slow_v6; do
        if grep -Fxq "$p" "$B/sets.before" && ! grep -Fxq '[nginx-exploit-scan]' "$J"; then
            die "Найден существующий набор $p без конфигурации NginxCaddyJail. Проверьте владельца."
        fi
    done
fi
if (( !old_rules )); then
    names=$(ipset list -n) || die 'Не удалось прочитать ipset.'
    for p in nginxcaddyjail_nginx_v4 nginxcaddyjail_nginx_v6 nginxcaddyjail_caddy_v4 nginxcaddyjail_caddy_v6 nginxcaddyjail_nginx_exploit_v4 nginxcaddyjail_nginx_exploit_v6 nginxcaddyjail_caddy_exploit_v4 nginxcaddyjail_caddy_exploit_v6 nginxcaddyjail_nginx_slow_v4 nginxcaddyjail_nginx_slow_v6 nginxcaddyjail_caddy_slow_v4 nginxcaddyjail_caddy_slow_v6; do
        if grep -Fxq "$p" <<< "$names"; then die "Найден существующий набор $p без конфигурации NginxCaddyJail. Проверьте владельца."; fi
    done
fi
# Снимок общего набора для отката миграции.
names=$(ipset list -n) || die 'Не удалось проверить ipset.'
if grep -Fxq bad_ips <<< "$names"; then ipset save bad_ips > "$B/bad_ips.save" || die 'Не удалось сохранить bad_ips.'; fi
cat > "$T/config" <<EOF
$MARK
mode=$choice
scope=$scope
ports=$ports
nginx_log=$nginx_log
caddy_log=$caddy_log
EOF
cat > "$T/ctl" <<'RUNTIME'
#!/bin/bash
# Managed by NginxCaddyJail v2
set -Eeuo pipefail
export LC_ALL=C PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077
D=/etc/nginxcaddyjail; R=/run/nginxcaddyjail; CHAIN=NCJ-WEB-GUARD; MARK=nginxcaddyjail-v2
err(){ printf 'NginxCaddyJail: %s\n' "$*" >&2; exit 1; }
[[ $EUID == 0 ]] || err 'root required'
mkdir -p -m 700 "$R"; [[ ! -L $R && $(stat -c %u "$R") == 0 ]] || err 'unsafe runtime directory'
exec 9>/run/lock/nginxcaddyjail-runtime.lock; flock -w 60 9 || err 'lock timeout'
mode=''; scope=''; ports=''
while IFS='=' read -r k v; do case $k in mode) mode=$v;; scope) scope=$v;; ports) ports=$v;; esac; done < "$D/config"
[[ $mode =~ ^[123]$ && $scope =~ ^(all|web|custom)$ && $ports =~ ^[0-9]{1,5}(,[0-9]{1,5}){0,14}$ ]] || err 'invalid config'
setname(){ local kind; case "$1" in
    nginx-any-request|caddy-any-request) kind=${1%%-*};;
    nginx-exploit-scan|caddy-exploit-scan) kind=${1%%-*}_exploit;;
    nginx-slow-scan|caddy-slow-scan) kind=${1%%-*}_slow;;
    *) return 1;;
    esac
    printf 'nginxcaddyjail_%s_v%s' "$kind" "$2"
}
sets(){ local fam ver j s header
    for ver in 4 6; do fam=inet; [[ $ver == 4 ]] || fam=inet6
        for j in nginx-any-request caddy-any-request nginx-exploit-scan caddy-exploit-scan nginx-slow-scan caddy-slow-scan; do
            s=$(setname "$j" "$ver")
            if ! ipset list -t "$s" >/dev/null 2>&1; then ipset create "$s" hash:ip family "$fam" hashsize 1024 maxelem 262144 timeout 86400; touch "$R/repair.$j"; fi
            header=$(ipset list -t "$s"); grep -qx 'Type: hash:ip' <<< "$header" && grep -Eq "^Header: .*family $fam( |$)" <<< "$header" && grep -Eq '^Header: .*timeout [0-9]+' <<< "$header" || err "incompatible set $s"
        done
    done
}
# Правила в нужном порядке; без глобального сохранения и перезагрузки файрвола; маркер принадлежности в завершающем RETURN.
rule_lines(){ local ver=$1 s j proto
    local -a ss=()
    for j in nginx-any-request caddy-any-request nginx-exploit-scan caddy-exploit-scan nginx-slow-scan caddy-slow-scan; do
        [[ $j != nginx-* || $mode != 2 ]] && [[ $j != caddy-* || $mode != 1 ]] || continue
        ss+=("$(setname "$j" "$ver")")
    done
    for s in "${ss[@]}"; do
        if [[ $scope == all ]]; then printf '%s\n' "-A $CHAIN -m set --match-set $s src -j DROP"
        else for proto in tcp udp; do printf '%s\n' "-A $CHAIN -p $proto -m multiport --dports $ports -m set --match-set $s src -j DROP"; done; fi
    done
    printf '%s\n' "-A $CHAIN -m comment --comment $MARK -j RETURN"
}
fw(){ local ver=$1 cmd=iptables restore=iptables-restore save=iptables-save listing existing chainbody first count jump="-A PREROUTING -m comment --comment $MARK -j $CHAIN" want tmp
    [[ $ver == 4 ]] || { cmd=ip6tables; restore=ip6tables-restore; save=ip6tables-save; }
    listing=$($cmd -w 10 -t raw -S); listing=${listing//\"/}
    want=$(rule_lines "$ver"); chainbody=$(awk -v c="$CHAIN" '$1=="-A" && $2==c' <<< "$listing")
    existing=0; grep -Fxq -- "-N $CHAIN" <<< "$listing" && existing=1 || :
    if ((existing)) && ! grep -Fxq -- "-A $CHAIN -m comment --comment $MARK -j RETURN" <<< "$chainbody"; then err "foreign chain $CHAIN ($ver)"; fi
    count=$(grep -Fxc -- "$jump" <<< "$listing" || :); first=$(awk '$1=="-A"&&$2=="PREROUTING"{print;exit}' <<< "$listing")
    # При наличии чужих переходов в нашу цепочку прекращаем работу, не изменяя их.
    if grep -E -- " -[jg] $CHAIN( |$)" <<< "$listing" | grep -Fvx -- "$jump" >/dev/null; then err "foreign reference to $CHAIN ($ver)"; fi
    [[ $chainbody != "$want" || $count != 1 || $first != "$jump" ]] || return 0
    tmp=$(mktemp "$R/rules.XXXXXXXX")
    { printf '*raw\n'; ((existing)) || printf ':%s - [0:0]\n' "$CHAIN"; printf '%s\n' "-F $CHAIN"; for ((i=0;i<count;i++)); do printf '%s\n' "${jump/-A /-D }"; done; printf '%s\n' "$want" "-I PREROUTING 1 -m comment --comment $MARK -j $CHAIN" COMMIT; } > "$tmp"
    if ! "$restore" -w 10 --noflush --test < "$tmp" || ! "$restore" -w 10 --noflush < "$tmp"; then rm -f "$tmp"; err "RAW transaction failed IPv$ver"; fi
    rm -f "$tmp"
    listing=$($cmd -w 10 -t raw -S); listing=${listing//\"/}
    [[ $(awk -v c="$CHAIN" '$1=="-A"&&$2==c' <<< "$listing") == "$want" && $(grep -Fxc -- "$jump" <<< "$listing" || :) == 1 && $(awk '$1=="-A"&&$2=="PREROUTING"{print;exit}' <<< "$listing") == "$jump" ]] || err "RAW verification failed IPv$ver"
}
ensure(){ sets; fw 4; fw 6; }
detach(){ local c listing jump="-A PREROUTING -m comment --comment $MARK -j $CHAIN" n tmp restore
    for c in iptables ip6tables; do
        listing=$($c -w 10 -t raw -S); listing=${listing//\"/}; grep -Fxq -- "-N $CHAIN" <<< "$listing" || continue
        grep -Fxq -- "-A $CHAIN -m comment --comment $MARK -j RETURN" <<< "$listing" || err 'foreign chain'
        if grep -E -- " -[jg] $CHAIN( |$)" <<< "$listing" | grep -Fvx -- "$jump" >/dev/null; then err 'foreign reference'; fi
        n=$(grep -Fxc -- "$jump" <<< "$listing" || :); restore=${c}-restore; tmp=$(mktemp "$R/detach.XXXXXXXX")
        { echo '*raw'; for ((i=0;i<n;i++)); do echo "${jump/-A /-D }"; done; printf '%s\n' "-F $CHAIN" "-X $CHAIN" COMMIT; } > "$tmp"
        "$restore" -w 10 --noflush < "$tmp"; rm -f "$tmp"
    done
}
# При пересоздании набора ядра восстанавливаем только затронутый jail. Перед вызовом Fail2Ban снимаем блокировку.
repair(){ ensure; flock -u 9
    local j ips ip ver s missing
    for j in nginx-any-request caddy-any-request nginx-exploit-scan caddy-exploit-scan nginx-slow-scan caddy-slow-scan; do
        [[ -f $R/repair.$j ]] || continue
        [[ $j != nginx-* || $mode != 2 ]] && [[ $j != caddy-* || $mode != 1 ]] || { rm -f "$R/repair.$j"; continue; }
        if ! ips=$(fail2ban-client get "$j" banip 2>/dev/null); then continue; fi
        missing=0; for ip in $ips; do [[ $ip =~ ^[0-9A-Fa-f:.]+$ ]] || err 'unexpected banip output'; ver=4; [[ $ip != *:* ]] || ver=6; s=$(setname "$j" "$ver"); ipset test "$s" "$ip" >/dev/null 2>&1 || missing=1; done
        if ((missing)); then
            fail2ban-client reload --restart "$j" || err "cannot restore $j"
            ips=$(fail2ban-client get "$j" banip) || err "cannot read restored $j"
            for ip in $ips; do ver=4; [[ $ip != *:* ]] || ver=6; s=$(setname "$j" "$ver"); ipset test "$s" "$ip" >/dev/null 2>&1 || err "ban not restored: $j $ip"; done
        fi
        rm -f "$R/repair.$j"
    done
}
case ${1:-ensure} in
    sets) sets;; ensure) ensure;; repair) repair;; detach) detach;;
    check|ban|unban|flush)
        op=$1; j=${2:-}; s=$(setname "$j" 4) || err 'invalid jail'
        if [[ $op == flush ]]; then for ver in 4 6; do s=$(setname "$j" "$ver"); ipset flush "$s"; done; exit 0; fi
        if [[ $op == check ]]; then
            for ver in 4 6; do c=iptables; [[ $ver == 4 ]] || c=ip6tables; s=$(setname "$j" "$ver")
                ipset list -t "$s" >/dev/null
                "$c" -w 10 -t raw -C PREROUTING -m comment --comment "$MARK" -j "$CHAIN"
                "$c" -w 10 -t raw -C "$CHAIN" -m comment --comment "$MARK" -j RETURN
            done; exit 0
        fi
        ip=${3:-}; [[ $ip =~ ^[0-9A-Fa-f:.]+$ ]] || err 'invalid address'; ver=4; c=iptables; [[ $ip != *:* ]] || { ver=6; c=ip6tables; }; s=$(setname "$j" "$ver")
        case $op in
            ban) secs=${4:-}; [[ $secs =~ ^[0-9]{1,6}$ ]] || err 'invalid bantime'; ((secs>=1 && secs<=86400)) || err 'bantime outside policy'; ipset add "$s" "$ip" timeout "$secs" -exist;;
            unban) ipset del "$s" "$ip" -exist;;
        esac;;
    *) err 'unknown command';;
esac
RUNTIME
# Фильтры используют IP непосредственного сетевого узла, а не заголовки, которыми может управлять нарушитель.
cat > "$T/nginx" <<'EOF'
# Managed by NginxCaddyJail v2
[Definition]
failregex = ^<ADDR> - \S+\s+(?:\[[^\]]*\]\s+)?"[^"\r\n]*" (?:400|401|403|404|405|413|414|429|431|444|494) (?:[0-9]+|-)(?:\s|$)
ignoreregex =
EOF
# Стандартная структура JSON access.log Caddy: пропускаем строки в кавычках и вложенные объекты ограниченной глубины,
# не учитываем поддельный статус в экранированной строке или отличающийся client_ip за доверенным прокси.
str='"(?:[^"\\]|\\.)*"'; obj0="\\{(?:[^\"{}]|$str)*\\}"; obj1="\\{(?:[^\"{}]|$str|$obj0)*\\}"; obj2="\\{(?:[^\"{}]|$str|$obj1)*\\}"
cat > "$T/caddy" <<EOF
$MARK
[Definition]
failregex = ^\\s*"logger"\\s*:\\s*"http\\.log\\.access(?:\\.[^"\\\\]+)?"\\s*,\\s*"msg"\\s*:\\s*"handled request"\\s*,\\s*"request"\\s*:\\s*\\{\\s*"remote_ip"\\s*:\\s*"(?P<ncj_peer><ADDR>)"\\s*,\\s*(?:"remote_port"\\s*:\\s*(?:"[0-9]+"|[0-9]+)\\s*,\\s*)?(?:"client_ip"\\s*:\\s*"(?P=ncj_peer)"\\s*,\\s*)?"proto"\\s*:\\s*$str(?:[^"{}]|$str|$obj2)*\\}\\s*,\\s*"bytes_read"\\s*:\\s*[0-9]+\\s*,\\s*"user_id"\\s*:\\s*$str\\s*,\\s*"duration"\\s*:\\s*[0-9.eE+-]+\\s*,\\s*"size"\\s*:\\s*[0-9]+\\s*,\\s*"status"\\s*:\\s*(?:400|401|403|404|405|413|414|429|431|444|494)(?=\\s*[,}])
ignoreregex =
EOF
printf '%s\n' 'datepattern = ^\s*\{\s*"level"\s*:\s*"(?:[^"\\]|\\.)*"\s*,\s*"ts"\s*:\s*{EPOCH}(?:\.\d+)?\d*\s*,\s*' >> "$T/caddy"
# Отдельные признаки сканирования: только путь запроса, независимо от HTTP-статуса.
scan='(?i:/(?:[^/?\s"\\]+/)*(?:\.env(?:\.[a-z0-9_-]+)?|\.git|wp-login\.php|wp-admin|xmlrpc\.php|phpmyadmin|(?:\.|\x252e)(?:\.|\x252e))(?=[/?\s"]|$))'
cat > "$T/nginx-exploit" <<EOF
$MARK
[Definition]
failregex = ^<ADDR> - \\S+\\s+(?:\\[[^\\]]*\\]\\s+)?"[A-Z]+ $scan[^"\\r\\n ]* HTTP/[0-9.]+"
ignoreregex =
EOF
cat > "$T/caddy-exploit" <<EOF
$MARK
[Definition]
failregex = ^\\s*"logger"\\s*:\\s*"http\\.log\\.access(?:\\.[^"\\\\]+)?"\\s*,\\s*"msg"\\s*:\\s*"handled request"\\s*,\\s*"request"\\s*:\\s*\\{\\s*"remote_ip"\\s*:\\s*"(?P<ncj_peer><ADDR>)"\\s*,\\s*(?:"remote_port"\\s*:\\s*(?:"[0-9]+"|[0-9]+)\\s*,\\s*)?(?:"client_ip"\\s*:\\s*"(?P=ncj_peer)"\\s*,\\s*)?"proto"\\s*:\\s*$str\\s*,\\s*"method"\\s*:\\s*$str\\s*,\\s*"host"\\s*:\\s*$str\\s*,\\s*"uri"\\s*:\\s*"$scan[^"\\\\]*(?:\\\\.[^"\\\\]*)*"(?:[^"{}]|$str|$obj2)*\\}\\s*,\\s*"bytes_read"\\s*:\\s*[0-9]+\\s*,\\s*"user_id"\\s*:\\s*$str\\s*,\\s*"duration"\\s*:\\s*[0-9.eE+-]+\\s*,\\s*"size"\\s*:\\s*[0-9]+\\s*,\\s*"status"\\s*:\\s*[1-5][0-9]{2}(?=\\s*[,}])
ignoreregex =
EOF
sed -n '/^datepattern = /p' "$T/caddy" >> "$T/caddy-exploit"
cat > "$T/action" <<EOF
$MARK
[Definition]
actionstart = $H ensure
actioncheck = $H check <name>
actionrepair = $H ensure
actionban = $H ban <name> <ip> <bantime>
actionprolong = %(actionban)s
actionunban = $H unban <name> <ip>
actionflush = $H flush <name>
actionstop =
[Init]
name = nginx-any-request
EOF
{
    echo "$MARK"
    for j in nginx caddy; do
        enabled=true; [[ $j != nginx || $choice != 2 ]] && [[ $j != caddy || $choice != 1 ]] || enabled=false
        for kind in any-request exploit-scan slow-scan; do
            filter=$j; retries=30; window=120
            case "$kind" in exploit-scan) filter=$j-exploit; retries=5;; slow-scan) retries=100; window=3600;; esac
            printf '\n[%s-%s]\nenabled = %s\nfilter = nginxcaddyjail-%s\n' "$j" "$kind" "$enabled" "$filter"
            if [[ $j == nginx ]]; then printf 'backend = auto\nlogpath = %s\n' "$nginx_log"
            else printf 'backend = polling\nlogpath = %s\n' "$caddy_log"; fi
            printf 'banaction = nginxcaddyjail[name=%s-%s]\naction = nginxcaddyjail[name=%s-%s]\n' "$j" "$kind" "$j" "$kind"
            printf 'findtime = %s\nmaxretry = %s\nbantime = 1h\nbantime.increment = true\nbantime.factor = 4\nbantime.maxtime = 24h\nbantime.rndtime = 0\nbantime.overalljails = false\nusedns = no\n' "$window" "$retries"
        done
    done
} > "$T/jail"
cat > "$T/$SETUNIT" <<EOF
$MARK
[Unit]
Description=Create NginxCaddyJail ipsets before firewall
DefaultDependencies=no
After=local-fs.target
Before=network-pre.target ufw.service netfilter-persistent.service fail2ban.service shutdown.target
Conflicts=shutdown.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$H sets
[Install]
WantedBy=multi-user.target
EOF
cat > "$T/$RULEUNIT" <<EOF
$MARK
[Unit]
Description=Ensure NginxCaddyJail RAW protection
Requires=$SETUNIT
After=$SETUNIT ufw.service netfilter-persistent.service
Before=fail2ban.service
[Service]
Type=oneshot
ExecStart=$H repair
TimeoutStartSec=180
[Install]
WantedBy=multi-user.target
EOF
cat > "$T/$TIMER" <<EOF
$MARK
[Unit]
Description=Check NginxCaddyJail protection every two minutes
[Timer]
OnBootSec=2min
OnUnitInactiveSec=2min
AccuracySec=10s
Unit=$RULEUNIT
[Install]
WantedBy=timers.target
EOF
cat > "$T/dropin" <<EOF
$MARK
[Unit]
Wants=$SETUNIT $RULEUNIT
After=$SETUNIT $RULEUNIT
EOF
bash -n "$T/ctl" || die 'Синтаксис helper.'
# Перед включением jail проверяем фильтры установленной утилитой fail2ban-regex.
match_count(){ local o; local sample=$1 filter=$2; shift 2; o=$(timeout 60 fail2ban-regex --usedns=no "$@" "$sample" "$filter" 2>&1) || { printf '%s\n' "$o" >&2; return 1; }; awk '/^Failregex: [0-9]+ total/{print $2; found=1;exit} END{if(!found)exit 1}' <<< "$o"; }
ndate=$(date '+%d/%b/%Y:%H:%M:%S %z'); ts=$(date +%s)
for status in 200 301 400 401 403 404 405 413 414 429 431 444 494; do printf '192.0.2.10 - - [%s] "PUT /test HTTP/1.1" %s 0 "-" "test"\n' "$ndate" "$status"; done > "$T/nginx.fixture"
printf '2001:db8::1 - - [%s] "GET /test HTTP/1.1" 404 0 "-" "test"\n' "$ndate" >> "$T/nginx.fixture"
for status in 200 301 400 401 403 404 405 413 414 429 431 444 494; do printf '{"level":"info","ts":%s.123,"logger":"http.log.access.log0","msg":"handled request","request":{"remote_ip":"192.0.2.10","remote_port":"1234","client_ip":"192.0.2.10","proto":"HTTP/2.0","headers":{"User-Agent":["fake \\"status\\":404"]}},"bytes_read":0,"user_id":"","duration":0.01,"size":0,"status":%s}\n' "$ts" "$status"; done > "$T/caddy.fixture"
printf '{"level":"info","ts":%s.123,"logger":"http.log.access.log0","msg":"handled request","request":{"remote_ip":"2001:db8::1","remote_port":"1234","client_ip":"2001:db8::1","proto":"HTTP/2.0"},"bytes_read":0,"user_id":"","duration":0.01,"size":0,"status":404}\n' "$ts" >> "$T/caddy.fixture"
printf '{"level":"info","ts":%s.123,"logger":"http.log.access.log0","msg":"handled request","request":{"remote_ip":"192.0.2.10","remote_port":"1234","client_ip":"192.0.2.11","proto":"HTTP/2.0"},"bytes_read":0,"user_id":"","duration":0.01,"size":0,"status":404}\n' "$ts" >> "$T/caddy.fixture"
# fail2ban-regex принимает полный путь к конфигурации с расширением .conf.
cp "$T/nginx" "$T/nginx.conf"; cp "$T/caddy" "$T/caddy.conf"
[[ $(match_count "$T/nginx.fixture" "$T/nginx.conf") == 12 ]] || die 'Nginx: тест фильтра не пройден.'
# Проверяем файловый datepattern на строках разной длины и метках времени высокой точности.
awk '{sub(/\.123,/,".123456789,"); print; print "x"}' "$T/caddy.fixture" > "$T/caddy.file.fixture"
[[ $(match_count "$T/caddy.file.fixture" "$T/caddy.conf") == 12 ]] || die 'Caddy: тест файлового фильтра не пройден.'
cp "$T/nginx-exploit" "$T/nginx-exploit.conf"; cp "$T/caddy-exploit" "$T/caddy-exploit.conf"
for uri in /.env /.git/config /wp-login.php /phpmyadmin/index.php /a/../secret /a/%2e%2e/secret /mon.html '/sub/token?next=/.env' /.environment; do
    printf '192.0.2.10 - - [%s] "GET %s HTTP/1.1" 302 0 "-" "test"\n' "$ndate" "$uri"
done > "$T/nginx-exploit.fixture"
for uri in /.env /.git/config /wp-login.php /phpmyadmin/index.php /a/../secret /a/%2e%2e/secret /mon.html '/sub/token?next=/.env' /.environment; do
    printf '{"level":"info","ts":%s.123,"logger":"http.log.access.log0","msg":"handled request","request":{"remote_ip":"192.0.2.10","remote_port":"1234","client_ip":"192.0.2.10","proto":"HTTP/2.0","method":"GET","host":"test.example","uri":"%s","headers":{"User-Agent":["/.env"]}},"bytes_read":0,"user_id":"","duration":0.01,"size":0,"status":302}\n' "$ts" "$uri"
done > "$T/caddy-exploit.fixture"
[[ $(match_count "$T/nginx-exploit.fixture" "$T/nginx-exploit.conf") == 6 ]] || die 'Nginx: тест фильтра сканеров не пройден.'
[[ $(match_count "$T/caddy-exploit.fixture" "$T/caddy-exploit.conf") == 6 ]] || die 'Caddy: тест фильтра сканеров не пройден.'
for j in nginx caddy; do
    [[ $j != nginx || $choice != 2 ]] && [[ $j != caddy || $choice != 1 ]] || continue
    if [[ $j == nginx ]]; then
        tail -n 1000 "$nginx_log" > "$T/sample"
    else
        tail -n 1000 "$caddy_log" > "$T/sample" || die 'Ошибка чтения access.log Caddy.'
    fi
    sed 's/(?:400|401|403|404|405|413|414|429|431|444|494)/[1-5][0-9]{2}/g' "$T/$j.conf" > "$T/diagnostic.conf"
    n=$(match_count "$T/sample" "$T/diagnostic.conf") || die "Не удалось проверить реальные логи $j."
    if [[ $n == 0 ]]; then
        warn "$j: не найдено ни одной строки стандартного access.log с прямым IP. Проверьте формат и включение логирования."
        yes 'Продолжить несмотря на отсутствие подтверждённых записей?' || die 'Отменено.'
    else ok "$j: формат подтверждён ($n записей из выборки)."; fi
done
# Только теперь устанавливаем конфигурацию. Не удерживаем рабочую блокировку при fail2ban-client reload.
changed=1; systemctl stop "$TIMER" 2>/dev/null || :
exec 7>/run/lock/nginxcaddyjail-runtime.lock; flock -w 60 7 || die 'Runtime busy.'
atomic "$T/config" "$D/config" 0600; atomic "$T/ctl" "$H" 0755
flock -u 7
atomic "$T/jail" "$J" 0644; atomic "$T/action" "$A" 0644; atomic "$T/nginx" "$N" 0644; atomic "$T/caddy" "$C" 0644; atomic "$T/nginx-exploit" "$NS" 0644; atomic "$T/caddy-exploit" "$CS" 0644
atomic "$T/$SETUNIT" "$U/$SETUNIT" 0644; atomic "$T/$RULEUNIT" "$U/$RULEUNIT" 0644; atomic "$T/$TIMER" "$U/$TIMER" 0644; atomic "$T/dropin" "$DROPIN" 0644
ensure_sshd_jail(){
    local file="$F/jail.local" mode=0644 i
    safe_file "$file" || die "Небезопасный файл: $file"
    if [[ -f $file ]]; then
        if grep -Eq '^[[:space:]]*\[sshd\][[:space:]]*([#;].*)?$' "$file"; then
            return 0
        elif [[ $? != 1 ]]; then
            die "Не удалось прочитать $file"
        fi
        mode=$(stat -c %a "$file")
        cp -- "$file" "$T/jail.local"
    else
        : > "$T/jail.local"
    fi
    if [[ -s $T/jail.local ]]; then printf '\n\n' >> "$T/jail.local"; fi
    printf '[sshd]\nenabled = true\nbackend = systemd\n' >> "$T/jail.local"
    i=${#paths[@]}
    if [[ -f $file ]]; then cp -a -- "$file" "$B/file.$i"; fi
    printf '%s\t%s\n' "$i" "$file" >> "$B/manifest"
    paths+=("$file")
    atomic "$T/jail.local" "$file" "$mode" || die "Не удалось обновить $file"
}
ensure_sshd_jail
run_with_progress 'Проверка Fail2Ban' fail2ban-client -t || die 'Конфигурация Fail2Ban не прошла проверку.'
fail2ban-client -d > "$T/f2b.dump" || die 'Не удалось прочитать итоговую конфигурацию.'
# Проверяем только собственный jail и action; глобальные исключения Fail2Ban не изменяем.
for j in nginx-any-request caddy-any-request nginx-exploit-scan caddy-exploit-scan nginx-slow-scan caddy-slow-scan; do
    [[ $j != nginx-* || $choice != 2 ]] && [[ $j != caddy-* || $choice != 1 ]] || continue
    grep -Fq "['start', '$j']" "$T/f2b.dump" || die "Jail $j пропущен итоговой конфигурацией."
    grep -Fq "['set', '$j', 'addaction', 'nginxcaddyjail']" "$T/f2b.dump" || die "Action $j перекрыт сторонней конфигурацией."
done
# Fail2Ban 0.11 может выводить время в секундах или в исходном формате длительности (1d).
db_age=$(sed -nE "s/^\\['set', 'dbpurgeage', '?([0-9]+[smhdw]?)'?\\].*/\\1/p" "$T/f2b.dump" | head -1)
[[ $db_age =~ ^([0-9]{1,10})([smhdw]?)$ ]] || die 'Не удалось определить dbpurgeage. Проверьте fail2ban.local.'
n=${BASH_REMATCH[1]}; unit=${BASH_REMATCH[2]}; mult=1
case $unit in m) mult=60;; h) mult=3600;; d) mult=86400;; w) mult=604800;; esac
((10#$n * mult >= 86400)) || die 'Fail2Ban: dbpurgeage должен быть >= 86400 секунд. Проверьте fail2ban.local.'
if ! grep -Eq "^\\['set', 'dbfile', '/[^']+'\\]" "$T/f2b.dump"; then die 'Fail2Ban SQLite отключён/непостоянен или путь не подтверждён.'; fi
systemd-analyze verify "$U/$SETUNIT" "$U/$RULEUNIT" "$U/$TIMER" || die 'Ошибка юнитов.'
run_with_progress 'Обновление systemd' systemctl daemon-reload
live_changed=1; "$H" ensure || die 'Не удалось применить RAW/ipset.'
if systemctl is-active --quiet fail2ban.service; then run_with_progress 'Перезагрузка Fail2Ban' fail2ban-client reload || die 'Reload Fail2Ban не выполнен.'; else run_with_progress 'Запуск Fail2Ban' systemctl start fail2ban.service || die 'Fail2Ban не запустился.'; fi
for ((i=0;i<20;i++)); do fail2ban-client ping >/dev/null 2>&1 && break; sleep 1; done
fail2ban-client ping >/dev/null 2>&1 || die 'Fail2Ban не отвечает.'
# Читаем фактически используемый action, а не только вывод объединённой конфигурации.
# Сохраняем вывод перед поиском совпадений, чтобы избежать SIGPIPE от grep -q при pipefail.
jail_action_matches(){
    local jail=$1
    if ! JAIL_ACTIONS=$(fail2ban-client get "$jail" actions 2>&1); then return 1; fi
    grep -Eq '(^|[[:space:],])nginxcaddyjail([[:space:],]|$)' <<< "$JAIL_ACTIONS"
}
ensure_jail_action(){
    local jail=$1 i
    if jail_action_matches "$jail"; then return 0; fi
    warn "Jail $jail: после reload текущий action: ${JAIL_ACTIONS:-<пусто>}. Перезапускаю только этот jail."
    restarted_jails+=("$jail")
    if ! fail2ban-client reload --restart "$jail"; then return 1; fi
    for ((i=0;i<10;i++)); do
        if jail_action_matches "$jail"; then return 0; fi
        sleep 1
    done
    warn "Jail $jail: фактический вывод get actions: ${JAIL_ACTIONS:-<пусто>}."
    return 1
}
ncj_setname(){ local kind; case "$1" in
    nginx-any-request|caddy-any-request) kind=${1%%-*};;
    nginx-exploit-scan|caddy-exploit-scan) kind=${1%%-*}_exploit;;
    nginx-slow-scan|caddy-slow-scan) kind=${1%%-*}_slow;;
    *) return 1;;
    esac
    printf 'nginxcaddyjail_%s_v%s' "$kind" "$2"
}
for j in nginx-any-request caddy-any-request nginx-exploit-scan caddy-exploit-scan nginx-slow-scan caddy-slow-scan; do
    if [[ $j == nginx-* && $choice == 2 || $j == caddy-* && $choice == 1 ]]; then
        if fail2ban-client status "$j" >/dev/null 2>&1; then die "Jail $j остался включённым (сторонний override)."; fi; continue
    fi
    fail2ban-client status "$j" >/dev/null || die "Jail $j не запущен."
    # При переходе на файловый backend перезапускаем только соответствующий jail.
    if [[ $j == caddy-any-request ]] && { (( !caddy_was_file )) || ! caddy_logpath_matches; }; then
        restarted_jails+=("$j")
        fail2ban-client reload --restart "$j" || die 'Не удалось переключить источник логов Caddy.'
    fi
    if [[ $j == caddy-* ]]; then
        caddy_logpath_matches "$j" || die 'Caddy jail не читает требуемый access.log.'
    fi
    # Старые версии Fail2Ban могут сохранять прежний action после обычного reload.
    # Повторяем операцию только для этого jail, сохраняя баны из базы (не используем --unban).
    if ! ensure_jail_action "$j"; then die "Jail $j не применил action nginxcaddyjail; см. диагностику выше."; fi
    ips=$(fail2ban-client get "$j" banip) || die "Не удалось получить баны $j"
    missing=0; for p in $ips; do [[ $p =~ ^[0-9A-Fa-f:.]+$ ]] || die 'Неожиданный вывод banip.'; ver=4; [[ $p != *:* ]] || ver=6; s=$(ncj_setname "$j" "$ver"); ipset test "$s" "$p" >/dev/null 2>&1 || missing=1; done
    if ((missing)); then restarted_jails+=("$j"); fail2ban-client reload --restart "$j" || die "Не удалось восстановить баны $j"; ips=$(fail2ban-client get "$j" banip) || die 'Ошибка banip'; for p in $ips; do ver=4; [[ $p != *:* ]] || ver=6; ipset test "$(ncj_setname "$j" "$ver")" "$p" >/dev/null 2>&1 || die "Бан $p не восстановлен."; done; fi
done
run_with_progress 'Включение служб' systemctl enable "$SETUNIT" "$RULEUNIT" fail2ban.service || die 'Не удалось включить автозапуск.'
run_with_progress 'Запуск службы наборов' systemctl start "$SETUNIT"; run_with_progress 'Запуск службы правил' systemctl start "$RULEUNIT"
run_with_progress 'Запуск таймера' systemctl enable --now "$TIMER" || die 'Не удалось включить таймер.'
systemctl is-enabled --quiet "$SETUNIT" && systemctl is-enabled --quiet "$RULEUNIT" && systemctl is-enabled --quiet fail2ban.service && systemctl is-enabled --quiet "$TIMER" && systemctl is-active --quiet "$TIMER" && systemctl is-active --quiet fail2ban.service || die 'Автозапуск не подтверждён.'
"$H" ensure || die 'Итоговая проверка RAW не пройдена.'
committed=1
retire_bad_ips "$B/retire-bad-ips" || die 'Новая защита работает, но удаление bad_ips не завершено. Проверьте ссылки и повторите обновление.'
ok 'NginxCaddyJail успешно настроен.'
rm -rf --one-file-system -- "$B" || die 'Не удалось удалить временную копию миграции.'
info 'Проверка: fail2ban-client status; iptables -t raw -S NCJ-WEB-GUARD; ip6tables -t raw -S NCJ-WEB-GUARD'
info "Таймер: systemctl list-timers $TIMER"
if [[ $choice != 1 ]]; then info "Источник Caddy: $caddy_log"; fi
