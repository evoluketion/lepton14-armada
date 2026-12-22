#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="$ROOT/lepton14_dcl"
WRAPPER="$TOOL/lepton"
tmp="$(mktemp -d)"
socket_pid=

cleanup() {
    [[ -z "$socket_pid" ]] || kill "$socket_pid" 2>/dev/null || true
    rm -rf -- "$tmp"
}
trap cleanup EXIT

# The tool directory as it is unpacked into compatibilitytools.d.
tool_dir="$tmp/tooldir"
cp -a "$TOOL" "$tool_dir"
# The tested build is covered on its own below; until then Steam's install runs as it is.
rm "$tool_dir/tested-lepton"

# Steam's Lepton 14 install, in a second library under a folder name only its manifest gives.
steamapps="$tmp/home/.local/share/Steam/steamapps"
library="$tmp/library"
mkdir -p "$steamapps" "$library/steamapps"
printf '"libraryfolders"\n{\n\t"0"\n\t{\n\t\t"path"\t\t"%s"\n\t}\n}\n' "$library" >"$steamapps/libraryfolders.vdf"
printf '"AppState"\n{\n\t"appid"\t\t"5181730"\n\t"installdir"\t\t"Lepton 14"\n}\n' \
    >"$library/steamapps/appmanifest_5181730.acf"
lepton="$library/steamapps/common/Lepton 14"
mkdir -p "$lepton/liblepton" "$lepton/images/rootfs" "$lepton/sysbake" \
    "$lepton/images/rootfs_overlay/system/bin" "$lepton/images/rootfs_overlay/vendor/bin"
# Enough of Valve's library for the wrappers to load around.
printf '%s\n' \
    'APP_DIR="${STEAM_COMPAT_INSTALL_PATH:-/foo}"' \
    'APP_PATH=' \
    'function println() { echo "$@"; }' \
    'function adb_port() { echo 5555; }' \
    'function get_apk_path() { [[ -n "$APP_PATH" ]] || APP_PATH="$(compgen -G "$APP_DIR/*.apk")"; printf %s "$APP_PATH"; }' \
    'function extract_app_hash() { echo one-apk; }' \
    'function extract_app_id() { echo "id of ${1:-$(get_apk_path)}"; }' \
    'function podman_attach() { echo "attach $*"; }' \
    'function clear_baked_app_data() { echo "cleared: $1"; }' \
    'function app_workdir() { echo "$WORK/app_workdir"; }' \
    'function data_workdir() { echo "$WORK/data_workdir"; }' \
    'function prepare_baked_data_for_removal() { echo "cleared everything"; }' \
    'function remove_prefix() { prepare_baked_data_for_removal; }' \
    >"$lepton/liblepton/liblepton.sh"
printf '%s\n' \
    '    APP_PATH=$(pm path "$package")' \
    '    APP_PATH="$(cmd_real package path ${APP_ID})"' \
    '    # the pm path after installing' \
    '    mv "${APP_PATH}"/* /data/steam_app/' \
    >"$lepton/images/rootfs_overlay/system/bin/cmd"
printf '%s\n' 'APP_PATH="$(pm path ${APP_ID} | sed "s/^package://g")";' \
    >"$lepton/images/rootfs_overlay/vendor/bin/fix_obb_symlink.sh"
printf 'v1\n' >"$lepton/version.txt"
printf 'v1\n' >"$lepton/images/version.txt"
printf 'valve file\n' >"$lepton/images/rootfs_overlay/system/valve"
: >"$lepton/sysbake.xattrs"
printf '%s\n' \
    '#!/usr/bin/env bash' \
    'printf '\''%s\n'\'' "$*" "${ARMADA_EXT_WAYLAND_DISPLAY-unset}" >"$RESULT"' \
    >"$lepton/lepton"
chmod +x "$lepton/lepton"

derived="$tmp/data/lepton14-dcl/tool"
run() {
    env HOME="$tmp/home" XDG_DATA_HOME="$tmp/data" XDG_RUNTIME_DIR="$tmp/run" RESULT="$tmp/result" \
        "$tool_dir/lepton" "$@"
}
mkdir -p "$tmp/run"

