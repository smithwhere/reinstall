#!/usr/bin/env bash
# No installer entry points, real network, mounts or writes outside the fixture.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
for fn in valid_repo_file stage_repo_assets render_iso_config; do
    source <(sed -n "/^$fn() {/,/^}/p" "$root/reinstall.sh")
done
source <(sed -n '/^repo_valid() {/,/^}/p; /^repo_asset() (/,/^)/p' "$root/trans.sh")
if ! command -v ash >/dev/null; then ash() { bash "$@"; }; fi
confhome=https://raw.githubusercontent.com/smithwhere/reinstall/abcdef
is_use_cloud_image() { return 1; }
frpc_config=enabled
missing=logviewer.html
download_repo_file() {
    [ "$1" != "$missing" ] || return 22
    valid_repo_file "$1" "$root/$1" || return 1
    cp "$root/$1" "$2"
}
wget() { echo unexpected >>network; return 8; }
for distro in ubuntu rocky windows dd debian alpine; do
    repo_cache=$scratch/$distro
    stage_repo_assets "$repo_cache"
    for f in "$repo_cache"/* "$repo_cache"/deprecated/*; do
        [ -f "$f" ] || continue
        repo_asset "${f#"$repo_cache"/}" result
        cmp "$f" result
    done
done
[ ! -e network ]
! grep -q '@@.*@@' ubuntu/deprecated/ubuntu.yaml rocky/deprecated/redhat.cfg || exit 1
[ -s windows/windows.xml ] && [ -s windows/windows-set-netconf.bat ] || exit 1
[ -s debian/update-kernel.sh ] && [ -s alpine/fix-eth-name.initd ] || exit 1
distro=windows
missing=windows.xml
if stage_repo_assets "$scratch/incomplete"; then exit 1; fi
echo 'PASS: offline assets, rendered templates and mandatory/optional failures'

repo_cache=$scratch/absent
wget() {
    case "$*" in
        *api.github.com/repos/smithwhere/reinstall/contents/update-kernel.sh?ref=abcdef*)
            if [ "$bad" = 1 ]; then echo '<html>Error 503</html>' >"${!#}"; else cp "$root/update-kernel.sh" "${!#}"; fi ;;
        *) echo '503' >>network; return 8 ;;
    esac
}
bad=0
repo_asset update-kernel.sh result
cmp result "$root/update-kernel.sh"
grep -q 503 network
bad=1
if repo_asset update-kernel.sh result; then exit 1; fi
cmp result "$root/update-kernel.sh"
echo 'PASS: API fallback preserves ref and rejects error pages without clobbering files'

# Exercise the real first-stage curl loop without external requests.
source <(sed -n '/^download_repo_file() (/,/^)/p' "$root/reinstall.sh" |
    sed 's/command curl/mock_curl/g')
is_have_cmd() { return 0; }
sleep() { :; }
mock_curl() {
    local dest
    while [ "$#" -gt 1 ]; do
        if [ "$1" = -o ]; then dest=$2; fi
        shift
    done
    case "$1" in
        https://raw.githubusercontent.com/*) echo 503; return 22 ;;
        https://api.github.com/repos/smithwhere/reinstall/contents/update-kernel.sh?ref=abcdef)
            if [ "$bad" = 1 ]; then echo '<html>503</html>' >"$dest"; else cp "$root/update-kernel.sh" "$dest"; fi
            echo 200 ;;
        *) return 2 ;;
    esac
}
bad=0
download_repo_file update-kernel.sh stage
cmp stage "$root/update-kernel.sh"
bad=1
if download_repo_file update-kernel.sh stage; then exit 1; fi
cmp stage "$root/update-kernel.sh"
grep -q 'set_osvar ks file:///reinstall.cfg' "$root/reinstall.sh"
grep -q 'download_repo_file debian.cfg reinstall.cfg' "$root/reinstall.sh"
echo 'PASS: bootstrap curl retries, validation, file preservation and local preseed'
