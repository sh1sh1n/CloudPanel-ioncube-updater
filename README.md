# ionCube Loader Auto-Updater for CloudPanel

A Bash-based installer and updater for keeping existing ionCube Loader binaries current on Ubuntu servers running CloudPanel. It downloads the official ionCube archive, discovers installed PHP versions, tests compatible loaders, and replaces outdated binaries in their original locations.

No PHP configuration changes, additional PHP repositories, or `dpkg-divert` rules are required.

## Compatibility

The primary target is Ubuntu 26.04 LTS with CloudPanel 2.5.4 and multiple PHP-FPM versions. The earlier standalone updater was successfully used on this configuration; the bundled installer and its additional safeguards have not been integration-tested on every supported platform.

Other Ubuntu or Debian releases may work if they use the same PHP directory layout, APT/dpkg and systemd. Alpine Linux and other non-dpkg systems are not supported.

The updater discovers PHP versions dynamically; it does not assume that any particular PHP release is installed or that ionCube still publishes a loader for it.

## Requirements

- Root access (`sudo`).
- APT/dpkg, systemd (as PID 1), Bash, Python 3.8 or newer, curl and GNU coreutils.
- A working HTTPS connection to `downloads.ioncube.com`, including trusted CA certificates.
- Versioned PHP CLI binaries under `/usr/bin/` and numeric extension directories under `/usr/lib/php/`.
- PHP-FPM services named `phpX.Y-fpm.service` for automatic service reloads.

On Ubuntu, missing utilities can generally be installed with:

```sh
sudo apt install bash python3 curl coreutils ca-certificates
```

## Installation

Download `install-ioncube-updater.sh` from this repository, review its contents, and run it from the download directory:

```sh
sudo bash install-ioncube-updater.sh
```

To install only the APT integration, without the daily timer:

```sh
sudo bash install-ioncube-updater.sh --no-timer
```

The installer checks required commands, validates the generated Bash updater, backs up any existing managed files (including the cron and logrotate files of older versions, which it then removes), installs the systemd units and enables the timer. It does **not** download or replace PHP extensions during installation.

Run an initial check and, after reviewing the output, apply updates:

```sh
sudo ioncube-update --dry-run
sudo ioncube-update
```

The dry run downloads and tests the archive but does not replace installed libraries or reload services. Manual runs write to the terminal; timer and APT-triggered runs log to the systemd journal.

## Installed files and paths

| Path | Purpose | Mode |
| --- | --- | --- |
| `/usr/local/sbin/ioncube-update` | Main updater | `0755` |
| `/etc/systemd/system/ioncube-update.service` | Oneshot service used by the timer and the APT hook | `0644` |
| `/etc/systemd/system/ioncube-update.timer` | Optional daily scheduled run | `0644` |
| `/etc/apt/apt.conf.d/99zz-ioncube-update` | APT post-dpkg hook | `0644` |
| `/var/backups/ioncube-updater.YYYYMMDD-HHMMSS/` | Installation-time backup, created only if there was something to back up | `0700` |

Installed files are owned by `root:root`. The installer can be run again to upgrade the automation or change its scheduling. Each installation creates a separate backup directory and prints its location. Existing files are copied into that directory with their original paths preserved. `--no-timer` disables an existing timer.

## Official download source

