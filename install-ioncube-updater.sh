#!/usr/bin/env bash
# ionCube updater installer for Ubuntu / Debian with CloudPanel.
set -Eeuo pipefail
export LC_ALL=C
umask 022
[[ $EUID -eq 0 ]] || { echo 'Run as root: sudo bash install-ioncube-updater.sh' >&2; exit 1; }
case "${1:-}" in ''|--no-cron) ;; *) echo "Usage: $0 [--no-cron]" >&2; exit 2;; esac
for cmd in curl tar flock timeout dpkg python3 logrotate systemctl getconf install; do
    command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd" >&2; exit 1; }
done
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/ioncube-update" <<'UPDATER'
#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
umask 022
# Manual/cron runs acquire the same POSIX locks as APT/dpkg.
# APT hook already runs under APT's lock; it must not acquire it again.
if [[ ${1:-} != --apt-hook && ${1:-} != --locked ]]; then
    exec python3 - "$0" "$@" <<'PY'
import os, sys, fcntl
fds = []
try:
    for path in ('/var/lib/dpkg/lock-frontend', '/var/lib/dpkg/lock'):
        fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o640)
        fds.append(fd)
        fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    print('APT/dpkg is busy; ionCube update skipped.', flush=True)
    sys.exit(0)
# POSIX record locks survive exec when descriptors remain open.
for fd in fds:
    os.set_inheritable(fd, True)
os.execv(sys.argv[1], [sys.argv[1], '--locked', *sys.argv[2:]])
PY
fi
mode=$1; shift
DRY=0
case "${1:-}" in --dry-run) DRY=1; shift;; '') ;; *) echo 'Usage: ioncube-update [--dry-run]' >&2; exit 2;; esac
[[ $# -eq 0 && $EUID -eq 0 ]] || exit 2
log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
exec 9>/run/lock/ioncube-update.lock
flock -n 9 || { log 'Another updater is running; skipped'; exit 0; }
case "$(uname -m)" in
    x86_64) platform=lin_x86-64;;
    i386|i486|i586|i686) platform=lin_x86;;
    aarch64) platform=lin_aarch64;;
    armv7l) platform=lin_armv7l;;
    *) log 'Unsupported architecture'; exit 1;;
esac
if ! getconf GNU_LIBC_VERSION >/dev/null 2>&1; then
    libc=$(ldd --version 2>&1 || true)
    if [[ $platform == lin_x86-64 && ${libc,,} == *musl* ]]; then platform=lin-musl_x86-64; else log 'Unsupported libc'; exit 1; fi
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
url="https://downloads.ioncube.com/loader_downloads/ioncube_loaders_${platform}.tar.gz"
log "Checking $url (dry-run=$DRY)"
curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 120 --retry 1 --retry-max-time 150 "$url" -o "$TMP/archive.tar.gz"
# Extract only regular loader files with expected names; no links or paths.
python3 - "$TMP" <<'PY'
import pathlib, re, shutil, sys, tarfile
root = pathlib.Path(sys.argv[1])
with tarfile.open(root / 'archive.tar.gz', 'r:gz') as archive:
    for member in archive:
        name = member.name.removeprefix('./')
        if member.isfile() and re.fullmatch(r'ioncube/ioncube_loader_lin_\d+\.\d+\.so', name):
            if member.size > 100 * 1024 * 1024:
                raise ValueError('Unexpected loader size')
            with archive.extractfile(member) as src, (root / pathlib.Path(name).name).open('xb') as dst:
                shutil.copyfileobj(src, dst)
