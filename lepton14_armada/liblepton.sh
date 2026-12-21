#!/bin/bash
# Armada's changes to Valve's Lepton launcher, as wrappers around its functions and commands.

source "$(dirname -- "${BASH_SOURCE[0]}")/liblepton.valve.sh"

function armada_log()
{
    echo "armada: $*" >&2
}

function armada_wrap()
{
    if ! declare -F "$1" >/dev/null; then
        armada_log "Lepton $(cat "${LEPTON_DIR}/../version.txt" 2>/dev/null) has no $1; skipping: $2"
        return 1
    fi
    eval "valve_$(declare -f "$1")"
}

# A --ulimit value capped at the user's hard limit. Rootless podman can't raise it, and crun then
# refuses to start the container: Lepton 3.3.11 asks for nice=20:20 where Armada allows 0.
# /proc/self/limits gives the limits in podman's units, where bash's ulimit counts some in KiB.
function armada_ulimit()
{
    local NAME="${1%%=*}" VALUE="${1#*=}" ROW MAX PART CAPPED=()
    case "${NAME}" in
        as) ROW="Max address space" ;;
        core) ROW="Max core file size" ;;
        cpu) ROW="Max cpu time" ;;
        data) ROW="Max data size" ;;
        fsize) ROW="Max file size" ;;
        locks) ROW="Max file locks" ;;
        memlock) ROW="Max locked memory" ;;
        msgqueue) ROW="Max msgqueue size" ;;
        nice) ROW="Max nice priority" ;;
        nofile) ROW="Max open files" ;;
        nproc) ROW="Max processes" ;;
        rss) ROW="Max resident set" ;;
        rtprio) ROW="Max realtime priority" ;;
        rttime) ROW="Max realtime timeout" ;;
        sigpending) ROW="Max pending signals" ;;
        stack) ROW="Max stack size" ;;
        *) printf '%s' "$1"; return ;;
    esac
    MAX="$(sed -n "s/^${ROW}  *[^ ][^ ]*  *\([^ ][^ ]*\).*/\1/p" /proc/self/limits)"
    if [[ ! "${MAX}" =~ ^[0-9]+$ ]]; then
        printf '%s' "$1"
        return
    fi
    for PART in "${VALUE%%:*}" "${VALUE#*:}"; do
        if [[ "${PART}" == -1 ]] || { [[ "${PART}" =~ ^[0-9]+$ ]] && (( PART > MAX )); }; then
            PART="${MAX}"
        elif [[ ! "${PART}" =~ ^[0-9]+$ ]]; then
            printf '%s' "$1"
            return
        fi
        CAPPED+=("${PART}")
    done
    local RESULT="${NAME}=${CAPPED[0]}"
    [[ "${VALUE}" != *:* ]] || RESULT+=":${CAPPED[1]}"
    [[ "${RESULT}" == "$1" ]] || armada_log "the user's hard ${NAME} limit is ${MAX}; asking for ${RESULT} instead of $1"
    printf '%s' "${RESULT}"
}

# The path a --mount value mounts at.
function armada_mount_destination()
{
    local FIELD FIELDS
    IFS=, read -ra FIELDS <<< "$1"
    for FIELD in "${FIELDS[@]}"; do
        case "${FIELD}" in
            destination=*|dst=*|target=*)
                printf '%s' "${FIELD#*=}"
                return
                ;;
        esac
    done
}

# Takes one podman run option's value: sets REPLY to the value to pass on, or fails to leave it out.
# Uses podman's NAME and DESTS.
function armada_option()
{
    REPLY="$2"
    case "$1" in
        --name)
            NAME="$2"
            ;;
        --ulimit)
            REPLY="$(armada_ulimit "$2")"
            ;;
        --mount)
            # Podman refuses two mounts at one path. When Lepton takes over a mount Armada adds,
            # as 3.3.11 did with the Tethering ipconfig.txt, the first one stays.
            local DEST="$(armada_mount_destination "$2")"
            if [[ -n "${DEST}" && -n "${DESTS[${DEST}]:-}" ]]; then
                armada_log "${DEST} is already mounted; leaving out the second mount there"
                return 1
            fi
            [[ -z "${DEST}" ]] || DESTS["${DEST}"]=1
            ;;
    esac
}