All loader binaries originate from the official [ionCube Loader Downloads](https://www.ioncube.com/loaders.php) distribution site. The updater constructs the URL using the detected architecture and libc:

```text
https://downloads.ioncube.com/loader_downloads/ioncube_loaders_<platform>.tar.gz
```

| Architecture | libc | Official archive |
| --- | --- | --- |
| amd64 | glibc | [ioncube_loaders_lin_x86-64.tar.gz](https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin_x86-64.tar.gz) |
| i386 | glibc | [ioncube_loaders_lin_x86.tar.gz](https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin_x86.tar.gz) |
| arm64 | glibc | [ioncube_loaders_lin_aarch64.tar.gz](https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin_aarch64.tar.gz) |
| armhf | glibc | [ioncube_loaders_lin_armv7l.tar.gz](https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin_armv7l.tar.gz) |

The archive is selected by the Debian userland architecture (`dpkg --print-architecture`), not the kernel architecture, so a 32-bit userland on a 64-bit kernel gets the matching loaders. Unsupported architectures are rejected.

The archive is downloaded once per invocation into a private temporary directory created by `mktemp -d`. HTTPS is required for both the initial request and redirects, with normal TLS certificate validation and bounded download timeouts. Python extracts only regular files matching `ioncube/ioncube_loader_lin_X.Y.so`, with a 100 MiB per-file size limit. Archive links and unrelated entries are not extracted. Thread-safe (`_ts`) loaders are not selected. The run fails if the archive contains no matching loaders, so a change in the archive layout is reported instead of silently skipping every PHP version.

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

1. Acquire the APT/dpkg locks for the whole run (this also prevents parallel updater runs).
2. Detect architecture and libc, download the official archive, and extract matching loader files.
3. Discover PHP installations and existing loader targets.
4. Test the installed and downloaded loaders in isolated CLI processes (`php -n -d zend_extension=...`).
5. Compare actual version numbers using `dpkg --compare-versions`. Equal or older candidates are skipped.
6. For a real update, test the existing PHP-FPM configuration if `/usr/sbin/php-fpmX.Y` exists, and check whether the FPM build actually loads ionCube.
7. Create a staging directory on the target filesystem and save the original file as `<loader>.bak`.
8. Install the new binary with ownership `root:root` and mode `0644`, then atomically replace the target using `mv`.
9. Validate the installed loader and PHP-FPM configuration again.
10. Reload the corresponding service only if it was active and loads ionCube; wait briefly and check its active state.
11. If validation or reload fails, restore the original binary and attempt to reload or restart the previously active service.
12. Clean up temporary files and continue checking other PHP versions where possible.

Updates are independent per PHP version rather than one server-wide transaction. One previous binary backup is retained per target, overwritten on a subsequent update. A rollback failure is reported explicitly and its recovery files are retained where possible.

An existing loader that fails to load (for example, a truncated file) is not replaced automatically; the run reports it and exits with status 1. Replace such a file manually.

## APT integration

`/etc/apt/apt.conf.d/99zz-ioncube-update` contains:

```text
DPkg::Post-Invoke { "systemctl start --no-block ioncube-update.service >/dev/null 2>&1 || true"; };
```

The hook only queues the service and returns immediately, so APT is never delayed by downloads or tests. The service waits (up to one hour) for APT to release its lock and then runs once, after the whole transaction. Repeated hook invocations during one transaction merge into the same pending run. Direct `dpkg` operations do not invoke this APT hook.

CloudPanel packages may own and overwrite the original loader binaries. The updater deliberately replaces those same binaries again when a newer compatible official loader is available. No package diversions are used. Consequently, package integrity checks may report locally modified files.

## Daily timer and concurrency

`ioncube-update.timer` starts the service daily at 04:17 server time (with up to 15 minutes of random delay). `Persistent=true` catches up a run missed while the server was off. Note that the server timezone applies; on a UTC server 04:17 is not local night time. To change it, edit `OnCalendar=` and run `systemctl daemon-reload`.

Every run takes non-blocking POSIX record locks on `/var/lib/dpkg/lock-frontend` and `/var/lib/dpkg/lock` (the same locks APT and dpkg use) and holds them until it finishes. Manual runs are skipped if APT/dpkg is busy; service runs wait up to `IONCUBE_LOCK_WAIT` seconds (3600 by default, set in the unit). Because the locks are held for the whole run, two updater instances cannot run at the same time.

The service runs with basic systemd sandboxing: read-only `/usr` and `/etc` except `/usr/lib/php`, private `/tmp`, no access to home directories.

Do not delete APT/dpkg lock files to force an update.

## Logging and administration

```sh
# Check without changing libraries
sudo ioncube-update --dry-run

# Apply available updates
sudo ioncube-update

# Timer and last/next run
systemctl list-timers ioncube-update.timer

# Logs of timer and APT-triggered runs
journalctl -u ioncube-update -n 50
journalctl -u ioncube-update -f

# Verify the APT hook
apt-config dump | grep ioncube

# Check active loader and PHP-FPM configuration (example)
php8.4 -v
sudo /usr/sbin/php-fpm8.4 -t
systemctl status php8.4-fpm.service
```

The updater returns status `0` for successful runs and normal skips, `1` for detected update failures, and `2` for invalid arguments or when not run as root. Other command failures may propagate their own non-zero exit codes. The APT hook never fails APT; check `journalctl -u ioncube-update` for the result.

## Manual recovery

If an application fails after an otherwise successful loader update, first disable automatic updates: `sudo systemctl disable --now ioncube-update.timer` and temporarily move `/etc/apt/apt.conf.d/99zz-ioncube-update` out of that directory. Ensure that APT and the updater are not running.

Example for PHP 8.4; substitute the correct PHP version, ABI directory and filename for your server:

```sh
sudo systemctl disable --now ioncube-update.timer
sudo rm -f /etc/apt/apt.conf.d/99zz-ioncube-update
sudo rm -f /etc/systemd/system/ioncube-update.service /etc/systemd/system/ioncube-update.timer
sudo systemctl daemon-reload
sudo rm -f /usr/local/sbin/ioncube-update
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

Ensure no updater instance is running before removing it. Journal entries, installation backups and loader .bak files are retained. Remove those separately only if no longer needed. Uninstalling the automation does not restore older loaders.

## Security and limitations

- The updater executes downloaded native code as root. It relies on the official HTTPS distribution endpoint and TLS validation; there is no independent signature or checksum verification or release pinning.
- The script is intended for trusted, root-managed PHP installations and standard CloudPanel paths. It does not support arbitrary custom extension locations or thread-safe PHP builds.
- Isolated CLI tests, FPM configuration tests and service-state checks cannot guarantee that encoded applications, all FPM pools or live HTTP requests work correctly. Test production applications after upgrades, especially when changing major loader versions.
- Automatic rollback is best-effort for detected validation failures. Abrupt interruption, disk failure or failed service recovery may require manual intervention.
- Inactive services are not started. Active services are reloaded only when their FPM build loads ionCube; a reload can still affect live traffic.
- The updater does not upgrade PHP itself, enable ionCube, fix OPcache/JIT conflicts, or install missing loaders.
- Availability of loaders for legacy PHP versions depends on ionCube. Updating a loader does not make an end-of-life PHP release secure.
- The architecture table describes implemented archive selection, not a guarantee that all listed platforms have been tested with CloudPanel.

## License

The scripts and documentation in this repository are intended to be released under the [MIT License](LICENSE). The copyright holder should be specified in the accompanying `LICENSE` file before publication.

ionCube Loader is proprietary software distributed separately by ionCube Ltd. Its binaries are downloaded directly from the vendor and are not covered by this repository's MIT license. CloudPanel, PHP and other third-party software retain their respective licenses.

This is an independent utility and is not affiliated with or endorsed by ionCube Ltd. or CloudPanel.
