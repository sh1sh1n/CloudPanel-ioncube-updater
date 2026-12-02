#!/usr/bin/env bash

# Re-run under bash if started as `sh script.sh`
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi

# ionCube Loader updater installer for Debian/Ubuntu with CloudPanel.
set -Eeuo pipefail
umask 022
[[ $EUID -eq 0 ]] || { echo 'Run as root: sudo bash install-ioncube-updater.sh' >&2; exit 1; }
case "${1:-}" in ''|--no-timer) ;; *) echo "Usage: $0 [--no-timer]" >&2; exit 2;; esac
for cmd in curl python3 timeout dpkg systemctl; do
    command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd" >&2; exit 1; }
done
[[ -d /run/systemd/system ]] || { echo 'systemd is not running' >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

cat > "$work/ioncube-update" <<'UPDATER'
#!/usr/bin/env bash
# Replaces existing ionCube Loader binaries with newer official ones, per PHP version.
set -Eeuo pipefail
export LC_ALL=C
umask 022
shopt -s nullglob

[[ $EUID -eq 0 ]] || { echo 'Run as root: sudo ioncube-update' >&2; exit 2; }
DRY=0
case "$*" in --dry-run) DRY=1;; '') ;; *) echo 'Usage: ioncube-update [--dry-run]' >&2; exit 2;; esac

# Hold the same POSIX locks as APT/dpkg for the whole run, so neither a package
# operation nor a second updater can run in parallel.
# IONCUBE_LOCK_WAIT = seconds to wait for them (default 0: skip if busy).
if [[ -z ${_IONCUBE_LOCKED:-} ]]; then
    exec python3 - "$BASH" "$0" "$@" <<'PY'
import errno, fcntl, os, sys, time

def try_lock():
    fds = []
    try:
        for path in ('/var/lib/dpkg/lock-frontend', '/var/lib/dpkg/lock'):
            fds.append(os.open(path, os.O_RDWR | os.O_CREAT, 0o640))
            fcntl.lockf(fds[-1], fcntl.LOCK_EX | fcntl.LOCK_NB)
        return fds
    except OSError as e:
        for fd in fds:            # never sit on lock-frontend while waiting
            os.close(fd)
        if e.errno in (errno.EAGAIN, errno.EACCES):
            return None
        raise

deadline = time.monotonic() + int(os.environ.get('IONCUBE_LOCK_WAIT', '0'))
while True:
    fds = try_lock()
    if fds:
        break
    if time.monotonic() >= deadline:
        print('APT/dpkg is busy; skipped', flush=True)
        sys.exit(0)
    time.sleep(5)
for fd in fds:
    os.set_inheritable(fd, True)  # POSIX locks survive exec() of the same process
os.environ['_IONCUBE_LOCKED'] = '1'
os.execv(sys.argv[1], sys.argv[1:])
PY
fi
unset _IONCUBE_LOCKED

log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
note() { log "PHP $ver: $*"; }    # $ver comes from update_php (dynamic scope)
trap 'log "ERROR line $LINENO: $BASH_COMMAND"' ERR

arch=$(dpkg --print-architecture)
case "$arch" in
    amd64) platform=lin_x86-64;;
    arm64) platform=lin_aarch64;;
    i386)  platform=lin_x86;;
    armhf) platform=lin_armv7l;;
    *) log "Unsupported architecture: $arch"; exit 1;;
esac

TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
url=https://downloads.ioncube.com/loader_downloads/ioncube_loaders_$platform.tar.gz
log "Downloading $url (dry-run=$DRY)"
curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 120 \
    --retry 2 --max-filesize 268435456 -o "$TMP/archive.tar.gz" "$url"

# Extract only regular files ioncube/ioncube_loader_lin_X.Y.so (no links, paths or _ts builds).
python3 - "$TMP" <<'PY'
import pathlib, re, shutil, sys, tarfile
root = pathlib.Path(sys.argv[1])
found = 0
with tarfile.open(root / 'archive.tar.gz', 'r:gz') as tar:
    for m in tar:
        hit = re.fullmatch(r'(?:\./)?ioncube/(ioncube_loader_lin_\d+\.\d+\.so)', m.name)
        if not (hit and m.isfile()):
            continue
        if m.size > 100 << 20:
            sys.exit(f'{m.name}: unexpected size {m.size}')
        with tar.extractfile(m) as src, (root / hit[1]).open('xb') as dst:
            shutil.copyfileobj(src, dst)
        found += 1
if not found:
    sys.exit('No loaders found in archive (layout changed?)')
PY

# Prints the version reported by the loader; fails if it does not load cleanly.
loader_version() {
    local v
    v=$(timeout 20 "$1" -n -d display_errors=stderr -d "zend_extension=$2" \
        -r 'echo function_exists("ioncube_loader_version") ? ioncube_loader_version() : "";') || return 1
    [[ $v =~ ^[0-9]+(\.[0-9]+)+$ ]] && echo "$v"
}

# php-fpm -t can exit 0 even when an extension failed to load, so inspect its output.
fpm_ok() {
    local out
    if out=$(timeout 30 "$1" -t 2>&1) &&
       ! grep -Eqi 'failed loading|unable to load|cannot load|already loaded|fatal error|segmentation fault' <<< "$out"; then
        return 0
    fi
    log "$out"; return 1
}

fpm_loads_ioncube() {
    local mods
    mods=$(timeout 30 "$1" -m 2>/dev/null) && [[ ${mods,,} == *ioncube* ]]
}

reload_fpm() { systemctl reload "$1" && sleep 2 && systemctl -q is-active "$1"; }