PY
code='if (!function_exists("ioncube_loader_version")) exit(1); echo ioncube_loader_version();'
loader_version() { timeout 20 "$1" -n -d "zend_extension=$2" -r "$code"; }
valid_version() { [[ $1 =~ ^[0-9]+(\.[0-9]+)+$ ]]; }
# Reject loader startup errors even when PHP exits successfully.
fpm_test() {
    local out
    out=$(timeout 30 "$1" -t 2>&1) || { log "$out"; return 1; }
    if grep -Eqi 'failed loading|unable to load|cannot load|already loaded|fatal error|segmentation fault' <<< "$out"; then log "$out"; return 1; fi
}
failed=0
for php in /usr/bin/php[0-9]*; do
    [[ $php =~ ^/usr/bin/php([0-9]+\.[0-9]+)$ && -x $php ]] || continue
    ver=${BASH_REMATCH[1]}
    if ! dir=$("$php" -n -r 'echo ini_get("extension_dir");'); then failed=1; continue; fi
    [[ $dir =~ ^/usr/lib/php/[0-9]+$ && -d $dir ]] || { log "PHP $ver: unexpected extension directory $dir"; failed=1; continue; }
    source="$TMP/ioncube_loader_lin_${ver}.so"
    target="$dir/ioncube_loader_lin_${ver}.so"
    if [[ ! -e $target && ! -L $target ]]; then target="$dir/ioncube_loader.so"; fi
    if [[ ! -e $target && ! -L $target ]]; then log "PHP $ver: no existing loader; skipped"; continue; fi
    if [[ ! -f $target || -L $target ]]; then log "PHP $ver: unsafe target; skipped"; failed=1; continue; fi
    if [[ ! -f $source ]]; then log "PHP $ver: not in archive; skipped"; continue; fi
    if ! current=$(loader_version "$php" "$target") || ! valid_version "$current"; then log "PHP $ver: current loader test failed"; failed=1; continue; fi
    if ! available=$(loader_version "$php" "$source") || ! valid_version "$available"; then log "PHP $ver: candidate test failed"; failed=1; continue; fi
    if ! dpkg --compare-versions "$available" gt "$current"; then log "PHP $ver: installed=$current available=$available; skipped"; continue; fi
    log "PHP $ver: $current -> $available"
    (( DRY == 0 )) || continue
    fpm="/usr/sbin/php-fpm${ver}"
    service="php${ver}-fpm.service"
    active=0
    if systemctl is-active --quiet "$service"; then active=1; fi
    if [[ -x $fpm ]] && ! fpm_test "$fpm"; then log "PHP $ver: baseline FPM test failed"; failed=1; continue; fi
    # Keep one previous version; use a unique same-filesystem staging directory.
    stage=$(mktemp -d "$dir/.ioncube-update.XXXXXX")
    if ! cp -a -- "$target" "$stage/old" || ! install -o root -g root -m 0644 "$source" "$stage/new" || ! cp -a -- "$stage/old" "$stage/backup" || ! mv -fT -- "$stage/backup" "$target.bak" || ! mv -fT -- "$stage/new" "$target"; then
        log "PHP $ver: staging/replacement failed"; rm -rf -- "$stage"; failed=1; continue
    fi
    ok=1
    if ! installed=$(loader_version "$php" "$target") || [[ $installed != "$available" ]]; then ok=0; fi
    if (( ok )) && [[ -x $fpm ]]; then fpm_test "$fpm" || ok=0; fi
    if (( ok && active )); then
        systemctl reload "$service" || ok=0
        sleep 2
        systemctl is-active --quiet "$service" || ok=0
    fi
    if (( ! ok )); then
        log "PHP $ver: validation failed; rollback"
        if ! mv -fT -- "$stage/old" "$target"; then log "CRITICAL: rollback failed; backup at $target.bak and $stage/old"; exit 1; fi
        if (( active )); then systemctl reload-or-restart "$service" || log "CRITICAL: could not restore $service"; fi
        failed=1
    else
        log "PHP $ver: updated to $available"
    fi
    rm -rf -- "$stage"
done
log "Finished (status=$failed)"
exit "$failed"
UPDATER
cat > "$work/99zz-ioncube-update" <<'APT'
DPkg::Post-Invoke {
    "if [ -x /usr/local/sbin/ioncube-update ]; then /usr/local/sbin/ioncube-update --apt-hook >> /var/log/ioncube-update.log 2>&1 || true; fi";
};
APT
cat > "$work/ioncube-update.cron" <<'CRON'
17 4 * * * root /usr/local/sbin/ioncube-update >> /var/log/ioncube-update.log 2>&1
CRON
cat > "$work/ioncube-update.logrotate" <<'ROTATE'
/var/log/ioncube-update.log {
    weekly
    rotate 4
    compress
    missingok
    notifempty
    create 0640 root root
}
ROTATE
bash -n "$work/ioncube-update"
# Preserve any existing local configuration before replacing it.
backup_dir=$(mktemp -d /var/backups/ioncube-updater.XXXXXX)
for path in /usr/local/sbin/ioncube-update /etc/apt/apt.conf.d/99zz-ioncube-update /etc/cron.d/ioncube-update /etc/logrotate.d/ioncube-update; do
    if [[ -e $path || -L $path ]]; then cp -a --parents -- "$path" "$backup_dir"; fi
done
install -o root -g root -m 0755 "$work/ioncube-update" /usr/local/sbin/ioncube-update
install -o root -g root -m 0644 "$work/99zz-ioncube-update" /etc/apt/apt.conf.d/99zz-ioncube-update
if [[ ${1:-} != --no-cron ]]; then
    install -o root -g root -m 0644 "$work/ioncube-update.cron" /etc/cron.d/ioncube-update
else
    rm -f /etc/cron.d/ioncube-update
fi
install -o root -g root -m 0644 "$work/ioncube-update.logrotate" /etc/logrotate.d/ioncube-update
touch /var/log/ioncube-update.log
chown root:root /var/log/ioncube-update.log
chmod 0640 /var/log/ioncube-update.log
printf '\nInstalled. Previous files (if any): %s\n' "$backup_dir"
printf 'Check: ioncube-update --dry-run\nUpdate: ioncube-update\nLog: tail -n 50 /var/log/ioncube-update.log\n'
if [[ ${1:-} != --no-cron ]] && ! systemctl is-active --quiet cron.service; then echo 'WARNING: cron.service is not active; daily check will not run.'; fi
