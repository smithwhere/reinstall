#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

pass() {
    echo "PASS: $*"
}

extract_function() {
    local function_name=$1
    awk -v name="$function_name" '
        $0 ~ "^" name "\\(\\) \\{" { inside=1 }
        inside {
            print
            opens=gsub(/\{/, "&")
            closes=gsub(/\}/, "&")
            depth += opens - closes
            if (depth == 0) exit
        }
    ' "$root/trans.sh"
}

# The Alpine entry points are interpreted by BusyBox ash. Keep this as an
# executable-shell contract instead of relying only on bash -n, which accepts
# syntax that ash rejects.
for script in trans.sh fix-eth-name.sh windows-driver-utils.sh; do
    active=$(sed -E '/^[[:space:]]*#/d' "$root/$script")
    if grep -Eq '\<\[\[|<[[:space:]]+<\(|(^|[[:space:]])[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=~' <<<"$active"; then
        fail "$script still contains Bash-only syntax used by an ash entry point"
    fi
done
pass 'Alpine entry points contain no known Bash-only syntax'

# is_run_from_locald must recognize the actual OpenRC path used by
# fix-eth-name/trans.start. Extract only the function so this test has no
# installer side effects.
sed -n '/^is_run_from_locald() {/,/^}/p' "$root/trans.sh" >"$scratch/locald-function.sh"
if ! bash -c 'source "$1"; is_run_from_locald' /etc/local.d/trans.start "$scratch/locald-function.sh"; then
    fail 'is_run_from_locald does not recognize /etc/local.d/trans.start'
fi
pass 'local.d hold detection recognizes the OpenRC path'

# The split Windows image path must enable wimlib's --ref handling for
# install.swm. The wildcard is deliberately kept outside the RHS quotes.
swm_line=$(grep -E '^[[:space:]]*case .*source_install_wim|^[[:space:]]*\*\.swm\)' "$root/trans.sh" | grep -F '.swm' || true)
grep -Eq '\*\.swm\)' <<<"$swm_line" ||
    fail 'split .swm images are not matched with a shell wildcard'
pass 'split .swm image detection preserves the reference path'

# The disk identifier must be refreshed after the target disk is repartitioned.
disk_line=$(grep -E '^[[:space:]]*(extra_main_disk=\*\)|if .*extra_main_disk)' "$root/trans.sh" || true)
grep -Eq 'extra_main_disk=\*' <<<"$disk_line" ||
    fail 'extra_main_disk refresh still uses a literal wildcard'
pass 'repartitioned disks refresh extra_main_disk'

# chroot_apt_remove must be a no-op when none of the optional packages is
# installed. Mock chroot so no real package manager or filesystem is touched.
extract_function chroot_apt_remove >"$scratch/apt-remove-function.sh"
source "$scratch/apt-remove-function.sh"
chroot_apt_update() { :; }
remove_called=0
chroot() {
    local target=$1
    shift
    case "$1" in
    apt)
        printf '%s\n' 'WARNING: apt does not have a stable CLI interface.'
        return 0
        ;;
    apt-get)
        remove_called=1
        return 100
        ;;
    *)
        return 0
        ;;
    esac
}
if ! chroot_apt_remove "$scratch/target" resolvconf netplan.io; then
    fail 'chroot_apt_remove failed when its package list was empty'
fi
[ "$remove_called" -eq 0 ] || fail 'chroot_apt_remove invoked apt-get without packages'
pass 'empty APT removal lists are skipped'

# chroot_apt_autoremove must restore the modified config even if apt fails.
# Extract the complete function, including its nested change_confs helper.
# A simple range ending at the first `}` truncates this function.
extract_function chroot_apt_autoremove >"$scratch/apt-autoremove-function.sh"
source "$scratch/apt-autoremove-function.sh"
target="$scratch/target"
mkdir -p "$target/etc/apt/apt.conf.d"
printf '%s\n' 'VersionedKernelPackages { "keep"; };' >"$target/etc/apt/apt.conf.d/01autoremove"
chroot() {
    [ "$2" = apt-get ] && return 42
    return 0
}
set +e
chroot_apt_autoremove "$target"
autoremove_rc=$?
set -e
[ "$autoremove_rc" -ne 0 ] || fail 'chroot_apt_autoremove hid an apt failure'
[ -f "$target/etc/apt/apt.conf.d/01autoremove" ] || fail 'APT autoremove config was not restored'
grep -Fq 'VersionedKernelPackages' "$target/etc/apt/apt.conf.d/01autoremove" ||
    fail 'APT autoremove config remained modified after failure'
pass 'APT autoremove restores its config after failure'

# INF files commonly use an empty SourceDisksNames directory. The resulting
# driver path must still resolve to the INF directory, such as vioscsi.sys.
cat >"$scratch/vioscsi.inf" <<'EOF'
[Version]
Signature="$Windows NT$"
[SourceDisksNames]
1 = "VirtIO",,, ""
[SourceDisksFiles]
vioscsi.sys = 1,,
EOF
driver_files=$(
    to_lower() { tr '[:upper:]' '[:lower:]'; }
    del_cr() { sed 's/\r$//'; }
    trim() { sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'; }
    del_empty_lines() { sed '/^[[:space:]]*$/d'; }
    warn() { :; }
    info() { :; }
    error_and_exit() { return 1; }
    . "$root/windows-driver-utils.sh"
    list_files_from_inf "$scratch/vioscsi.inf" amd64 false
)
grep -Fxq 'vioscsi.sys' <<<"$driver_files" || fail 'INF parsing dropped a driver whose SourceDisksNames directory is empty'
pass 'INF driver paths preserve empty SourceDisksNames directories'

# Static network configuration must not be flushed merely because a probe
# fails, and resolv.conf cleanup must target nameserver entries only.
network_code=$(cat "$root/initrd-network.sh")
if grep -Eq '^if ! \$ipv[46]_has_internet; then$' <<<"$network_code"; then
    fail 'static network failure path still flushes all IPv4/IPv6 configuration'
fi
if grep -Eq 'sed -i "/[\\.]\\?/d" /etc/resolv\.conf|sed -i "/:/d" /etc/resolv\.conf' "$root/initrd-network.sh"; then
    fail 'resolv.conf cleanup still removes non-nameserver lines'
fi
grep -Eq 'nameserver|\^nameserver' "$root/initrd-network.sh" || fail 'nameserver cleanup guard is missing'
pass 'static network and resolv.conf cleanup are guarded'

# The generic curl wrapper must not disable TLS verification for every
# installer download. A caller that needs legacy Cygwin handling must opt in
# locally instead of changing all downloads.
curl_code=$(sed -n '/^curl() {/,/^}/p' "$root/reinstall.sh")
if grep -Eq -- '--insecure| -k([[:space:]]|"|\x27)' <<<"$curl_code"; then
    fail 'global curl wrapper still disables TLS verification'
fi
pass 'global download wrapper keeps TLS verification enabled'

echo 'PASS: stability regression checks completed'