# Updates one PHP version. Called as `update_php ... || failed=1`, so errexit is
# off inside: every step that matters is checked explicitly.
update_php() {
    local ver=$1 php=$2 dir='' target='' source='' current='' available='' installed='' stage=''
    local fpm=/usr/sbin/php-fpm$1 service=php$1-fpm.service reload=0

    dir=$("$php" -n -r 'echo ini_get("extension_dir");') || true
    [[ $dir =~ ^/usr/lib/php/[0-9]+$ && -d $dir ]] || { note "unexpected extension dir '$dir'"; return 1; }

    target=$dir/ioncube_loader_lin_$ver.so
    [[ -e $target || -L $target ]] || target=$dir/ioncube_loader.so
    [[ -e $target || -L $target ]] || { note 'no loader installed; skipped'; return 0; }
    [[ -f $target && ! -L $target ]] || { note "unsafe target $target; skipped"; return 1; }
    source=$TMP/ioncube_loader_lin_$ver.so
    [[ -f $source ]] || { note 'not in archive; skipped'; return 0; }

    current=$(loader_version "$php" "$target")   || { note 'installed loader fails to load'; return 1; }
    available=$(loader_version "$php" "$source") || { note 'downloaded loader fails to load'; return 1; }
    if ! dpkg --compare-versions "$available" gt "$current"; then
        note "up to date ($current, archive $available)"; return 0
    fi
    note "$current -> $available"
    if (( DRY )); then return 0; fi

    if [[ -x $fpm ]]; then
        fpm_ok "$fpm" || { note 'FPM config test fails before update; skipped'; return 1; }
        if systemctl -q is-active "$service" && fpm_loads_ioncube "$fpm"; then reload=1; fi
    fi

    # Stage on the same filesystem, keep one previous copy as .bak, swap atomically.
    stage=$(mktemp -d "$dir/.ioncube-update.XXXXXX") || return 1
    if ! { cp -a -- "$target" "$stage/bak" &&
           install -m 0644 -- "$source" "$stage/new" &&
           mv -fT -- "$stage/bak" "$target.bak" &&
           mv -fT -- "$stage/new" "$target"; }; then
        note 'replacement failed'; rm -rf -- "$stage"; return 1
    fi

    if installed=$(loader_version "$php" "$target") && [[ $installed == "$available" ]] &&
       { [[ ! -x $fpm ]] || fpm_ok "$fpm"; } && { (( ! reload )) || reload_fpm "$service"; }; then
        rm -rf -- "$stage"; note "updated to $available"; return 0
    fi

    note 'validation failed; rolling back'
    if ! { cp -a -- "$target.bak" "$stage/old" && mv -fT -- "$stage/old" "$target"; }; then
        note "CRITICAL: rollback failed; previous loader is $target.bak"; exit 1
    fi
    rm -rf -- "$stage"
    if (( reload )); then systemctl reload-or-restart "$service" || note "CRITICAL: $service did not recover"; fi
    return 1
}

failed=0
for php in /usr/bin/php[0-9]*; do
    [[ $php =~ ^/usr/bin/php([0-9]+\.[0-9]+)$ && -x $php ]] || continue
    update_php "${BASH_REMATCH[1]}" "$php" || failed=1
done
log "Finished (status=$failed)"
exit "$failed"
UPDATER

cat > "$work/ioncube-update.service" <<'UNIT'
[Unit]
Description=Update installed ionCube Loader binaries
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
# The APT hook starts this while APT still holds its lock: wait for APT to finish.
Environment=IONCUBE_LOCK_WAIT=3600
ExecStart=/usr/local/sbin/ioncube-update
TimeoutStartSec=90min
ProtectSystem=full
ReadWritePaths=-/usr/lib/php
ProtectHome=yes
PrivateTmp=yes
NoNewPrivileges=yes
UNIT

cat > "$work/ioncube-update.timer" <<'UNIT'
[Unit]
Description=Daily ionCube Loader update check

[Timer]
OnCalendar=*-*-* 04:17
RandomizedDelaySec=15min
Persistent=true

[Install]
WantedBy=timers.target
UNIT

cat > "$work/99zz-ioncube-update" <<'APT'
DPkg::Post-Invoke { "systemctl start --no-block ioncube-update.service >/dev/null 2>&1 || true"; };
APT

bash -n "$work/ioncube-update"

# Back up files from a previous installation, including the legacy cron/logrotate setup.
backup=/var/backups/ioncube-updater.$(date +%Y%m%d-%H%M%S)
for f in /usr/local/sbin/ioncube-update /etc/apt/apt.conf.d/99zz-ioncube-update \
         /etc/systemd/system/ioncube-update.{service,timer} \
         /etc/cron.d/ioncube-update /etc/logrotate.d/ioncube-update; do
    [[ -e $f || -L $f ]] || continue
    install -d -m 0700 "$backup"
    cp -a --parents -- "$f" "$backup"
done
rm -f /etc/cron.d/ioncube-update /etc/logrotate.d/ioncube-update

install -m 0755 "$work/ioncube-update" /usr/local/sbin/ioncube-update
install -m 0644 "$work/ioncube-update.service" "$work/ioncube-update.timer" /etc/systemd/system/
systemctl daemon-reload
if [[ ${1:-} == --no-timer ]]; then
    systemctl disable --now ioncube-update.timer 2>/dev/null || true
else
    systemctl enable --now ioncube-update.timer
fi
# Install the hook last, so it never points at a unit that does not exist yet.
install -m 0644 "$work/99zz-ioncube-update" /etc/apt/apt.conf.d/99zz-ioncube-update

if [[ -d $backup ]]; then echo "Previous files saved to $backup"; fi
cat <<'EOF'
Installed.
  Check:   sudo ioncube-update --dry-run
  Update:  sudo ioncube-update
  Logs:    journalctl -u ioncube-update
  Timer:   systemctl list-timers ioncube-update.timer
EOF