# Whether the container is missing or was created but never started.
function armada_never_started()
{
    local STATE
    STATE="$(command podman container inspect -f '{{ .State.Status }}' "$1" 2>/dev/null)" || return 0
    [[ "${STATE}" == created || "${STATE}" == configured || "${STATE}" == initialized ]]
}

# Valve's launcher runs podman in the background and only waits for the container to be created
# and to boot, so a container podman refused left Steam on its logo. Without the container, the
# boot wait ends and the launcher tears down and exits, as for a container that stops while booting.
function armada_end_launch()
{
    armada_log "ending the launch"
    [[ -z "$1" ]] || command podman rm -fi "$1" >/dev/null 2>&1 || true
    [[ -z "${WAIT_CONTAINER_CREATION_PID:-}" ]] || kill "${WAIT_CONTAINER_CREATION_PID}" 2>/dev/null || true
}

# Automatic forwarding publishes every container port on all host addresses, and adb accepts anyone.
function podman()
{
    if [[ "${1:-}" != run ]]; then
        command podman "$@"
        return
    fi
    local IN=("$@") ARGS=() NAME= ARG PORT NETWORKS=0 RET=0 I REPLY
    local -A DESTS=()
    for (( I = 0; I < ${#IN[@]}; I++ )); do
        ARG="${IN[I]}"
        case "${ARG}" in
            --name|--ulimit|--mount)
                if (( I + 1 < ${#IN[@]} )); then
                    I=$((I + 1))
                    armada_option "${ARG}" "${IN[I]}" && ARGS+=("${ARG}" "${REPLY}")
                    continue
                fi
                ;;
            --name=*|--ulimit=*|--mount=*)
                armada_option "${ARG%%=*}" "${ARG#*=}" && ARGS+=("${ARG%%=*}=${REPLY}")
                continue
                ;;
            --network=none)
                NETWORKS=$((NETWORKS + 1))
                ;;
            --network=pasta:*)
                NETWORKS=$((NETWORKS + 1))
                PORT="$(adb_port)"
                if [[ ! "${PORT}" =~ ^[0-9]+$ ]]; then
                    armada_log "no adb port; refusing to start the container"
                    armada_end_launch "${NAME}"
                    return 1
                fi
                ARG="$(sed -E 's/,(-[tuTU]|--(tcp|udp)-ports),[^,]+//g' <<< "${ARG}"),-t,127.0.0.1/${PORT}"
                ;;
            --network|--network=*|--net|--net=*|-p|-p=*|--publish|--publish=*|-P|--publish-all|--publish-all=*)
                armada_log "unexpected podman argument ${ARG}; refusing to start the container"
                armada_end_launch "${NAME}"
                return 1
                ;;
        esac
        ARGS+=("${ARG}")
    done
    if [[ "${NETWORKS}" != 1 ]]; then
        armada_log "expected one --network argument, found ${NETWORKS}; refusing to start the container"
        armada_end_launch "${NAME}"
        return 1
    fi
    command podman "${ARGS[@]}" || RET=$?
    # 125 to 127 are podman's and the runtime's own failures, not the container's exit status.
    if (( RET >= 125 && RET <= 127 )) && armada_never_started "${NAME}"; then
        armada_log "podman could not start the container (exit status ${RET})"
        armada_end_launch "${NAME}"
    fi
    return "${RET}"
}

# SDL ignores Steam's virtual gamepad unless Steam's hint for it reaches the game.
if [[ -n "${SDL_GAMECONTROLLER_ALLOW_STEAM_VIRTUAL_GAMEPAD:-}" ]]; then
    LEPTON_ENV_SDL_GAMECONTROLLER_ALLOW_STEAM_VIRTUAL_GAMEPAD="${SDL_GAMECONTROLLER_ALLOW_STEAM_VIRTUAL_GAMEPAD}"
fi

function armada_ext_display()
{
    [[ -n "${ARMADA_EXT_WAYLAND_DISPLAY:-}" && -e "${XDG_RUNTIME_DIR}/${ARMADA_EXT_WAYLAND_DISPLAY}" ]]
}

if armada_wrap setup_podman_mounts "gamepads and the second display"; then
    function setup_podman_mounts()
    {
        valve_setup_podman_mounts "$@"

        # Android 13 moved Ethernet's settings into the Tethering module. Without Lepton's there,
        # Android 14 takes 172.17.0.2 and pasta's adb forward to the container's real address dies.
        # Lepton 3.3.11 mounts it there itself; podman() then leaves this one out.
        local IPCONFIG=/data/misc/apexdata/com.android.tethering/misc/ethernet/ipconfig.txt
        local TARGET="$(data_mount_path)/${IPCONFIG#/data/}"
        if [[ -f "$(prefix)/ipconfig.txt" ]]; then
            mkdir -p "${TARGET%/*}"
            touch "${TARGET}"
            podman_mount_entry "$(prefix)/ipconfig.txt" "${IPCONFIG}" rw
        fi

        # Android 14 turns its screen off after a minute without input it counts, which pauses the app.
        printf '%s\n' \
            'on property:sys.boot_completed=1' \
            '    exec -- /system/bin/settings put system screen_off_timeout 2147483647' \
            >"$(prefix)/armada_stay_awake.rc"
        podman_mount_entry "$(prefix)/armada_stay_awake.rc" /vendor/etc/init/armada_stay_awake.rc ro

        # Android 14's atrace HAL aborts without tracefs, and init restarts it every 5 seconds,
        # each time leaving a core dump on the host. Without access to tracefs, leave it out.
        if [[ ! -r "${ARMADA_TRACEFS:-/sys/kernel/tracing}/events" ]]; then
            : >"$(prefix)/armada_no_atrace.rc"
            podman_mount_entry "$(prefix)/armada_no_atrace.rc" /vendor/etc/init/android.hardware.atrace@1.0-service.rc ro
        fi

        # Steam Input presents every controller as a virtual pad, vendor 28de.
        local SYS_EV EV
        for SYS_EV in /sys/devices/virtual/input/input*/event*; do
            [[ "$(cat "${SYS_EV}/device/id/vendor" 2>/dev/null)" == "28de" ]] || continue
            EV="/dev/input/${SYS_EV##*/}"
            if [[ -r "${EV}" ]]; then
                podman_mount_entry "${EV}" "${EV}" rw
            fi
        done

        if armada_ext_display; then
            podman_mount_entry "${XDG_RUNTIME_DIR}/${ARMADA_EXT_WAYLAND_DISPLAY}" "/waydroid/xdg/wayland-1" rw,U
        fi
    }
fi

if armada_wrap setup_props "phone density, the second display, other apps' windows and frame pacing"; then
    function setup_props()
    {
        valve_setup_props "$@"

        local PROPS_FILE="$(props_file)"
        # Without a density the display HAL falls back to 180 dpi and Android's own UI is half size.
        echo "ro.sf.lcd_density=320" >> "${PROPS_FILE}"
        # Showing only the app's windows, Lepton 14 stops updating the screen when another app's window
        # covers them, such as the file picker. These show all of Android, as in Valve's dev containers.
        if is_app; then
            printf '%s\n' lepton.show_full_ui=true waydroid.background_start=false >> "${PROPS_FILE}"
            # The display HAL realigns its vsync to each presentation feedback, and frames land a refresh
            # early or late. Without the feedback its 120 Hz clock runs steadily and frames go out evenly.
            echo "persist.waydroid.no_presentation=true" >> "${PROPS_FILE}"
        fi
        if armada_ext_display && grep -q '^waydroid.wayland_display=' "${PROPS_FILE}"; then
            echo "waydroid.wayland_display_ext=wayland-1" >> "${PROPS_FILE}"
        fi
    }
fi

if armada_wrap setup_mounts "home folder and SD cards"; then
    function setup_mounts()
    {
        local STAGED
        if is_app && STAGED="$(armada_stage_apk "$(get_apk_path)")"; then
            armada_log "running $(get_apk_path) from ${STAGED}"
            APP_PATH="${STAGED}"
        fi

        # Android leaves /data/media without write access for its owner, and Valve's setup_mounts
        # replaces the media/0 link in it on every launch: without this, every launch after the
        # first boot fails. Android sets the folder's permissions again when it boots.
        local MEDIA
        if declare -F data_mount_path >/dev/null; then
            MEDIA="$(data_mount_path)/media"
            if [[ -d "${MEDIA}" && ! -L "${MEDIA}" && -O "${MEDIA}" && ! -w "${MEDIA}" ]]; then
                chmod u+w "${MEDIA}"
            fi
        fi

        valve_setup_mounts "$@"

        if is_sysbake; then
            return 0
        fi

        # Apps that turn a picked folder back into a file path only accept shared storage.
        local SHARED="$(readlink -f "$(data_mount_path)/media/0")"
        if [[ ! -d "${SHARED}" || "${SHARED}" == / ]]; then
            armada_log "no shared storage at $(data_mount_path)/media/0; skipping: home folder and SD cards"
            return 0
        fi
        rm -rf "${SHARED}/Home"
        ln -s "${HOME}" "${SHARED}/Home"
        if [[ -d "/run/media/${USER}" ]]; then
            rm -rf "${SHARED}/SD cards"
            ln -s "/run/media/${USER}" "${SHARED}/SD cards"
        fi
        podman_mount_entry "${HOME}" "${HOME}" rw
        podman_mount_entry_optional "/run/media/${USER}" "/run/media/${USER}" rw
    }
fi

# A relaunch can reuse the last run's prefix, and Valve appends to its launch script, so the app
# would start twice; Lepton then takes the first copy's death for the app exiting.
if armada_wrap generate_app_launch_rc "a fresh app launch script"; then
    function generate_app_launch_rc()
    {
        rm -f "$(prefix "${1:-}")/lepton_app_launch.rc"
        valve_generate_app_launch_rc "$@"
    }
fi

# Lepton's own grants at install leave All files access off, and turning it on in Android's Settings was
# not saved for the next launch. So it is set before every start, for apps that request it.
if armada_wrap run_app_commands "All files access"; then
    function run_app_commands()
    {
        local APP="${1:-$(get_app_id)}"
        local OP=MANAGE_EXTERNAL_STORAGE
        printf '%s\n' "if dumpsys package ${APP} | grep -q android.permission.${OP}; then appops set --uid ${APP} ${OP} allow; fi"
        valve_run_app_commands "$@"
    }
fi

# Valve clears the baked app after a run under 30 seconds, which drops its folder grants.
if armada_wrap clear_baked_app_data "keeping the baked app after an early exit"; then
    function clear_baked_app_data()
    {
        if [[ "${1:-}" == "early exit" ]]; then
            println "Keeping baked app data after an early exit"
            return 0
        fi
        valve_clear_baked_app_data "$@"
    }
fi

# Lepton 3 also clears the baked app when it removes the launch prefix, which is every exit.
if armada_wrap prepare_baked_data_for_removal "keeping the baked app between launches"; then
    function prepare_baked_data_for_removal()
    {
        if [[ "${FUNCNAME[1]:-}" != remove_prefix ]]; then
            valve_prepare_baked_data_for_removal "$@"
            return
        fi
        local DIR
        for DIR in "$(app_workdir)" "$(data_workdir)"; do
            if [[ -d "${DIR}" ]]; then
                chmod -R 700 "${DIR}"
                rm -rf "${DIR}"
            fi
        done
    }
fi

# Split APKs: base.apk plus the splits listed in .armada-apks beside it.
function get_app_apks()
{
    local APK_PATH="${1:-$(get_apk_path)}"
    local APK_DIR="$(dirname "${APK_PATH}")"
    if [[ "$(basename "${APK_PATH}")" != base.apk || ! -f "${APK_DIR}/.armada-apks" ]]; then
        printf '%s\n' "${APK_PATH}"
        return
    fi
    local NAMES=() FILES=() NAME
    mapfile -t NAMES < "${APK_DIR}/.armada-apks"
    [[ "${NAMES[0]:-}" == base.apk ]] || return 1
    for NAME in "${NAMES[@]}"; do
        [[ "${NAME}" =~ ^[A-Za-z0-9_.-]+\.apk$ && -f "${APK_DIR}/${NAME}" ]] || return 1
        FILES+=("${APK_DIR}/${NAME}")
    done
    printf '%s\n' "${FILES[@]}"
}

# Valve overlays the APK's whole folder onto /data/steam_app. A folder with mounts below it, like
# $HOME, can't be an overlay layer (armada-os/armada#691), and anything else beside the APK shows
# up inside the app. An APK that shares its folder gets one of its own, hardlinked where it can be.
# The folder is per launch context, so two shortcuts to the same app can run side by side.
function armada_stage_apk()
{
    local APK="$1" CONTEXT="${LEPTON_CONTEXT:-}" ENTRY NAME FILES=() STAGE
    local -A OWN=([steam_appid.txt]=1 [UECommandLine.txt]=1 [obb]=1 [.armada-apks]=1)
    [[ "${CONTEXT}" =~ ^[A-Za-z0-9_.-]+$ ]] || return 1
    mapfile -t FILES < <(get_app_apks "${APK}")
    [[ "${#FILES[@]}" -gt 0 ]] || return 1
    for ENTRY in "${FILES[@]}"; do
        OWN["${ENTRY##*/}"]=1
    done

    local SHARED=0
    while IFS= read -r -d '' ENTRY; do
        NAME="${ENTRY##*/}"
        if [[ -z "${OWN[${NAME}]:-}" ]]; then
            SHARED=1
            break
        fi
    done < <(find "${APK%/*}" -mindepth 1 -maxdepth 1 -print0)
    [[ "${SHARED}" == 1 ]] || return 1

    STAGE="${XDG_DATA_HOME:-${HOME}/.local/share}/lepton14-armada/apks/${CONTEXT}"
    rm -rf "${STAGE}"
    mkdir -p "${STAGE}"
    for NAME in "${!OWN[@]}"; do
        ENTRY="${APK%/*}/${NAME}"
        [[ -e "${ENTRY}" ]] || continue
        cp -al "${ENTRY}" "${STAGE}/" 2>/dev/null || cp -a --reflink=auto "${ENTRY}" "${STAGE}/" || return 1
    done
    printf '%s\n' "${STAGE}/${APK##*/}"
}

if armada_wrap get_apk_path "split APKs"; then
    function get_apk_path()
    {
        if [[ -z "${APP_PATH}" && -f "${APP_DIR}/base.apk" ]]; then
            APP_PATH="${APP_DIR}/base.apk"
        fi
        valve_get_apk_path "$@"
    }
fi

# Every split carries the app's id, so Valve's search for the APK to mount as base.apk could settle
# on one of them. From armada-os/armada#1163.
if armada_wrap extract_app_id "split APKs"; then
    function extract_app_id()
    {
        local APK_PATH="${1:-$(get_apk_path)}"
        if [[ "$(basename "${APK_PATH}")" == base.apk || ! -f "$(dirname "${APK_PATH}")/.armada-apks" ]]; then
            valve_extract_app_id "$@"
        fi
    }
fi

if armada_wrap extract_app_hash "split APK change tracking"; then
    function extract_app_hash()
    {
        local APKS=()
        mapfile -t APKS < <(get_app_apks "${1:-$(get_apk_path)}")
        [[ "${#APKS[@]}" -gt 0 ]] || return 1
        if [[ "${#APKS[@]}" == 1 ]]; then
            valve_extract_app_hash "$@"
        else
            sha256sum "${APKS[@]}" | sha256sum | awk '{print $1}'
        fi
    }
fi

# Valve installs only base.apk; the package manager takes a split set's other APKs after it, from
# the folder Valve mounts at /data/steam_app. From armada-os/armada#1163.
if armada_wrap podman_attach "split APK installation"; then
    function podman_attach()
    {
        if [[ " $* " != *" pm install "*" /data/steam_app/base.apk " ]]; then
            valve_podman_attach "$@"
            return
        fi
        local APKS=()
        mapfile -t APKS < <(get_app_apks)
        if [[ "${#APKS[@]}" == 0 ]]; then
            armada_log "bad APK list beside $(get_apk_path)"
            return 1
        fi
        APKS=("${APKS[@]:1}")
        valve_podman_attach "$@" "${APKS[@]/#*\//\/data\/steam_app\/}"
    }
fi
