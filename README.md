# ionCube Loader Auto-Updater for CloudPanel

A Bash-based installer and updater for keeping existing ionCube Loader binaries current on Ubuntu servers running CloudPanel. It downloads the official ionCube archive, discovers installed PHP versions, tests compatible loaders, and replaces outdated binaries in their original locations.

No PHP configuration changes, additional PHP repositories, or `dpkg-divert` rules are required.

## Compatibility

The primary target is Ubuntu 26.04 LTS with CloudPanel 2.5.4 and multiple PHP-FPM versions. The earlier standalone updater was successfully used on this configuration; the bundled installer and its additional safeguards have not been integration-tested on every supported platform.

Other Ubuntu or Debian releases may work if they use the same PHP directory layout, APT/dpkg and systemd. Alpine Linux is not supported as a complete installation target, despite the archive-selection logic recognising x86-64 musl.

The updater discovers PHP versions dynamically; it does not assume that any particular PHP release is installed or that ionCube still publishes a loader for it.

## Requirements

- Root access (`sudo`).
- APT/dpkg, systemd, Bash, Python 3 (3.9 or newer), curl, tar, util-linux (`flock`), GNU coreutils, and logrotate.
- A working HTTPS connection to `downloads.ioncube.com`, including trusted CA certificates.
- Versioned PHP CLI binaries under `/usr/bin/` and numeric extension directories under `/usr/lib/php/`.
- PHP-FPM services named `phpX.Y-fpm.service` for automatic service reloads.
- An active cron service for optional daily updates.

On Ubuntu, missing utilities can generally be installed with:

```sh
sudo apt install bash python3 curl tar util-linux coreutils logrotate ca-certificates cron
```

## Installation

Download `install-ioncube-updater.sh` from this repository, review its contents, and run it from the download directory:

```sh
sudo bash install-ioncube-updater.sh
```

To install only the APT integration, without a daily cron job:

```sh
sudo bash install-ioncube-updater.sh --no-cron
```

The installer checks required commands, validates the generated Bash updater, backs up any existing managed configuration files, and installs the new files. It does **not** download or replace PHP extensions during installation.

Run an initial check and, after reviewing the output, apply updates:

```sh
sudo ioncube-update --dry-run
sudo ioncube-update
```

The dry run downloads and tests the archive but does not replace installed libraries or reload services. Manual runs write to the terminal; APT and cron runs append to the log file.

## Installed files and paths

| Path | Purpose | Mode |
| --- | --- | --- |
| `/usr/local/sbin/ioncube-update` | Main updater | `0755` |
| `/etc/apt/apt.conf.d/99zz-ioncube-update` | APT post-dpkg hook | `0644` |
| `/etc/cron.d/ioncube-update` | Optional daily scheduled run | `0644` |
| `/etc/logrotate.d/ioncube-update` | Log rotation configuration | `0644` |
| `/var/log/ioncube-update.log` | Automatic update log | `0640` |
| `/run/lock/ioncube-update.lock` | Runtime updater lock | Runtime-generated |
| `/var/backups/ioncube-updater.XXXXXX/` | Installation-time configuration backup | Private temporary-directory permissions |

Installed files are owned by `root:root`. The installer can be run again to upgrade the automation or change its scheduling. Each installation creates a separate backup directory and prints its location. Existing files are copied into that directory with their original paths preserved. `--no-cron` also removes the managed cron file if it already exists.

## Official download source