run run -- /some/app.apk
[[ "$(<"$tmp/result")" == $'run -- /some/app.apk\nunset' ]]
cmp -s "$derived/liblepton/liblepton.sh" "$tool_dir/liblepton.sh"
cmp -s "$derived/liblepton/liblepton.valve.sh" "$lepton/liblepton/liblepton.sh"
[[ "$(<"$derived/images/rootfs_overlay/system/bin/cmd")" == \
'    APP_PATH=$(pm path "$package" | grep "/base.apk$" | head -n 1)
    APP_PATH="$(cmd_real package path ${APP_ID} | grep "/base.apk$" | head -n 1)"
    # the pm path after installing
    for APK in "${APP_PATH}"/split_*.apk; do
        [ -L "${APK}" ] || continue
        ORIGINAL="$(readlink "${APK}")"
        rm "${APK}"
        [ "${ORIGINAL}" = "/data/steam_app/${APK##*/}" ] || mv "${ORIGINAL}" "/data/steam_app/${APK##*/}"
    done
    find /data/steam_app -maxdepth 1 -type f -name "*.apk" ! -name base.apk ! -name "split_*.apk" -delete
    mv "${APP_PATH}"/* /data/steam_app/' ]]
[[ "$(<"$derived/images/rootfs_overlay/vendor/bin/fix_obb_symlink.sh")" == \
    'APP_PATH="$(pm path ${APP_ID} | grep "/base.apk$" | head -n 1 | sed "s/^package://g")";' ]]
if grep -q base.apk "$lepton/images/rootfs_overlay/system/bin/cmd"; then exit 1; fi
[[ "$(<"$derived/images/rootfs_overlay/system/valve")" == 'valve file' ]]
# Armada's Android 11 overlay is not part of this tool.
[[ ! -e "$derived/images/rootfs_overlay/vendor/lib64" ]]
[[ "$(readlink "$derived/images/rootfs")" == "$lepton/images/rootfs" ]]
[[ "$(readlink "$derived/sysbake")" == "$lepton/sysbake" ]]

# An unchanged tool is reused, not rebuilt.
touch "$derived/marker"
run run
[[ -e "$derived/marker" ]]

python3 -c 'import socket,sys,time; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(); time.sleep(30)' \
    "$tmp/run/gamescope-secondary" &
socket_pid=$!
for _ in {1..50}; do
    [[ -S "$tmp/run/gamescope-secondary" ]] && break
    sleep 0.02
done
# The secondary gamescope's socket is never offered, even when asked for.
run run
[[ "$(<"$tmp/result")" == $'run\nunset' ]]
ARMADA_EXT_WAYLAND_DISPLAY=gamescope-secondary run run
[[ "$(<"$tmp/result")" == $'run\nunset' ]]

# A Lepton update, an image update or a changed tool directory rebuilds the copy.
printf 'v2\n' >"$lepton/version.txt"
run run
[[ ! -e "$derived/marker" ]]
touch "$derived/marker"
printf 'v2\n' >"$lepton/images/version.txt"
run run
[[ ! -e "$derived/marker" ]]
[[ "$(<"$derived/images/version.txt")" == v2 ]]
touch "$derived/marker"
printf '# changed\n' >>"$tool_dir/liblepton.sh"
run run
[[ ! -e "$derived/marker" ]]
cmp -s "$derived/liblepton/liblepton.sh" "$tool_dir/liblepton.sh"

# Android's input library is patched where the patch's code appears exactly once, 4-byte aligned.
lib64="$lepton/images/rootfs/system/lib64"
mkdir -p "$lib64"
printf '# a comment\n6566..68 1 00ff\n' >"$tool_dir/libinputreader.patch"
patched="$derived/images/rootfs_overlay/system/lib64/libinputreader.so"
build=3
inputreader() {
    printf '%s' "$1" >"$lib64/libinputreader.so"
    printf 'v%s\n' "$((build++))" >"$lepton/images/version.txt"
    run run 2>"$tmp/inputreader"
    [[ "$(<"$tmp/result")" == $'run\nunset' ]]
}
# Once, aligned, with a byte that differs from the one the patch was made from.
inputreader abcdefZh
[[ "$(od -An -tx1 "$patched" | tr -d ' \n')" == 616263646500ff68 ]]
[[ "$(<"$lib64/libinputreader.so")" == abcdefZh ]]
[[ ! -s "$tmp/inputreader" ]]
# Only off a 4-byte boundary, or not at all.
inputreader aefghxyz
grep -q 'found 0 times' "$tmp/inputreader"
[[ ! -e "$patched" ]]
# More than once.
inputreader efghefgh
grep -q 'found 2 times' "$tmp/inputreader"
[[ ! -e "$patched" ]]
rm -r "$lib64"

# The build named in tested-lepton is copied once Steam has it fully installed, and that copy runs
# from then on, whatever Steam's install becomes.
manifest="$library/steamapps/appmanifest_5181730.acf"
installed_manifest() {
    printf '"AppState"\n{\n\t"appid"\t\t"5181730"\n\t"StateFlags"\t\t"%s"\n\t"installdir"\t\t"Lepton 14"\n}\n' \
        "$1" >"$manifest"
}
pins="$tmp/data/lepton14-dcl/lepton"
pin="$pins/vT-vI"
printf '# comment\nversion vT\nimages vI\ndepot 1 2\n' >"$tool_dir/tested-lepton"
lepton_version() {
    printf '%s\n' "$1" >"$lepton/version.txt"
    printf '%s\n' "$2" >"$lepton/images/version.txt"
}
uses() {
    [[ "$(readlink "$derived/images/rootfs")" == "$1/images/rootfs" ]]
}
# Steam's install is another build: it runs, untested, and nothing is copied.
installed_manifest 4
lepton_version vU vI
run run 2>"$tmp/log"
grep -q "Steam's Lepton 14 is vU (image vI), not the tested vT (image vI); running it untested" "$tmp/log"
# Messages are also kept in launch.log, since Steam drops them in game mode.
grep -Eq "^[0-9-]{10} [0-9:]{8} Steam's Lepton 14 is vU .*running it untested$" "$tmp/data/lepton14-dcl/launch.log"
uses "$lepton"
[[ ! -e "$pins" ]]
# Steam is installing or updating the tested build: it is not copied yet.
lepton_version vT vI
installed_manifest 1026
run run 2>"$tmp/log"
uses "$lepton"
[[ ! -e "$pin" && ! -s "$tmp/log" ]]
# A copy that cannot be made leaves Steam's install running.
installed_manifest 4
mkdir -p "$tmp/data/lepton14-dcl"
: >"$pins"
run run 2>"$tmp/log"
grep -q "could not copy Lepton 14 vT" "$tmp/log"
uses "$lepton"
rm "$pins"
# Fully installed: copied whole, then run, with the patched files built from the copy.
mkdir -p "$pins/vOld-vOld"
run run 2>"$tmp/log"
grep -q "keeping a copy of Lepton 14 vT at $pin" "$tmp/log"
[[ "$(<"$tmp/result")" == $'run\nunset' ]]
uses "$pin"
diff -r "$lepton" "$pin"
[[ -x "$pin/lepton" ]]
[[ "$(<"$derived/images/rootfs_overlay/system/valve")" == 'valve file' ]]
[[ "$(ls -A "$pins")" == "vT-vI" ]]
# Steam's update to another build, and then its removal, change nothing.
lepton_version vU vU
printf 'new valve file\n' >"$lepton/images/rootfs_overlay/system/valve"
run run 2>"$tmp/log"
uses "$pin"
[[ ! -s "$tmp/log" && "$(<"$pin/version.txt")" == vT ]]
[[ "$(<"$derived/images/rootfs_overlay/system/valve")" == 'valve file' ]]
mv "$manifest" "$tmp/manifest.away"
run run 2>"$tmp/log"
uses "$pin"
[[ ! -s "$tmp/log" ]]
# A damaged copy is removed and, once Steam has the tested build again, made anew.
rm "$pin/images/version.txt"
run run 2>"$tmp/log" && exit 1
grep -q "is incomplete; removing it" "$tmp/log"
grep -q "is not installed" "$tmp/log"
[[ ! -e "$pin" ]]
mv "$tmp/manifest.away" "$manifest"
lepton_version vT vI
run run 2>/dev/null
uses "$pin"
# Without tested-lepton, Steam's install runs as before.
rm -r "$pins" "$tool_dir/tested-lepton"
printf 'valve file\n' >"$lepton/images/rootfs_overlay/system/valve"
run run 2>"$tmp/log"
uses "$lepton"
[[ ! -s "$tmp/log" && ! -e "$pins" ]]

# launch.log keeps only its last 200 lines.
launch_log="$tmp/data/lepton14-dcl/launch.log"
seq 1 250 >"$launch_log"
lepton_version vU vI
printf 'version vT\nimages vI\n' >"$tool_dir/tested-lepton"
run run 2>/dev/null
[[ "$(wc -l <"$launch_log")" -eq 200 && "$(head -n 1 "$launch_log")" == 52 ]]
tail -n 1 "$launch_log" | grep -q "running it untested"
rm "$tool_dir/tested-lepton"
printf 'v2\n' >"$lepton/version.txt"
printf 'v2\n' >"$lepton/images/version.txt"

# Simultaneous cold launches all succeed and leave Steam's install alone.
rm -rf "$tmp/data"
pids=()
for n in 1 2 3 4; do
    env HOME="$tmp/home" XDG_DATA_HOME="$tmp/data" XDG_RUNTIME_DIR="$tmp/run" RESULT="$tmp/result-$n" \
        "$tool_dir/lepton" run &
    pids+=("$!")
done
for pid in "${pids[@]}"; do
    wait "$pid"
done
for n in 1 2 3 4; do
    [[ -s "$tmp/result-$n" ]]
done
[[ ! -e "$lepton/images/rootfs/rootfs" && ! -L "$lepton/images/rootfs/rootfs" ]]
cmp -s "$derived/liblepton/liblepton.sh" "$tool_dir/liblepton.sh"

# The wrappers, around the stand-in library and stand-in podman.
mkdir -p "$tmp/bin" "$tmp/app" "$tmp/single"
printf '%s\n' '#!/usr/bin/env bash' 'echo "podman $*"' >"$tmp/bin/podman"
chmod +x "$tmp/bin/podman"
touch "$tmp/app/base.apk" "$tmp/app/config.apk" "$tmp/app/other.apk" "$tmp/single/game.apk"
printf 'base.apk\nconfig.apk\n' >"$tmp/app/.armada-apks"
hooks() {
    env PATH="$tmp/bin:$PATH" STEAM_COMPAT_INSTALL_PATH="${HOOK_APP:-$tmp/app}" WORK="$tmp/baked" \
        bash -euo pipefail -c 'source "$1"; shift; "$@"' _ "$derived/liblepton/liblepton.sh" "$@"
}

# Wrappers for functions this library lacks are skipped, and it still loads.
hooks true 2>"$tmp/skipped"
grep -q 'has no setup_mounts' "$tmp/skipped"

# Lepton's network settings also reach the path Android 13 and later read them from.
mounts="$tmp/mounts"
mkdir -p "$mounts/lib" "$mounts/prefix" "$mounts/data"
cp "$derived/liblepton/liblepton.sh" "$mounts/lib/liblepton.sh"
printf '%s\n' \
    'function prefix() { echo "$MOUNTS/prefix"; }' \
    'function data_mount_path() { echo "$MOUNTS/data"; }' \
    'function podman_mount_entry() { echo "mount $1 $2 $3"; }' \
    'function is_app() { false; }' \
    'function is_sysbake() { true; }' \
    'function setup_podman_mounts() { echo ipconfig >"$(prefix)/ipconfig.txt"; echo "valve mounts"; }' \
    >"$mounts/lib/liblepton.valve.sh"
podman_mounts() {
    MOUNTS="$mounts" ARMADA_TRACEFS="$1" bash -euo pipefail -c 'source "$1"; setup_podman_mounts' _ \
        "$mounts/lib/liblepton.sh" 2>/dev/null
}
# The host's tracefs is readable, so Android keeps its atrace HAL.
mkdir -p "$tmp/tracefs/events"
[[ "$(podman_mounts "$tmp/tracefs")" == \
"valve mounts
mount $mounts/prefix/ipconfig.txt /data/misc/apexdata/com.android.tethering/misc/ethernet/ipconfig.txt rw
mount $mounts/prefix/armada_stay_awake.rc /vendor/etc/init/armada_stay_awake.rc ro" ]]
# Without tracefs, the HAL that would abort and restart every 5 seconds is left out.
[[ "$(podman_mounts "$tmp/no-tracefs")" == \
"valve mounts
mount $mounts/prefix/ipconfig.txt /data/misc/apexdata/com.android.tethering/misc/ethernet/ipconfig.txt rw
mount $mounts/prefix/armada_stay_awake.rc /vendor/etc/init/armada_stay_awake.rc ro
mount $mounts/prefix/armada_no_atrace.rc /vendor/etc/init/android.hardware.atrace@1.0-service.rc ro" ]]
[[ ! -s "$mounts/prefix/armada_no_atrace.rc" ]]
[[ -f "$mounts/data/misc/apexdata/com.android.tethering/misc/ethernet/ipconfig.txt" ]]
# Android's screen timeout is turned off once it has booted.
[[ "$(<"$mounts/prefix/armada_stay_awake.rc")" == \
'on property:sys.boot_completed=1
    exec -- /system/bin/settings put system screen_off_timeout 2147483647' ]]
# A launch script left in a reused prefix is replaced, not appended to.
printf '%s\n' \
    'function prefix() { echo "$MOUNTS/prefix"; }' \
    'function generate_app_launch_rc() { echo "am start" >>"$(prefix)/lepton_app_launch.rc"; }' \
    >"$mounts/lib/liblepton.valve.sh"
printf 'am start\n' >"$mounts/prefix/lepton_app_launch.rc"
MOUNTS="$mounts" bash -euo pipefail -c 'source "$1"; generate_app_launch_rc' _ "$mounts/lib/liblepton.sh" 2>/dev/null
[[ "$(<"$mounts/prefix/lepton_app_launch.rc")" == 'am start' ]]

# An app's container shows all of Android, so the file picker over the app is visible; others are left alone.
printf '%s\n' \
    'function props_file() { echo "$MOUNTS/prefix/lepton.prop"; }' \
    'function is_app() { [[ "$APP" == 1 ]]; }' \
    'function setup_props() { echo valve=1 >"$(props_file)"; }' \
    >"$mounts/lib/liblepton.valve.sh"
props_for() {
    MOUNTS="$mounts" APP="$1" bash -euo pipefail -c 'source "$1"; setup_props' _ "$mounts/lib/liblepton.sh" 2>/dev/null
    cat "$mounts/prefix/lepton.prop"
}
[[ "$(props_for 1)" == $'valve=1\nro.sf.lcd_density=320\nlepton.show_full_ui=true\nwaydroid.background_start=false\npersist.waydroid.no_presentation=true' ]]
[[ "$(props_for 0)" == $'valve=1\nro.sf.lcd_density=320' ]]

# An app that asks for All files access has it before it starts, whether Lepton names the app or not.
printf '%s\n' \
    'function get_app_id() { echo own.app; }' \
    'function run_app_commands() { printf %s "am start -S ${1:-$(get_app_id)}/${2:-.Main}"; }' \
    >"$mounts/lib/liblepton.valve.sh"
mkdir -p "$tmp/android"
printf '%s\n' '#!/usr/bin/env bash' 'echo "$REQUESTED"' >"$tmp/android/dumpsys"
printf '%s\n' '#!/usr/bin/env bash' 'echo "appops $*"; exit "${APPOPS_EXIT:-0}"' >"$tmp/android/appops"
printf '%s\n' '#!/usr/bin/env bash' 'echo "am $*"' >"$tmp/android/am"
chmod +x "$tmp/android/"*
start_app() {
    local commands
    commands="$(bash -euo pipefail -c 'source "$1"; shift; run_app_commands "$@"' _ "$mounts/lib/liblepton.sh" "$@" 2>/dev/null)"
    PATH="$tmp/android:$PATH" sh -c "$commands"
}
all_files='      android.permission.MANAGE_EXTERNAL_STORAGE'
[[ "$(REQUESTED="$all_files" start_app)" == \
"appops set --uid own.app MANAGE_EXTERNAL_STORAGE allow
am start -S own.app/.Main" ]]
[[ "$(REQUESTED="$all_files" start_app other.app .Other)" == \
"appops set --uid other.app MANAGE_EXTERNAL_STORAGE allow
am start -S other.app/.Other" ]]
# Any other app starts without it, and a grant that fails does not stop the start.
[[ "$(REQUESTED='      android.permission.INTERNET' start_app)" == 'am start -S own.app/.Main' ]]
[[ "$(REQUESTED="$all_files" APPOPS_EXIT=1 start_app)" == *$'\nam start -S own.app/.Main' ]]

# An APK sharing its folder (armada-os/armada#691) runs from a folder of its own.
stage="$tmp/stage"
mkdir -p "$stage/lib" "$stage/home/obb" "$stage/alone" "$stage/split" "$stage/data"
cp "$derived/liblepton/liblepton.sh" "$stage/lib/liblepton.sh"
printf '%s\n' \
    'APP_PATH="$APK"' \
    'function get_apk_path() { printf %s "$APP_PATH"; }' \
    'function is_app() { true; }' \
    'function is_sysbake() { true; }' \
    'function lepton_basename() { basename "$1"; }' \
    'function data_mount_path() { echo "$XDG_DATA_HOME/overlay"; }' \
    'function setup_mounts() { echo "valve mounts $APP_PATH"; rm -rf "$(data_mount_path)/media/0"; }' \
    >"$stage/lib/liblepton.valve.sh"
mounts_for() {
    APK="$1" LEPTON_CONTEXT="${2:-steamlaunch-1}" XDG_DATA_HOME="$stage/data" bash -euo pipefail -c 'source "$1"; setup_mounts; echo "after $APP_PATH"' _ \
        "$stage/lib/liblepton.sh" 2>"$stage/log"
}
staged="$stage/data/lepton14-dcl/apks/steamlaunch-1"
# In a folder with other files and mounts, like $HOME, the APK and its own files are linked across.
touch "$stage/home/game.apk" "$stage/home/other.apk" "$stage/home/notes.txt" "$stage/home/obb/main.obb" "$stage/home/steam_appid.txt"
[[ "$(mounts_for "$stage/home/game.apk")" == "valve mounts $staged/game.apk
after $staged/game.apk" ]]
grep -q "running $stage/home/game.apk from $staged/game.apk" "$stage/log"
[[ "$(cd "$staged" && find . | sort | tr '\n' ' ')" == '. ./game.apk ./obb ./obb/main.obb ./steam_appid.txt ' ]]
[[ "$(stat -c %i "$staged/game.apk")" == "$(stat -c %i "$stage/home/game.apk")" ]]
# The previous launch's copy is replaced.
rm "$stage/home/steam_appid.txt"
mounts_for "$stage/home/game.apk" >/dev/null
[[ ! -e "$staged/steam_appid.txt" ]]
# A split set in a shared folder moves together, with its list.
touch "$stage/split/base.apk" "$stage/split/config.apk" "$stage/split/stray.apk"
printf 'base.apk\nconfig.apk\n' >"$stage/split/.armada-apks"
mounts_for "$stage/split/base.apk" >/dev/null
[[ "$(cd "$staged" && find . | sort | tr '\n' ' ')" == '. ./.armada-apks ./base.apk ./config.apk ' ]]
# A second shortcut to the same APK gets its own folder and leaves the first one's alone.
mounts_for "$stage/home/game.apk" steamlaunch-2 >/dev/null
[[ -e "$stage/data/lepton14-dcl/apks/steamlaunch-2/game.apk" && -e "$staged/base.apk" ]]
# A context that isn't a plain name is never used as a folder.
[[ "$(mounts_for "$stage/home/game.apk" ../escape)" == "valve mounts $stage/home/game.apk
after $stage/home/game.apk" ]]
# Android leaves its media folder without write access after a boot; the next launch still
# replaces the media/0 link in it.
mkdir -p "$stage/data/overlay/media"
ln -s "$stage/home" "$stage/data/overlay/media/0"
chmod 0550 "$stage/data/overlay/media"
mounts_for "$stage/alone/game.apk" >/dev/null
[[ -w "$stage/data/overlay/media" && ! -e "$stage/data/overlay/media/0" ]]
# An APK already alone in its folder, as Armada Store installs it, stays where it is.
touch "$stage/alone/game.apk" "$stage/alone/steam_appid.txt"
[[ "$(mounts_for "$stage/alone/game.apk")" == "valve mounts $stage/alone/game.apk
after $stage/alone/game.apk" ]]

# Whatever ports the launcher asks for, only adb is forwarded, on loopback.
[[ "$(hooks podman run --network=pasta:-I,eth0,-t,auto,-u,auto,--no-splice x 2>/dev/null)" == \
    'podman run --network=pasta:-I,eth0,--no-splice,-t,127.0.0.1/5555 x' ]]
[[ "$(hooks podman run --network=pasta:-I,eth0,-t,5555,-t,2337,--no-splice x 2>/dev/null)" == \
    'podman run --network=pasta:-I,eth0,--no-splice,-t,127.0.0.1/5555 x' ]]
[[ "$(hooks podman run --network=none x 2>/dev/null)" == 'podman run --network=none x' ]]
# Limits above the user's hard limits stop crun, so they are capped; the rest pass as they are.
[[ "$(ulimit -e 0; ulimit -n 64; hooks podman run --network=none --ulimit nice=20:20 --ulimit=nice=20 \
    --ulimit nofile=-1:4096 --ulimit nofile=32:64 --ulimit unknown=9 x 2>"$tmp/limits")" == \
    'podman run --network=none --ulimit nice=0:0 --ulimit=nice=0 --ulimit nofile=64:64 --ulimit nofile=32:64 --ulimit unknown=9 x' ]]
[[ "$(grep -c 'asking for' "$tmp/limits")" == 3 ]]
# A second mount at a path already mounted stops podman, so the first one stays.
[[ "$(hooks podman run --network=none --mount type=bind,source=/a,destination=/d,rw \
    --mount=type=bind,src=/b,dst=/d --mount type=tmpfs,target=/e x 2>"$tmp/dupes")" == \
    'podman run --network=none --mount type=bind,source=/a,destination=/d,rw --mount type=tmpfs,target=/e x' ]]
grep -q '/d is already mounted' "$tmp/dupes"
[[ "$(hooks podman ps -a 2>/dev/null)" == 'podman ps -a' ]]
# Network arguments it does not recognise stop the launch.
for arguments in 'x' '--network host x' '--network=pasta:-t,auto -p 5555:5555 x'; do
    # shellcheck disable=SC2086
    if hooks podman run $arguments >"$tmp/refused" 2>&1; then
        echo "container started with: $arguments" >&2
        exit 1
    fi
    grep -q 'refusing to start the container' "$tmp/refused"
done

# A container podman could not create or start ends the launch instead of leaving Steam on its logo:
# the leftover container goes, and Valve's wait for its creation is released.
mkdir -p "$tmp/failbin"
printf '%s\n' '#!/usr/bin/env bash' \
    'echo "podman $*" >>"$PODMAN_LOG"' \
    'case "$1" in' \
    '    run) exit "$RUN_EXIT" ;;' \
    '    container) [[ -n "$STATE" ]] || exit 125; echo "$STATE" ;;' \
    'esac' >"$tmp/failbin/podman"
chmod +x "$tmp/failbin/podman"
launch() {
    : >"$tmp/podman.log"
    sleep 30 &
    waiter=$!
    env PATH="$tmp/failbin:$PATH" PODMAN_LOG="$tmp/podman.log" RUN_EXIT="$1" STATE="$2" \
        WAIT_CONTAINER_CREATION_PID="$waiter" \
        bash -euo pipefail -c 'source "$1"; shift; "$@"' _ "$derived/liblepton/liblepton.sh" \
        podman run "${@:3}" --name lepton-x x 2>"$tmp/launch" || true
}
ended() {
    local status=0
    wait "$waiter" || status=$?
    [[ "$status" == 143 ]] && grep -q 'ending the launch' "$tmp/launch"
}
carried_on() {
    kill -0 "$waiter"
    if grep -q 'ending the launch' "$tmp/launch"; then
        echo 'a container that ran ended the launch' >&2
        exit 1
    fi
    kill "$waiter"
    wait "$waiter" || true
}
# Created but never started, as when crun refused the nice limit.
launch 126 created --network=none
ended
grep -q 'could not start the container (exit status 126)' "$tmp/launch"
grep -qx 'podman rm -fi lepton-x' "$tmp/podman.log"
# Never created, as with the second mount at one path.
launch 125 '' --network=none
ended
# A container that ran and then stopped is Valve's to handle, whatever its exit status.
launch 137 exited --network=none
carried_on
launch 126 exited --network=none
carried_on
# Arguments this wrapper refuses end the launch too.
launch 0 '' --network host
ended
if grep -q '^podman run' "$tmp/podman.log"; then exit 1; fi

# A split set installs together and is tracked as one; a lone APK goes through as it came.
[[ "$(hooks get_apk_path 2>/dev/null)" == "$tmp/app/base.apk" ]]
[[ "$(hooks podman_attach --no-term timeout 600 pm install -g /data/steam_app/base.apk 2>/dev/null)" == \
    'attach --no-term timeout 600 pm install -g /data/steam_app/base.apk /data/steam_app/config.apk' ]]
[[ "$(HOOK_APP="$tmp/single" hooks podman_attach --no-term pm install -g /data/steam_app/base.apk 2>/dev/null)" == \
    'attach --no-term pm install -g /data/steam_app/base.apk' ]]
[[ "$(hooks podman_attach --no-term pm install -g "$tmp/app/base.apk" 2>/dev/null)" == \
    "attach --no-term pm install -g $tmp/app/base.apk" ]]
[[ "$(hooks podman_attach sh -c 'setprop a b' 2>/dev/null)" == 'attach sh -c setprop a b' ]]
# Only base.apk names the app, so Valve's search for the APK to mount picks it.
[[ "$(hooks extract_app_id 2>/dev/null)" == "id of $tmp/app/base.apk" ]]
[[ -z "$(hooks extract_app_id "$tmp/app/config.apk" 2>/dev/null)" ]]
[[ "$(hooks extract_app_id "$tmp/single/game.apk" 2>/dev/null)" == "id of $tmp/single/game.apk" ]]
[[ "$(hooks extract_app_hash 2>/dev/null)" != one-apk ]]
[[ "$(hooks extract_app_hash "$tmp/single/game.apk" 2>/dev/null)" == one-apk ]]
printf 'base.apk\nmissing.apk\n' >"$tmp/app/.armada-apks"
if hooks podman_attach pm install -g /data/steam_app/base.apk >/dev/null 2>&1; then exit 1; fi

# An early exit keeps the baked app; every other reason still clears it.
[[ "$(hooks clear_baked_app_data 'early exit' 2>/dev/null)" == 'Keeping baked app data after an early exit' ]]
[[ "$(hooks clear_baked_app_data 'app or depot changed' 2>/dev/null)" == 'cleared: app or depot changed' ]]

# Removing the launch prefix takes the overlay work directories and leaves the baked app.
mkdir -p "$tmp/baked/app_workdir" "$tmp/baked/data_workdir" "$tmp/baked/data_overlay"
[[ -z "$(hooks remove_prefix 2>/dev/null)" ]]
[[ ! -e "$tmp/baked/app_workdir" && ! -e "$tmp/baked/data_workdir" && -d "$tmp/baked/data_overlay" ]]
[[ "$(hooks prepare_baked_data_for_removal 2>/dev/null)" == 'cleared everything' ]]

# The data folder of a release before the rename moves to the new name, or goes if the new one exists.
rm -rf "$tmp/data"
mkdir -p "$tmp/data/lepton14-armada"
printf 'old line\n' >"$tmp/data/lepton14-armada/launch.log"
run run >/dev/null 2>&1
[[ ! -e "$tmp/data/lepton14-armada" ]]
grep -qx 'old line' "$tmp/data/lepton14-dcl/launch.log"
mkdir -p "$tmp/data/lepton14-armada"
printf 'stale line\n' >"$tmp/data/lepton14-armada/launch.log"
run run >/dev/null 2>&1
[[ ! -e "$tmp/data/lepton14-armada" ]]
if grep -q 'stale line' "$tmp/data/lepton14-dcl/launch.log"; then exit 1; fi
[[ -d "$tmp/data/lepton14-dcl/tool" ]]

# A layout this wrapper does not know stops the launch and names what is missing.
rm -rf "$tmp/data"
mv "$lepton/images/version.txt" "$tmp/images-version.txt"
if run run 2>"$tmp/bad-layout"; then
    echo 'ran with an unknown Lepton layout' >&2
    exit 1
fi
grep -q 'is missing images/version.txt' "$tmp/bad-layout"
[[ ! -e "$derived" ]]
mv "$tmp/images-version.txt" "$lepton/images/version.txt"

# A leftover folder without its manifest is not an install.
rm "$library/steamapps/appmanifest_5181730.acf"
if run run 2>"$tmp/no-lepton"; then
    echo 'ran without Lepton installed' >&2
    exit 1
fi
grep -q 'is not installed' "$tmp/no-lepton"

bash -n "$WRAPPER"
bash -n "$TOOL/liblepton.sh"
printf 'lepton14-dcl tests passed\n'