All loader binaries originate from the official [ionCube Loader Downloads](https://www.ioncube.com/loaders.php) distribution site. The updater constructs the URL using the detected architecture and libc:

```text
https://downloads.ioncube.com/loader_downloads/ioncube_loaders_<platform>.tar.gz
```

| Architecture | libc | Official archive |
| --- | --- | --- |
| x86-64 (`x86_64`) | glibc | [ioncube_loaders_lin_x86-64.tar.gz](https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin_x86-64.tar.gz) |
| x86 (i386–i686) | glibc | [ioncube_loaders_lin_x86.tar.gz](https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin_x86.tar.gz) |
| ARM64 (`aarch64`) | glibc | [ioncube_loaders_lin_aarch64.tar.gz](https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin_aarch64.tar.gz) |
| ARMv7 (`armv7l`) | glibc | [ioncube_loaders_lin_armv7l.tar.gz](https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin_armv7l.tar.gz) |
| x86-64 | musl | [ioncube_loaders_lin-musl_x86-64.tar.gz](https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin-musl_x86-64.tar.gz) |

Architecture is detected using `uname -m`; libc is checked using `getconf GNU_LIBC_VERSION` and, when necessary, `ldd --version`. Unsupported combinations are rejected.

The archive is downloaded once per invocation into a private temporary directory created by `mktemp -d`. HTTPS is required for both the initial request and redirects, with normal TLS certificate validation and bounded download timeouts. Python extracts only regular files matching `ioncube/ioncube_loader_lin_X.Y.so`, with a 100 MiB per-file size limit. Archive links and unrelated entries are not extracted. Thread-safe (`_ts`) loaders are not selected.

The archive URL is not version-pinned. The actual version of each loader is queried by loading it into the corresponding PHP interpreter and calling `ioncube_loader_version()`. An archive release number is not assumed to apply to every PHP version.

## PHP discovery and library locations

The updater enumerates executable files matching `/usr/bin/phpX.Y` and obtains the extension directory from each interpreter:

```sh
php8.4 -n -r 'echo ini_get("extension_dir"), PHP_EOL;'
```

Only existing directories matching `/usr/lib/php/<numeric ABI>` are accepted. It looks for `ioncube_loader_lin_X.Y.so` first and falls back to `ioncube_loader.so` if the versioned file does not exist. Symbolic-link targets are skipped rather than replaced.

The following paths are examples from the reference CloudPanel installation, not hard-coded mappings:

| PHP | CLI binary | Extension directory | Loader filename observed |
| --- | --- | --- | --- |
| 7.1 | `/usr/bin/php7.1` | `/usr/lib/php/20160303/` | `ioncube_loader_lin_7.1.so` |
| 7.2 | `/usr/bin/php7.2` | `/usr/lib/php/20170718/` | `ioncube_loader_lin_7.2.so` |
| 7.3 | `/usr/bin/php7.3` | `/usr/lib/php/20180731/` | `ioncube_loader_lin_7.3.so` |
| 7.4 | `/usr/bin/php7.4` | `/usr/lib/php/20190902/` | `ioncube_loader_lin_7.4.so` |
| 8.0 | `/usr/bin/php8.0` | `/usr/lib/php/20200930/` | Not installed; skipped |
| 8.1 | `/usr/bin/php8.1` | `/usr/lib/php/20210902/` | `ioncube_loader.so` |
| 8.2 | `/usr/bin/php8.2` | `/usr/lib/php/20220829/` | `ioncube_loader_lin_8.2.so` |
| 8.3 | `/usr/bin/php8.3` | `/usr/lib/php/20230831/` | `ioncube_loader_lin_8.3.so` |
| 8.4 | `/usr/bin/php8.4` | `/usr/lib/php/20240924/` | `ioncube_loader_lin_8.4.so` |
| 8.5 | `/usr/bin/php8.5` | `/usr/lib/php/20250925/` | `ioncube_loader_lin_8.5.so` |

PHP configuration files are left untouched, including `/etc/php/X.Y/cli/php.ini`, `/etc/php/X.Y/fpm/php.ini`, `/etc/php/X.Y/mods-available/` and the SAPI-specific `conf.d/` directories. Existing disabled loaders are updated but remain disabled. Missing loaders are not installed. If a PHP version is absent from the downloaded archive, it is skipped.

## Update workflow

1. Acquire package-manager locks for manual/cron runs and an updater-specific lock for every run.
2. Detect architecture and libc, download the official archive, and extract matching loader files.
3. Discover PHP installations and existing loader targets.
4. Test the installed and downloaded loaders in isolated CLI processes (`php -n -d zend_extension=...`).
5. Compare actual version numbers using `dpkg --compare-versions`. Equal or older candidates are skipped.
6. For a real update, test the existing PHP-FPM configuration if `/usr/sbin/php-fpmX.Y` exists.
7. Create a staging directory on the target filesystem and save the original file as `<loader>.bak`.
8. Install the new binary with ownership `root:root` and mode `0644`, then atomically replace the target using `mv`.
9. Validate the installed loader and PHP-FPM configuration again.
10. Reload the corresponding service if it was active; wait briefly and check its active state.
11. If validation or reload fails, restore the original binary and attempt to reload or restart the previously active service.
12. Clean up temporary files and continue checking other PHP versions where possible.

Updates are independent per PHP version rather than one server-wide transaction. One previous binary backup is retained per target, overwritten on a subsequent update. A rollback failure is reported explicitly and its recovery files are retained where possible.

## APT integration

`/etc/apt/apt.conf.d/99zz-ioncube-update` contains:

```text
DPkg::Post-Invoke {
    "if [ -x /usr/local/sbin/ioncube-update ]; then /usr/local/sbin/ioncube-update --apt-hook >> /var/log/ioncube-update.log 2>&1 || true; fi";
};
```

This synchronous hook runs after APT invokes dpkg, including typical install, upgrade, full-upgrade, reinstall and removal operations. It may run more than once during an APT transaction. It does not run merely because `apt update` refreshed package lists or an upgrade found nothing to install. Direct `dpkg` operations do not invoke this APT hook.

CloudPanel packages may own and overwrite the original loader binaries. The updater deliberately replaces those same binaries again when a newer compatible official loader is available. No package diversions are used. Consequently, package integrity checks may report locally modified files.

The `|| true` prevents updater failures from becoming APT hook failures. APT still waits for the synchronous updater to finish, including download and validation time. Inspect the update log to detect failures.

## Daily cron and concurrency

By default `/etc/cron.d/ioncube-update` contains:

```cron
17 4 * * * root /usr/local/sbin/ioncube-update >> /var/log/ioncube-update.log 2>&1
```

This runs every day at 04:17 in the server's local timezone. The installer warns if `cron.service` is not active; it does not enable or start cron itself.

Manual and cron invocations acquire non-blocking POSIX record locks on `/var/lib/dpkg/lock-frontend` and `/var/lib/dpkg/lock` through Python `fcntl.lockf`. If either is busy, the run is skipped. These locks are retained across execution of the Bash updater. The internal `--apt-hook` mode bypasses package-manager lock acquisition because it is intended to execute within the APT transaction. All invocations additionally use `flock` on `/run/lock/ioncube-update.lock`.

Do not invoke internal `--apt-hook` or `--locked` modes manually. Do not delete APT/dpkg lock files to force an update.

## Logging and administration

```sh
# Check without changing libraries
sudo ioncube-update --dry-run

# Apply available updates
sudo ioncube-update

# Verify the APT hook
apt-config dump | grep ioncube

# Inspect the daily schedule
cat /etc/cron.d/ioncube-update

# Review or follow automatic update logs
sudo tail -n 50 /var/log/ioncube-update.log
sudo tail -f /var/log/ioncube-update.log

# Check active CLI loader and PHP-FPM configuration (example)
php8.4 -v
sudo /usr/sbin/php-fpm8.4 -t
systemctl status php8.4-fpm.service
```

Logrotate rotates the log weekly, retains four archives, compresses rotated logs, skips missing or empty logs and creates new logs with mode `0640` and owner `root:root`.

The updater returns status `0` for successful runs and normal skips, `1` for detected update failures, and `2` for invalid updater arguments. Other command failures may propagate their own non-zero exit codes. Automatic APT runs suppress the exit status, not the log output.

## Manual recovery

If an application fails after an otherwise successful loader update, first disable automatic updates using the removal commands below (or temporarily move the hook and cron files out of their configuration directories). Ensure that APT and the updater are not running.

Example for PHP 8.4; substitute the correct PHP version, ABI directory and filename for your server:

```sh
sudo bash -c '
set -e
p=/usr/lib/php/20240924/ioncube_loader_lin_8.4.so
stage=$(mktemp -d "$(dirname "$p")/.ioncube-restore.XXXXXX")
cp -a -- "$p.bak" "$stage/old"
mv -fT -- "$stage/old" "$p"
rmdir "$stage"
/usr/sbin/php-fpm8.4 -t
systemctl reload-or-restart php8.4-fpm.service
'
```

Verify application functionality before re-enabling automation. A subsequent updater run may reinstall the newer version. The `.bak` file is only the previous local binary, not necessarily the original package version. To recover a package-provided loader, reinstall the corresponding PHP-FPM package from the configured repository after disabling the updater; this may also trigger other package configuration changes.

## Removal

To remove automation without touching PHP extensions or PHP configuration:

```sh
sudo rm -f /etc/apt/apt.conf.d/99zz-ioncube-update
sudo rm -f /etc/cron.d/ioncube-update
sudo rm -f /etc/logrotate.d/ioncube-update
sudo rm -f /usr/local/sbin/ioncube-update
```

Ensure no updater instance is running before removing it. Logs, installation backups and loader `.bak` files are intentionally retained. Remove those separately only if no longer needed. Uninstalling the automation does not restore older loaders.

## Security and limitations

- The updater executes downloaded native code as root. It relies on the official HTTPS distribution endpoint and TLS validation; there is no independent signature or checksum verification or release pinning.
- The script is intended for trusted, root-managed PHP installations and standard CloudPanel paths. It does not support arbitrary custom extension locations or thread-safe PHP builds.
- Isolated CLI tests, FPM configuration tests and service-state checks cannot guarantee that encoded applications, all FPM pools or live HTTP requests work correctly. Test production applications after upgrades, especially when changing major loader versions.
- Automatic rollback is best-effort for detected validation failures. Abrupt interruption, disk failure or failed service recovery may require manual intervention.
- Inactive services are not started; active services may be reloaded even when their loader is disabled. A reload can affect live traffic.
- The updater does not upgrade PHP itself, enable ionCube, fix OPcache/JIT conflicts, or install missing loaders.
- Availability of loaders for legacy PHP versions depends on ionCube. Updating a loader does not make an end-of-life PHP release secure.
- The architecture table describes implemented archive selection, not a guarantee that all listed platforms have been tested with CloudPanel.

## License

The scripts and documentation in this repository are intended to be released under the [MIT License](LICENSE). The copyright holder should be specified in the accompanying `LICENSE` file before publication.

ionCube Loader is proprietary software distributed separately by ionCube Ltd. Its binaries are downloaded directly from the vendor and are not covered by this repository's MIT license. CloudPanel, PHP and other third-party software retain their respective licenses.

This is an independent utility and is not affiliated with or endorsed by ionCube Ltd. or CloudPanel.
