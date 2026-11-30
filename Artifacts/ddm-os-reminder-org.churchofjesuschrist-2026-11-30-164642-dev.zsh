#!/bin/zsh --no-rcs
# shellcheck shell=bash

####################################################################################################
#
# DDM OS Reminder
# https://snelson.us/ddm
#
# Mac Admins’ new favorite, MDM-agnostic, “set-it-and-forget-it” end-user messaging for Apple’s
# Declarative Device Management-enforced macOS update deadlines.
#
# While Apple's Declarative Device Management (DDM) provides Mac Admins a powerful method to enforce
# macOS updates, its built-in notification tends to be too subtle for most Mac Admins.
#
# DDM OS Reminder evaluates recent DDM declaration state in `/var/log/install.log`, prefers the most
# authoritative declaration entries, safely handles padded enforcement dates, and leverages a
# swiftDialog-enabled script and LaunchDaemon pair to dynamically deliver a more prominent end-user
# message of when the user’s Mac needs to be updated to comply with DDM-enforced macOS update deadlines.
#
####################################################################################################



####################################################################################################
#
# Global Variables
#
####################################################################################################

export PATH=/usr/bin:/bin:/usr/sbin:/sbin

# Script Version
scriptVersion="5.4.0b2"

# Client-side Log
scriptLog="/var/log/org.churchofjesuschrist.log"

# Minimum Required Version of swiftDialog
swiftDialogMinimumRequiredVersion="3.1.0.4994"

# swiftDialog CLI (root-owned app bundle path; independent of /usr/local ownership)
dialogBinary="/Library/Application Support/Dialog/Dialog.app/Contents/MacOS/dialogcli"

# Load is-at-least for version comparison
autoload -Uz is-at-least



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# MDM Script Parameters
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Parameter 4: Configuration Files to Reset (i.e., All (default when blank) | LaunchDaemon | Script | Uninstall ); any other value resets nothing
resetConfiguration="${4:-"All"}"

# Parameter 5: Fallback Required macOS Version (i.e., 26.6)
fallbackVersionString="${5:-}"

# Parameter 6: Fallback Enforcement Deadline (i.e., 2026-08-04T18:00:00 in each Mac's local time, like DDM's EnforcedInstallDate; 2026-08-04T22:00:00Z is UTC)
fallbackEnforcedInstallDate="${6:-}"



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Organization Variables
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Organization’s Script Human-readable Name
humanReadableScriptName="DDM OS Reminder"

# Organization’s Reverse Domain Name Notation (i.e., com.company.division; used for plist domains)
reverseDomainNameNotation="org.churchofjesuschrist"

# Organization’s Script Name
organizationScriptName="dor"

# Organization’s Directory (i.e., where your client-side scripts reside)
organizationDirectory="/Library/Management/${reverseDomainNameNotation}"
dormScriptPath="${organizationDirectory}/${organizationScriptName}.zsh"
dorStarterPath="${organizationDirectory}/dor-starter.zsh"
dorStatePlistPath="${organizationDirectory}/dor-state.plist"
dorPidFilePath="${organizationDirectory}/dor.pid"
dorAggressiveKillSwitchPath="${organizationDirectory}/dor-aggressive-kill"
dorFallbackDeclarationPlistPath="${organizationDirectory}/dor-fallback-declaration.plist"

# LaunchDaemon Name & Path
launchDaemonLabel="${reverseDomainNameNotation}.${organizationScriptName}"
launchDaemonPath="/Library/LaunchDaemons/${launchDaemonLabel}.plist"



####################################################################################################
#
# Functions
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Client-side Logging
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function updateScriptLog() {
    echo "${organizationScriptName}  ($scriptVersion): $( date +%Y-%m-%d\ %H:%M:%S ) - ${1}" | tee -a "${scriptLog}"
}

function preFlight()    { updateScriptLog "[PRE-FLIGHT]      ${1}"; }
function logComment()   { updateScriptLog "                  ${1}"; }
function notice()       { updateScriptLog "[NOTICE]          ${1}"; }
function info()         { updateScriptLog "[INFO]            ${1}"; }
function errorOut()     { updateScriptLog "[ERROR]           ${1}"; }
function error()        { updateScriptLog "[ERROR]           ${1}"; let errorCount++; }
function warning()      { updateScriptLog "[WARNING]         ${1}"; let errorCount++; }
function fatal()        { updateScriptLog "[FATAL ERROR]     ${1}"; exit 1; }
function quitOut()      { updateScriptLog "[QUIT]            ${1}"; }



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Runtime Asset Cleanup
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function removeDeployedRuntimeAssets() {
    local removalMode="${1:-}"
    local runtimeAssetPath=""
    local runtimeAssetPaths=(
        "${dormScriptPath}"
        "${dorStarterPath}"
        "${dorPidFilePath}"
        "${dorFallbackDeclarationPlistPath}"
    )

    # Support suppression and scheduler state survive redeployment; only Uninstall removes them
    if [[ "${removalMode}" == "redeploy" ]]; then
        if [[ -e "${dorAggressiveKillSwitchPath}" ]]; then
            notice "Preserving aggressive-mode support kill switch '${dorAggressiveKillSwitchPath}'; aggressive mode stays suppressed until support removes it."
        fi
    else
        # Cached branding icons are only an offline fallback; redeploys keep them
        runtimeAssetPaths+=( "${dorStatePlistPath}" "${dorAggressiveKillSwitchPath}" "${organizationDirectory}"/dor-icon-*(N) )
    fi

    stopActiveReminderRuntime

    # Threshold delivery records prevent duplicate reminders; a cleared schedule lets the refreshed heartbeat run promptly
    if [[ "${removalMode}" == "redeploy" && -f "${dorStatePlistPath}" ]]; then
        if /usr/libexec/PlistBuddy -c "Print" "${dorStatePlistPath}" >/dev/null 2>&1; then
            notice "Preserving scheduler state '${dorStatePlistPath}'; pre-deadline threshold delivery and Update Tonight suppression records carry across redeployment."
            if /usr/libexec/PlistBuddy -c "Print :NextScheduledReminder" "${dorStatePlistPath}" >/dev/null 2>&1; then
                if /usr/libexec/PlistBuddy -c "Delete :NextScheduledReminder" "${dorStatePlistPath}" >/dev/null 2>&1; then
                    notice "Cleared NextScheduledReminder so the refreshed heartbeat evaluates reminders immediately."
                else
                    warning "Unable to clear NextScheduledReminder in '${dorStatePlistPath}'."
                fi
            fi
        else
            warning "Scheduler state '${dorStatePlistPath}' is unreadable; leaving it for runtime quarantine."
        fi
    fi

    for runtimeAssetPath in "${runtimeAssetPaths[@]}"; do
        if [[ ! -e "${runtimeAssetPath}" && ! -L "${runtimeAssetPath}" ]]; then
            logComment "Runtime asset not present: '${runtimeAssetPath}'"
            continue
        fi

        logComment "Removing '${runtimeAssetPath}' … "
        if rm -f "${runtimeAssetPath}" 2>/dev/null; then
            logComment "Removed '${runtimeAssetPath}'"
        else
            warning "Failed to remove '${runtimeAssetPath}'"
        fi
    done
}

function collectDescendantPids() {
    local parentPid="${1}"
    local childPid=""
    local -a childPids=()

    childPids=( "${(@f)$(pgrep -P "${parentPid}" 2>/dev/null || true)}" )
    for childPid in "${childPids[@]}"; do
        [[ "${childPid}" =~ ^[0-9]+$ ]] || continue
        collectDescendantPids "${childPid}"
        echo "${childPid}"
    done
}

function stopActiveReminderRuntime() {
    local runtimePid=""
    local runtimeCommand=""
    local currentCommand=""
    local processPid=""
    local processStillRunning="NO"
    local attempt=0
    local -a descendantPids=()
    local -a runtimeProcessPids=()
    local -A runtimeProcessCommands=()

    [[ -f "${dorPidFilePath}" ]] || return 0

    runtimePid="$(head -n 1 "${dorPidFilePath}" 2>/dev/null || true)"
    if [[ ! "${runtimePid}" =~ ^[0-9]+$ ]] || (( runtimePid <= 1 )); then
        warning "Invalid active-runtime PID in '${dorPidFilePath}'; refusing to terminate any process."
        return 0
    fi

    if ! kill -0 "${runtimePid}" >/dev/null 2>&1; then
        logComment "Runtime PID ${runtimePid} is no longer active; stale PID file will be removed."
        return 0
    fi

    runtimeCommand="$(ps -p "${runtimePid}" -o command= 2>/dev/null || true)"
    if [[ "${runtimePid}" == "$$" || "${runtimeCommand}" != *"${dormScriptPath}"* ]]; then
        warning "PID ${runtimePid} does not match deployed DDM OS Reminder runtime '${dormScriptPath}'; refusing to terminate it."
        return 0
    fi

    descendantPids=( "${(@f)$(collectDescendantPids "${runtimePid}")}" )
    runtimeProcessPids=( "${descendantPids[@]}" "${runtimePid}" )
    notice "Stopping active DDM OS Reminder runtime PID ${runtimePid} before replacing runtime assets."

    for processPid in "${runtimeProcessPids[@]}"; do
        [[ "${processPid}" =~ ^[0-9]+$ ]] || continue
        runtimeProcessCommands["${processPid}"]="$(ps -p "${processPid}" -o command= 2>/dev/null || true)"
        kill -TERM "${processPid}" >/dev/null 2>&1 || true
    done

    for (( attempt = 0; attempt < 20; attempt++ )); do
        processStillRunning="NO"
        for processPid in "${runtimeProcessPids[@]}"; do
            [[ "${processPid}" =~ ^[0-9]+$ ]] || continue
            if kill -0 "${processPid}" >/dev/null 2>&1; then
                processStillRunning="YES"
                break
            fi
        done
        [[ "${processStillRunning}" == "NO" ]] && break
        sleep 0.25
    done

    if [[ "${processStillRunning}" == "YES" ]]; then
        for processPid in "${runtimeProcessPids[@]}"; do
            [[ "${processPid}" =~ ^[0-9]+$ ]] || continue
            kill -0 "${processPid}" >/dev/null 2>&1 || continue
            currentCommand="$(ps -p "${processPid}" -o command= 2>/dev/null || true)"
            if [[ -n "${currentCommand}" && "${currentCommand}" == "${runtimeProcessCommands["${processPid}"]:-}" ]]; then
                warning "Owned DDM OS Reminder process PID ${processPid} did not exit after TERM; forcing termination."
                kill -KILL "${processPid}" >/dev/null 2>&1 || true
            else
                warning "Process PID ${processPid} changed after the termination request; refusing forced termination."
            fi
        done
        sleep 0.25
    fi

    notice "Completed active DDM OS Reminder runtime shutdown request for PID ${runtimePid}."
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# MDM Fallback Requirement
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function isValidFallbackVersionString() {
    local value="${1}"
    local versionRegex='^[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?$'

    [[ -n "${value}" && "${value}" =~ ${versionRegex} ]]
}

function isValidCivilDate() {
    local year="${1}"
    local month="${2}"
    local day="${3}"
    local daysInMonth=31

    (( month >= 1 && month <= 12 && day >= 1 )) || return 1

    case "${month}" in
        2)
            daysInMonth=28
            if (( (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 )); then
                daysInMonth=29
            fi
            ;;
        4|6|9|11)
            daysInMonth=30
            ;;
    esac

    (( day <= daysInMonth ))
}

function isValidFallbackEnforcementDate() {
    local value="${1}"
    local timestampRegex='^(([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2}))(Z|[+-]([0-9]{2}):([0-9]{2}))?$'
    local year=0
    local month=0
    local day=0
    local hour=0
    local minute=0
    local second=0
    local timezoneSuffix=""
    local offsetHours=0
    local offsetMinutes=0

    [[ "${value}" =~ ${timestampRegex} ]] || return 1

    year=$(( 10#${match[2]} ))
    month=$(( 10#${match[3]} ))
    day=$(( 10#${match[4]} ))
    hour=$(( 10#${match[5]} ))
    minute=$(( 10#${match[6]} ))
    second=$(( 10#${match[7]} ))
    timezoneSuffix="${match[8]}"
    offsetHours=$(( 10#${match[9]:-0} ))
    offsetMinutes=$(( 10#${match[10]:-0} ))

    isValidCivilDate "${year}" "${month}" "${day}" || return 1
    (( hour <= 23 && minute <= 59 && second <= 59 )) || return 1

    if [[ "${timezoneSuffix}" != "Z" ]]; then
        (( offsetHours <= 23 && offsetMinutes <= 59 )) || return 1
    fi

    return 0
}

function fallbackEnforcementEpoch() {
    local value="${1}"
    local normalizedValue=""

    # Zone-less values are device-local, matching Apple's DDM EnforcedInstallDate
    if [[ "${value}" == *Z ]]; then
        normalizedValue="${value%Z}+0000"
    elif [[ "${value}" =~ '^(.*T[0-9]{2}:[0-9]{2}:[0-9]{2})([+-][0-9]{2}):([0-9]{2})$' ]]; then
        normalizedValue="${match[1]}${match[2]}${match[3]}"
    else
        date -jf '%Y-%m-%dT%H:%M:%S' "${value}" '+%s' 2>/dev/null
        return
    fi

    date -jf '%Y-%m-%dT%H:%M:%S%z' "${normalizedValue}" '+%s' 2>/dev/null
}

function removeFallbackDeclarationPlist() {
    local removalReason="${1}"

    if [[ ! -e "${dorFallbackDeclarationPlistPath}" && ! -L "${dorFallbackDeclarationPlistPath}" ]]; then
        logComment "DDM Emergency Fallback plist not present: '${dorFallbackDeclarationPlistPath}'"
        return 0
    fi

    if rm -f "${dorFallbackDeclarationPlistPath}" 2>/dev/null; then
        notice "Removed DDM Emergency Fallback plist (${removalReason}): '${dorFallbackDeclarationPlistPath}'"
        return 0
    fi

    warning "Failed to remove DDM Emergency Fallback plist '${dorFallbackDeclarationPlistPath}'"
    return 1
}

function writeFallbackDeclarationPlist() {
    local temporaryPath=""
    local plistValidationOutput=""
    local plistPermissions=""
    local writeAction="Created"
    local fallbackEpoch=""

    [[ -e "${dorFallbackDeclarationPlistPath}" || -L "${dorFallbackDeclarationPlistPath}" ]] && writeAction="Replaced"

    temporaryPath="$(/usr/bin/mktemp "${dorFallbackDeclarationPlistPath}.tmp.XXXXXX" 2>/dev/null)"
    if [[ -z "${temporaryPath}" || ! -f "${temporaryPath}" ]]; then
        fatal "Unable to create temporary DDM Emergency Fallback plist beside '${dorFallbackDeclarationPlistPath}'."
    fi

    if ! /usr/bin/plutil -create xml1 "${temporaryPath}" \
        || ! /usr/bin/plutil -insert SchemaVersion -integer 1 "${temporaryPath}" \
        || ! /usr/bin/plutil -insert VersionString -string "${fallbackVersionString}" "${temporaryPath}" \
        || ! /usr/bin/plutil -insert BuildVersionString -string "(null)" "${temporaryPath}" \
        || ! /usr/bin/plutil -insert EnforcedInstallDate -string "${fallbackEnforcedInstallDate}" "${temporaryPath}" \
        || ! /usr/bin/plutil -insert Source -string "JamfProScriptParameters" "${temporaryPath}"; then
        rm -f "${temporaryPath}" 2>/dev/null || true
        fatal "Unable to write temporary DDM Emergency Fallback plist."
    fi

    if ! plistValidationOutput="$(/usr/bin/plutil -lint "${temporaryPath}" 2>&1)"; then
        rm -f "${temporaryPath}" 2>/dev/null || true
        fatal "DDM Emergency Fallback plist validation failed: ${plistValidationOutput:-no plutil output}"
    fi

    if ! chown root:wheel "${temporaryPath}" || ! chmod 644 "${temporaryPath}"; then
        rm -f "${temporaryPath}" 2>/dev/null || true
        fatal "Unable to secure temporary DDM Emergency Fallback plist."
    fi

    plistPermissions="$(/usr/bin/stat -f '%Su:%Sg %Lp' "${temporaryPath}" 2>/dev/null)"
    if [[ "${plistPermissions}" != "root:wheel 644" ]]; then
        rm -f "${temporaryPath}" 2>/dev/null || true
        fatal "Unexpected DDM Emergency Fallback plist ownership or mode '${plistPermissions:-unknown}'; expected 'root:wheel 644'."
    fi

    if ! mv -f "${temporaryPath}" "${dorFallbackDeclarationPlistPath}"; then
        rm -f "${temporaryPath}" 2>/dev/null || true
        fatal "Unable to atomically replace DDM Emergency Fallback plist '${dorFallbackDeclarationPlistPath}'."
    fi

    notice "${writeAction} DDM Emergency Fallback plist: '${dorFallbackDeclarationPlistPath}'"
    info "DDM Emergency Fallback configuration: VersionString=${fallbackVersionString}; EnforcedInstallDate=${fallbackEnforcedInstallDate}; Source=JamfProScriptParameters"

    if [[ ! "${fallbackEnforcedInstallDate}" =~ '(Z|[+-][0-9]{2}:[0-9]{2})$' ]]; then
        info "DDM Emergency Fallback deadline has no timezone; each Mac reads it in its own local time (this Mac: UTC$(date +%z))."
    fi

    fallbackEpoch="$(fallbackEnforcementEpoch "${fallbackEnforcedInstallDate}")"
    if [[ "${fallbackEpoch}" == <-> ]] && (( fallbackEpoch <= $(date +%s) )); then
        warning "DDM Emergency Fallback deadline '${fallbackEnforcedInstallDate}' is already in the past ($(date -r "${fallbackEpoch}" '+%Y-%m-%d %H:%M:%S %z') on this Mac); if selected, it starts in past-deadline mode."
        notice "Next step: confirm Parameter 6. A deadline without a timezone is each Mac's local time, like DDM's EnforcedInstallDate; a trailing 'Z' means UTC."
    fi
}

function applyFallbackDeclarationParameters() {
    if [[ -z "${fallbackVersionString}" && -z "${fallbackEnforcedInstallDate}" ]]; then
        removeFallbackDeclarationPlist "intentionally disabled by blank Parameters 5 and 6"
        return
    fi

    if [[ -z "${fallbackVersionString}" || -z "${fallbackEnforcedInstallDate}" ]]; then
        warning "Rejected partial DDM Emergency Fallback; Parameters 5 and 6 must both be populated."
        notice "Next step: populate both Parameter 5 (macOS version) and Parameter 6 (deadline), or leave both blank to disable DDM Emergency Fallback."
        removeFallbackDeclarationPlist "partial parameter pair rejected"
        return
    fi

    if ! isValidFallbackVersionString "${fallbackVersionString}"; then
        warning "Rejected malformed DDM Emergency Fallback version from Parameter 5: '${fallbackVersionString}'"
        notice "Next step: set Parameter 5 to a macOS version such as '26.1' or '15.7.2'."
        removeFallbackDeclarationPlist "malformed version rejected"
        return
    fi

    if ! isValidFallbackEnforcementDate "${fallbackEnforcedInstallDate}"; then
        warning "Rejected malformed DDM Emergency Fallback deadline from Parameter 6: '${fallbackEnforcedInstallDate}'"
        notice "Next step: set Parameter 6 to an ISO 8601 deadline, such as '2026-11-02T17:00:00' (each Mac's local time, like DDM's EnforcedInstallDate), '2026-11-02T22:00:00Z' (UTC), or '2026-11-02T17:00:00-05:00'."
        removeFallbackDeclarationPlist "malformed deadline rejected"
        return
    fi

    writeFallbackDeclarationPlist
}

function isDDMOSReminderLaunchDaemonPlist() {
    local candidatePath="${1}"
    local candidateLabel=""
    local programArguments=""

    [[ -f "${candidatePath}" ]] || return 1
    [[ "${candidatePath}" == *.dor.plist ]] || return 1
    [[ "${candidatePath}" == "${launchDaemonPath}" ]] && return 0

    candidateLabel="$(/usr/libexec/PlistBuddy -c "Print :Label" "${candidatePath}" 2>/dev/null || true)"
    programArguments="$(/usr/libexec/PlistBuddy -c "Print :ProgramArguments" "${candidatePath}" 2>/dev/null || true)"

    [[ "${candidateLabel}" == *.dor ]] || return 1
    [[ "${programArguments}" == *"/Library/Management/"* ]] || return 1
    if [[ "${programArguments}" == *"/dor-starter.zsh"* || "${programArguments}" == *"/dor.zsh"* ]]; then
        return 0
    fi

    return 1
}

function discoverDDMOSReminderLaunchDaemonPaths() {
    local candidatePath=""
    local -A discoveredPaths=()

    setopt local_options null_glob

    for candidatePath in "${launchDaemonPath}" /Library/LaunchDaemons/*.dor.plist; do
        [[ -n "${discoveredPaths["${candidatePath}"]:-}" ]] && continue

        if [[ "${candidatePath}" == "${launchDaemonPath}" ]] || isDDMOSReminderLaunchDaemonPlist "${candidatePath}"; then
            discoveredPaths["${candidatePath}"]="YES"
            echo "${candidatePath}"
        fi
    done
}

function launchDaemonLabelForPath() {
    local daemonPath="${1}"
    local daemonLabel=""

    if [[ -f "${daemonPath}" ]]; then
        daemonLabel="$(/usr/libexec/PlistBuddy -c "Print :Label" "${daemonPath}" 2>/dev/null || true)"
    fi

    if [[ -z "${daemonLabel}" && "${daemonPath}" == "${launchDaemonPath}" ]]; then
        daemonLabel="${launchDaemonLabel}"
    fi

    if [[ -z "${daemonLabel}" ]]; then
        daemonLabel="${daemonPath:t:r}"
    fi

    echo "${daemonLabel}"
}

function unloadAndRemoveLaunchDaemon() {
    local daemonPath="${1}"
    local daemonLabel=""

    [[ -n "${daemonPath}" ]] || return 0

    daemonLabel="$(launchDaemonLabelForPath "${daemonPath}")"
    if [[ -n "${daemonLabel}" ]]; then
        logComment "Unload LaunchDaemon label '${daemonLabel}' … "
        launchctl bootout "system/${daemonLabel}" >/dev/null 2>&1 || true
    fi

    if [[ -f "${daemonPath}" ]]; then
        logComment "Unload LaunchDaemon plist '${daemonPath}' … "
        launchctl bootout system "${daemonPath}" >/dev/null 2>&1 || true
        logComment "Removing '${daemonPath}' … "
        if rm -f "${daemonPath}" 2>/dev/null; then
            logComment "Removed '${daemonPath}'"
        else
            warning "Failed to remove '${daemonPath}'"
        fi
    else
        logComment "LaunchDaemon plist not present: '${daemonPath}'"
    fi
}

function resetLaunchDaemons() {
    local resetAction="${1:-Reset}"
    local daemonPath=""
    local -a daemonPaths=()

    info "${resetAction} LaunchDaemon … "
    launchDaemonStatus || true

    daemonPaths=("${(@f)$(discoverDDMOSReminderLaunchDaemonPaths)}")
    for daemonPath in "${daemonPaths[@]}"; do
        unloadAndRemoveLaunchDaemon "${daemonPath}"
    done

    launchDaemonStatus || true
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Reset Configuration
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function resetConfiguration() {

    local ownedAssetPath=""

    notice "Reset Configuration: ${1}"

    # Ensure the directory exists
    mkdir -p "${organizationDirectory}"

    # Secure ownership of this project's assets only; other tools may share the organization directory
    chown root:wheel "${organizationDirectory}"
    [[ -d "${organizationDirectory}/${reverseDomainNameNotation}" ]] && chown root:wheel "${organizationDirectory}/${reverseDomainNameNotation}"
    for ownedAssetPath in "${dormScriptPath}" "${dorStarterPath}" "${dorStatePlistPath}" "${dorPidFilePath}" "${dorAggressiveKillSwitchPath}" "${dorFallbackDeclarationPlistPath}"; do
        [[ -e "${ownedAssetPath}" || -L "${ownedAssetPath}" ]] && chown -h root:wheel "${ownedAssetPath}"
    done

    # Secure directory permissions (no world-writable bits)
    [[ -d "${organizationDirectory}" ]] && chmod 755 "${organizationDirectory}"
    [[ -d "${organizationDirectory}/${reverseDomainNameNotation}" ]] && chmod 755 "${organizationDirectory}/${reverseDomainNameNotation}"

    case ${1} in

        "All" )

            info "Reset All Configuration Files … "

            # Reset LaunchDaemon
            resetLaunchDaemons "Reset"

            # Reset Script
            info "Reset Script … "
            removeDeployedRuntimeAssets "redeploy"
            ;;

        "LaunchDaemon" )

            resetLaunchDaemons "Reset"
            ;;

        "Script" )

            # Unload heartbeat first so it cannot relaunch the old runtime after scheduler state is cleared
            info "Unload LaunchDaemon … "
            unloadAndRemoveLaunchDaemon "${launchDaemonPath}"

            info "Reset Script … "
            removeDeployedRuntimeAssets "redeploy"
            ;;

        "Uninstall" )

            warning "*** UNINSTALLING ${humanReadableScriptName} ***"

            # Uninstall LaunchDaemon
            resetLaunchDaemons "Uninstall"

            # Uninstall Script
            info "Uninstall Script … "
            removeDeployedRuntimeAssets

            # Remove legacy nested directory if it exists and is empty (pre-v1.3.0 cleanup)
            if [[ -d "${organizationDirectory}/${reverseDomainNameNotation}" ]]; then
                if [[ -z "$(ls -A "${organizationDirectory}/${reverseDomainNameNotation}")" ]]; then
                    logComment "Removing legacy nested directory: ${organizationDirectory}/${reverseDomainNameNotation}"
                    rmdir "${organizationDirectory}/${reverseDomainNameNotation}"
                    logComment "Removed legacy nested directory"
                else
                    logComment "Legacy nested directory not empty; leaving intact: ${organizationDirectory}/${reverseDomainNameNotation}"
                fi
            fi

            # Remove organization directory if empty
            if [[ -d "${organizationDirectory}" ]]; then
                if [[ -z "$(ls -A "${organizationDirectory}")" ]]; then
                    logComment "Removing empty organization directory: ${organizationDirectory}"
                    rmdir "${organizationDirectory}"
                    logComment "Removed empty organization directory"
                else
                    logComment "Organization directory not empty; other management files may still exist — leaving intact: ${organizationDirectory}"
                fi
            fi

            # Exit
            logComment "Uninstalled all ${humanReadableScriptName} configuration files"
            notice "Thanks for trying ${humanReadableScriptName}!"
            exit 0
            ;;
            
        * )

            warning "None of the expected reset options was entered; don't reset anything"
            ;;

    esac

}

function installRuntimeScriptAtomically() {
    local temporaryPath="${1}"
    local targetPath="${2}"
    local syntaxOutput=""

    logComment "Setting permissions …"
    if ! chown root:wheel "${temporaryPath}" || ! chmod 755 "${temporaryPath}"; then
        rm -f "${temporaryPath}" 2>/dev/null || true
        fatal "Unable to set root:wheel 0755 on '${temporaryPath}'."
    fi

    if ! syntaxOutput="$(/bin/zsh -n "${temporaryPath}" 2>&1)"; then
        syntaxOutput="${syntaxOutput//$'\n'/; }"
        rm -f "${temporaryPath}" 2>/dev/null || true
        fatal "Generated script failed syntax validation for '${targetPath}': ${syntaxOutput:-no zsh output}"
    fi

    # Atomic replacement keeps a running heartbeat from launching a partially written script
    if ! mv -f "${temporaryPath}" "${targetPath}"; then
        rm -f "${temporaryPath}" 2>/dev/null || true
        fatal "Unable to atomically replace '${targetPath}'."
    fi
}

function createDDMOSReminderScript() {

    local dormTemporaryPath=""

    notice "Create '${humanReadableScriptName}' script: ${dormScriptPath}"

    dormTemporaryPath="$(/usr/bin/mktemp "${dormScriptPath}.tmp.XXXXXX" 2>/dev/null)"
    if [[ -z "${dormTemporaryPath}" || ! -f "${dormTemporaryPath}" ]]; then
        fatal "Unable to create temporary script beside '${dormScriptPath}'."
    fi

(
cat <<'ENDOFSCRIPT'
#!/bin/zsh --no-rcs
# shellcheck shell=bash

####################################################################################################
#
# Declarative Device Management macOS Reminder: End-user Message
#
# http://snelson.us/ddm
#
####################################################################################################



####################################################################################################
#
# Global Variables
#
####################################################################################################

export PATH=/usr/bin:/bin:/usr/sbin:/sbin

# Script Version
scriptVersion="5.4.0b2"

# Client-side Log
scriptLog="/var/log/org.churchofjesuschrist.log"

# Install.log parsing
# `installLogPathOverride` is an internal fixture-testing hook for local validation only.
# It is not a supported admin preference or deployment setting.
installLogPath="${installLogPathOverride:-/var/log/install.log}"
# `ddmStatePersistencePlistPathOverride` is an internal fixture-testing hook for local validation only.
# It is not a supported admin preference or deployment setting.
ddmStatePersistencePlistPath="${ddmStatePersistencePlistPathOverride:-/var/db/softwareupdate/SoftwareUpdateDDMStatePersistence.plist}"
ddmStatePersistenceStatus=""
ddmResolverLookbackLines=4000
ddmResolverStatus=""
ddmResolverReason=""
ddmResolverSource=""
ddmResolverSuppressionType=""
normalDDMResolverStatus=""
normalDDMResolverReason=""
normalDDMResolverSource=""
ddmDeclarationLogTimestamp=""
ddmDeclarationRawLine=""
ddmBuildVersionString=""
ddmResolvedPaddedEpoch=""
ddmResolvedPaddedRawLine=""
ddmResolverFailureMarker=""
ddmResolverConflictSummary=""
ddmResolverNextStep=""
noReminderLevel=""
noReminderReason=""
noReminderNextStep=""
loggedDialogLanguageDecision=""
ddmResolverConflictContext=""
ddmResolverIgnoredInvalidSummary=""
ddmResolverIgnoredInvalidContext=""
ddmResolverUncorroboratedSummary=""
ddmLogTimestampRegex='^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}(:[0-9]{2})?$'
typeset -ga ddmRecentInstallLogWindow=()
typeset -gA ddmTimestampEpochCache=()
typeset -gA ddmInvalidCandidateContexts=()
typeset -gA ddmStatePersistenceSignatures=()
typeset -gA ddmUncorroboratedCandidates=()
ddmSoftwareUpdatedSenderRegex='^[^ ]+ [^ ]+ [^ ]+ softwareupdated\[[0-9]+\]: '

# Load is-at-least for version comparison
autoload -Uz is-at-least



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Organization Variables
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Organization’s Script Human-readable Name
humanReadableScriptName="DDM OS Reminder End-user Message"

# Organization’s Reverse Domain Name Notation (i.e., com.company.division; used for plist domains)
reverseDomainNameNotation="org.churchofjesuschrist"

# Organization’s Script Name
organizationScriptName="dorm"

# Preference plist domains
preferenceDomain="${reverseDomainNameNotation}.${organizationScriptName}"
managedPreferencesPlist="/Library/Managed Preferences/${preferenceDomain}"
localPreferencesPlist="/Library/Preferences/${preferenceDomain}"
deploymentScriptDirectory="/Library/Management/${reverseDomainNameNotation}"
dorScriptPath="${deploymentScriptDirectory}/dor.zsh"
dorStarterPath="${deploymentScriptDirectory}/dor-starter.zsh"
dorStatePlistPath="${deploymentScriptDirectory}/dor-state.plist"
dorPidFilePath="${deploymentScriptDirectory}/dor.pid"
aggressiveModeKillSwitchPath="${deploymentScriptDirectory}/dor-aggressive-kill"
dorFallbackDeclarationPlistPath="${deploymentScriptDirectory}/dor-fallback-declaration.plist"
dorLaunchDaemonLabel="${reverseDomainNameNotation}.dor"
dorLaunchDaemonPath="/Library/LaunchDaemons/${dorLaunchDaemonLabel}.plist"
launchSource="${DOR_LAUNCH_SOURCE:-manual}"
isDemoModeRequested="NO"
[[ "${1:-}" == "demo" ]] && isDemoModeRequested="YES"
schedulerEnabledForCurrentRun="NO"
[[ "${launchSource}" == "starter" && "${isDemoModeRequested}" != "YES" ]] && schedulerEnabledForCurrentRun="YES"
launchReason="${DOR_LAUNCH_REASON:-}"
reevaluationRun="NO"
reevaluationLabel=""
if [[ "${schedulerEnabledForCurrentRun}" == "YES" ]]; then
    case "${launchReason}" in
        postBoot          ) reevaluationRun="YES"; reevaluationLabel="Post-boot" ;;
        declarationChange ) reevaluationRun="YES"; reevaluationLabel="Declaration-change" ;;
    esac
fi
activeDialogPid=""
activeDialogMonitorPid=""
dialogRuntimeDirectory=""
runtimeTerminationInProgress="NO"
nextReminderScheduleMode="baseline"
nextReminderScheduleEpoch=""
nextReminderScheduleReason="Baseline reminder schedule"
dailyReminderTimesResolvedCSV=""
minutesBeforeDeadlineReminderScheduleResolvedCSV=""
normalizedDailyReminderTimesCSV=""
normalizedMinuteThresholdScheduleCSV=""
preDeadlineThresholdReminderMode="NO"
preDeadlineThresholdMinutes=""
preDeadlineThresholdMinutesRemaining=""
preDeadlineThresholdSignature=""
preDeadlineThresholdDeliveredCSV=""
preDeadlineThresholdSkippedCSV=""
ownsDorPidFile="NO"
stalePidReason=""
typeset -ga dailyReminderTimesResolved=()
typeset -ga minutesBeforeDeadlineReminderScheduleResolved=()

# NOTE: All configurable preferences (days to deadline, blurscreen threshold, disk
# space, meeting delay, format strings, icons, etc.) are now defined in the
# preferenceConfiguration map below and loaded via loadPreferenceOverrides()
# to support managed and local plist overrides.

# Past Deadline runtime state
pastDeadlineRestartEffective="Off"
pastDeadlineRestartSuppressedForUptime="NO"
aggressiveModeActive="NO"
aggressiveModeKillSwitchDetected="NO"
aggressiveModeHoursPastDeadline="0"
dialogLanguage="en"
deadlineFormatLanguageCode="en"
relativeDeadlineTimeFormatHumanReadable="+%-l:%M %p"
declare -A preferenceExplicitlySet=()
declare -A dateFormatDeadlineHumanReadableLocalized=()
typeset -ga dynamicLocalizedPreferenceVariables=()
preferencePlistReadValue=""
preferencePlistReadDisturbed="false"



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Uptime Variables
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

lastBootTime=$( sysctl kern.boottime | awk -F'[ |,]' '{print $5}' )
currentTime=$( date +"%s" )
upTimeRaw=$((currentTime-lastBootTime))
upTimeMin=$((upTimeRaw/60))
upTimeDays=$((upTimeMin / 1440))
upTimeHoursRemainder=$(((upTimeMin % 1440) / 60))
upTimeMinutesRemainder=$((upTimeMin % 60))
uptimeHumanReadable=""

if [[ "${upTimeDays}" -gt 0 ]]; then
    if [[ "${upTimeDays}" -eq 1 ]]; then
        uptimeHumanReadable="1 day"
    else
        uptimeHumanReadable="${upTimeDays} days"
    fi
fi

if [[ "${upTimeHoursRemainder}" -gt 0 ]]; then
    if [[ -n "${uptimeHumanReadable}" ]]; then
        uptimeHumanReadable="${uptimeHumanReadable}, "
    fi

    if [[ "${upTimeHoursRemainder}" -eq 1 ]]; then
        uptimeHumanReadable="${uptimeHumanReadable}1 hour"
    else
        uptimeHumanReadable="${uptimeHumanReadable}${upTimeHoursRemainder} hours"
    fi
fi

if [[ "${upTimeMinutesRemainder}" -gt 0 ]]; then
    if [[ -n "${uptimeHumanReadable}" ]]; then
        uptimeHumanReadable="${uptimeHumanReadable}, "
    fi

    if [[ "${upTimeMinutesRemainder}" -eq 1 ]]; then
        uptimeHumanReadable="${uptimeHumanReadable}1 minute"
    else
        uptimeHumanReadable="${uptimeHumanReadable}${upTimeMinutesRemainder} minutes"
    fi
fi

if [[ -z "${uptimeHumanReadable}" ]]; then
    uptimeHumanReadable="less than 1 minute"
fi



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Free Disk Space Variables (inspired by Mac Health Check)
# Prefer Finder-aligned available capacity when JXA returns sane values (thanks, @huexley!);
# fall back to diskutil when the Foundation query is unavailable or reports 0.
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

# Logging helpers are not defined yet; queue messages and log them after the preamble
diskSpaceQueryWarning=""
diskSpaceQueryError=""

diskRawValues=$(osascript -l JavaScript -e "ObjC.import('Foundation'); var url = \$.NSURL.fileURLWithPath('/'); var result = url.resourceValuesForKeysError(['NSURLVolumeAvailableCapacityForImportantUsageKey','NSURLVolumeTotalCapacityKey'], null); [result.valueForKey('NSURLVolumeAvailableCapacityForImportantUsageKey').js, result.valueForKey('NSURLVolumeTotalCapacityKey').js].join(' ');" 2>/dev/null)
read freeBytes diskBytes <<< "${diskRawValues}"

if [[ "${freeBytes}" == <-> && "${diskBytes}" == <-> ]] && (( freeBytes > 0 && diskBytes >= freeBytes )); then
    freeSpace=$(echo "scale=1; ${freeBytes} / 1000000000" | bc)
    freeSpace="${freeSpace} GB"
    freePercentage=$(echo "scale=2; (${freeBytes} * 100) / ${diskBytes}" | bc)
else
    diskSpaceQueryWarning="JXA disk space query returned invalid data; falling back to diskutil. diskBytes=${diskBytes}, freeBytes=${freeBytes}"
    freeSpace=$(diskutil info / | awk -F ': ' '/Free Space|Available Space|Container Free Space/ {print $2}' | awk -F '(' '{print $1}' | xargs)
    diskBytes=$(diskutil info / | awk -F '[()]' '/Total Space/ {print $2}' | awk '{print $1}')
    freeBytes=$(diskutil info / | awk -F '[()]' '/Free Space|Available Space|Container Free Space/ {print $2}' | awk '{print $1}')

    if [[ "${freeBytes}" == <-> && "${diskBytes}" == <-> ]] && (( diskBytes > 0 && diskBytes >= freeBytes )); then
        freePercentage=$(echo "scale=2; (${freeBytes} * 100) / ${diskBytes}" | bc)
    else
        diskSpaceQueryError="Invalid disk space data: diskBytes=${diskBytes}, freeBytes=${freeBytes}"
        freeSpace="Unknown"
        freePercentage="Unknown"
    fi
fi

diskSpaceHumanReadable="${freeSpace} (${freePercentage}% available)"



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Preference Configuration Map
# - Format: key|type|defaultValue
# - Types: string, numeric, boolean
# - String values can contain URLs, text, markdown, or placeholders like {ddmVersionString}
# - Numeric values are integers 0-999 (days, minutes, percentages, etc.)
# - Boolean values accept: 1/true/yes/YES → "YES"; 0/false/no/NO → "NO"
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

declare -A preferenceConfiguration=(
    # Logging and Timing
    ["scriptLog"]="string|/var/log/org.churchofjesuschrist.log"
    ["daysBeforeDeadlineDisplayReminder"]="numeric|60"
    ["daysBeforeDeadlineBlurscreen"]="numeric|45"
    ["daysBeforeDeadlineHidingButton2"]="numeric|21"
    ["daysOfExcessiveUptimeWarning"]="numeric|0"
    ["quietPeriodMinutes"]="numeric|76"
    ["outsideDisplayWindowPeriodicReminderDays"]="numeric|28"
    ["daysPastDeadlineRestartWorkflow"]="numeric|2"
    ["pastDeadlineRestartBehavior"]="string|Off"
    ["pastDeadlineRestartMinimumUptimeMinutes"]="numeric|75"
    ["pastDeadlineForceTimerSeconds"]="numeric|60"
    ["pastDeadlineForceRedisplayDelaySeconds"]="numeric|5"
    ["meetingDelay"]="numeric|75"
    ["dailyReminderTimes"]="string|08:00,12:00,16:00"
    ["minutesBeforeDeadlineReminderSchedule"]="string|45,30,15,10,5"
    ["aggressiveModePastDeadlineHours"]="numeric|2"
    ["aggressiveModeFrequencyMinutes"]="numeric|20"
    ["acceptableAssertionApplicationNames"]="string|MSTeams zoom.us Webex"
    ["minimumDiskFreeGB"]="numeric|999"
    ["minimumBatteryPercentage"]="numeric|50"
    ["disableButton2InsteadOfHide"]="boolean|YES"
    
    # Branding
    ["organizationOverlayiconURL"]="string|https://usw2.ics.services.jamfcloud.com/icon/hash_2d64ce7f0042ad68234a2515211adb067ad6714703dd8ebd6f33c1ab30354b1d"
    ["organizationOverlayiconURLdark"]="string|https://use2.ics.services.jamfcloud.com/icon/hash_d3a3bc5e06d2db5f9697f9b4fa095bfecb2dc0d22c71aadea525eb38ff981d39"
    ["swapOverlayAndLogo"]="boolean|NO"
    ["dateFormatDeadlineHumanReadable"]="string|+%a, %d-%b-%Y, %-l:%M %p"
    
    # Support Team
    ["supportTeamName"]="string|IT Support"
    ["supportTeamPhone"]="string|+1 (801) 555-1212"
    ["hideSupportTeamPhone"]="boolean|NO"
    ["supportTeamEmail"]="string|rescue@domain.org"
    ["hideSupportTeamEmail"]="boolean|NO"
    ["supportTeamWebsite"]="string|https://support.domain.org"
    ["hideSupportTeamWebsite"]="boolean|NO"
    ["supportKB"]="string|Update macOS on Mac"
    ["hideSupportKB"]="boolean|NO"
    ["infobuttonaction"]="string|https://support.apple.com/108382"
    ["supportKBURL"]="string|[Update macOS on Mac](https://support.apple.com/108382)"
    ["supportAssistanceMessage"]="string|<br><br>For assistance, please contact **{supportTeamName}** by clicking the (?) button in the bottom, right-hand corner."
    ["hideSupportAssistanceMessage"]="boolean|NO"
    
    # Localization
    ["languageOverride"]="string|auto"
    
    # UI Text
    ["title"]="string|macOS {titleMessageUpdateOrUpgrade} Required"
    ["button1text"]="string|Open Software Update"
    ["button2text"]="string|Remind Me Later"
    ["infobuttontext"]="string|Update macOS on Mac"
    ["excessiveUptimeWarningMessage"]="string|<br><br>**Note:** Your Mac has been powered-on for **{uptimeHumanReadable}**. For more reliable results, please manually restart your Mac before proceeding."
    ["diskSpaceWarningMessage"]="string|<br><br>**Note:** Your Mac has only **{diskSpaceHumanReadable}**, which may prevent this macOS {titleMessageUpdateOrUpgradeLower}."
    ["batteryWarningMessage"]="string|<br><br>**Note:** Your Mac's battery is at **{batteryPercentage}%**. Please connect your power adapter and leave it plugged in until the macOS {titleMessageUpdateOrUpgradeLower} completes."

    # Update Staging Messages
    ["stagedUpdateMessage"]="string|<br><br>**Good news!** The macOS {ddmVersionString} update has already been downloaded to your Mac and is ready to install. Installation will proceed quickly when you click **{button1text}**."
    ["partiallyStagedUpdateMessage"]="string|<br><br>Your Mac has begun downloading and preparing required macOS update components. Installation will be quicker once all assets have finished staging."
    ["pendingDownloadMessage"]="string|<br><br>Your Mac will begin downloading the update shortly."
    ["hideStagedInfo"]="boolean|NO"

    # Dynamic Localization Primitives
    ["relativeDeadlineToday"]="string|Today"
    ["relativeDeadlineTomorrow"]="string|Tomorrow"
    ["updateWord"]="string|Update"
    ["upgradeWord"]="string|Upgrade"
    ["softwareUpdateButtonTextUpdate"]="string|Restart Now"
    ["softwareUpdateButtonTextUpgrade"]="string|Upgrade Now"
    ["restartNowButtonText"]="string|Restart Now"
    ["infoboxLabelCurrent"]="string|Current"
    ["infoboxLabelRequired"]="string|Required"
    ["infoboxLabelDeadline"]="string|Deadline"
    ["infoboxLabelDaysRemaining"]="string|Day(s) Remaining"
    ["infoboxLabelLastRestart"]="string|Last Restart"
    ["infoboxLabelFreeDiskSpace"]="string|Free Disk Space"
    ["deadlineEnforcementMessageAbsolute"]="string|However, your Mac **will automatically restart and {titleMessageUpdateOrUpgradeLower}** on **{deadlineDisplay}** if you have not {titleMessageUpdateOrUpgradeLower}d before the deadline."
    ["deadlineEnforcementMessageRelative"]="string|However, your Mac **will automatically restart and {titleMessageUpdateOrUpgradeLower}** **{deadlineDisplay}** if you have not {titleMessageUpdateOrUpgradeLower}d before the deadline."
    ["preDeadlineThresholdTitle"]="string|macOS {titleMessageUpdateOrUpgrade} Deadline Soon"
    ["preDeadlineThresholdMessage"]="string|**{preDeadlineThresholdEmphasisOpen}Your Mac reaches the macOS {ddmVersionString} enforcement deadline in {minutesBeforeDeadline} minutes.{preDeadlineThresholdEmphasisClose}**<br><br>Happy {weekday}, {loggedInUserFirstname}!<br><br>{preDeadlineThresholdEmphasisOpen}Please {titleMessageUpdateOrUpgradeLower} to macOS {ddmVersionString} now to avoid the automatic enforcement action at {ddmVersionStringDeadlineHumanReadable}.{preDeadlineThresholdEmphasisClose}{updateReadyMessage}<br><br>To perform the {titleMessageUpdateOrUpgradeLower} now, click **{button1text}**, review the on-screen instructions, then click **{softwareUpdateButtonText}**.{excessiveUptimeWarningMessage}{diskSpaceWarningMessage}{batteryWarningMessage}{supportAssistanceMessage}"
    ["pastDeadlinePromptTitle"]="string|Restart Your Mac"
    ["pastDeadlinePromptMessage"]="string|**Please restart your Mac now**<br><br>Happy {weekday}, {loggedInUserFirstname}!<br><br>Your Mac is past the **{ddmVersionStringDeadlineHumanReadable}** deadline to {titleMessageUpdateOrUpgradeLower} to macOS {ddmVersionString}.<br><br>Click **{button1text}** to restart now to help complete the required {titleMessageUpdateOrUpgradeLower}.<br><br>(This reminder will persist until your Mac has been restarted.){batteryWarningMessage}"
    ["pastDeadlineForceTitle"]="string|Your Mac is restarting"
    ["pastDeadlineForceMessage"]="string|**Your Mac will restart when the timer below expires.**<br><br>Happy {weekday}, {loggedInUserFirstname}!<br><br>Your Mac is past the **{ddmVersionStringDeadlineHumanReadable}** deadline to install macOS {ddmVersionString} and needs to be restarted to help the {titleMessageUpdateOrUpgradeLower} process to complete, or you can click **{button1text}**.<br><br>(This reminder will persist until your Mac has been restarted.){batteryWarningMessage}"
    ["aggressiveModeTitle"]="string|macOS {titleMessageUpdateOrUpgrade} Required Now"
    ["aggressiveModeMessage"]="string|**Your Mac is past its required macOS {titleMessageUpdateOrUpgradeLower} deadline.**<br><br>Happy {weekday}, {loggedInUserFirstname}!<br><br>Your Mac has been past the **{ddmVersionStringDeadlineHumanReadable}** deadline for **{aggressiveModeHoursPastDeadline} hour(s)** and still needs macOS {ddmVersionString}.<br><br>Click **{button1text}**, review the on-screen instructions, then click **{softwareUpdateButtonText}**. This reminder will return about every {aggressiveModeFrequencyMinutes} minutes until macOS {ddmVersionString} is installed.{updateReadyMessage}{excessiveUptimeWarningMessage}{diskSpaceWarningMessage}{batteryWarningMessage}{supportAssistanceMessage}"
    
    # Complex UI Text
    ["message"]="string|**A required macOS {titleMessageUpdateOrUpgradeLower} is now available**<br><br>Happy {weekday}, {loggedInUserFirstname}!<br><br>Please {titleMessageUpdateOrUpgradeLower} to macOS **{ddmVersionString}** to ensure your Mac remains secure and compliant with organizational policies.{updateReadyMessage}<br><br>To perform the {titleMessageUpdateOrUpgradeLower} now, click **{button1text}**, review the on-screen instructions, then click **{softwareUpdateButtonText}**.<br><br>If you are unable to perform this {titleMessageUpdateOrUpgradeLower} now, click **{button2text}** to be reminded again later (which is disabled when the deadline is imminent).<br><br>{deadlineEnforcementMessage}{excessiveUptimeWarningMessage}{diskSpaceWarningMessage}{batteryWarningMessage}{supportAssistanceMessage}"
    ["infobox"]="string|**{infoboxLabelCurrent}:** macOS {installedmacOSVersion}<br><br>**{infoboxLabelRequired}:** macOS {ddmVersionString}<br><br>**{infoboxLabelDeadline}:** {infoboxDeadlineDisplay}<br><br>**{infoboxLabelDaysRemaining}:** {infoboxDaysRemainingDisplay}<br><br>**{infoboxLabelLastRestart}:** {infoboxLastRestartDisplay}<br><br>**{infoboxLabelFreeDiskSpace}:** {diskSpaceHumanReadable}"
    ["helpmessage"]="string|For assistance, please contact: **{supportTeamName}**<br>- **Telephone:** {supportTeamPhone}<br>- **Email:** {supportTeamEmail}<br>- **Website:** {supportTeamWebsite}<br>- **Knowledge Base Article:** {supportKBURL}<br><br>**User Information:**<br>- **Full Name:** {userfullname}<br>- **User Name:** {username}<br><br>**Computer Information:**<br>- **Computer Name:** {computername}<br>- **Serial Number:** {serialnumber}<br>- **macOS:** {osversion}<br><br>**Script Information:**<br>- **Dialog:** {dialogVersion}<br>- **Script:** {scriptVersion}<br>"
    ["helpimage"]="string|qr={infobuttonaction}"
)

    # Map of preference keys to their plist key names (for keys that differ)
declare -A plistKeyMap=(
    ["scriptLog"]="ScriptLog"
    ["daysBeforeDeadlineDisplayReminder"]="DaysBeforeDeadlineDisplayReminder"
    ["daysBeforeDeadlineBlurscreen"]="DaysBeforeDeadlineBlurscreen"
    ["daysBeforeDeadlineHidingButton2"]="DaysBeforeDeadlineHidingButton2"
    ["daysOfExcessiveUptimeWarning"]="DaysOfExcessiveUptimeWarning"
    ["quietPeriodMinutes"]="QuietPeriodMinutes"
    ["outsideDisplayWindowPeriodicReminderDays"]="OutsideDisplayWindowPeriodicReminderDays"
    ["daysPastDeadlineRestartWorkflow"]="DaysPastDeadlineRestartWorkflow"
    ["pastDeadlineRestartBehavior"]="PastDeadlineRestartBehavior"
    ["pastDeadlineRestartMinimumUptimeMinutes"]="PastDeadlineRestartMinimumUptimeMinutes"
    ["pastDeadlineForceTimerSeconds"]="PastDeadlineForceTimerSeconds"
    ["pastDeadlineForceRedisplayDelaySeconds"]="PastDeadlineForceRedisplayDelaySeconds"
    ["meetingDelay"]="MeetingDelay"
    ["dailyReminderTimes"]="DailyReminderTimes"
    ["minutesBeforeDeadlineReminderSchedule"]="MinutesBeforeDeadlineReminderSchedule"
    ["aggressiveModePastDeadlineHours"]="AggressiveModePastDeadlineHours"
    ["aggressiveModeFrequencyMinutes"]="AggressiveModeFrequencyMinutes"
    ["acceptableAssertionApplicationNames"]="AcceptableAssertionApplicationNames"
    ["minimumDiskFreeGB"]="MinimumDiskFreeGB"
    ["minimumBatteryPercentage"]="MinimumBatteryPercentage"
    ["disableButton2InsteadOfHide"]="DisableButton2InsteadOfHide"
    ["organizationOverlayiconURL"]="OrganizationOverlayIconURL"
    ["organizationOverlayiconURLdark"]="OrganizationOverlayIconURLdark"
    ["swapOverlayAndLogo"]="SwapOverlayAndLogo"
    ["dateFormatDeadlineHumanReadable"]="DateFormatDeadlineHumanReadable"
    ["supportTeamName"]="SupportTeamName"
    ["supportTeamPhone"]="SupportTeamPhone"
    ["hideSupportTeamPhone"]="HideSupportTeamPhone"
    ["supportTeamEmail"]="SupportTeamEmail"
    ["hideSupportTeamEmail"]="HideSupportTeamEmail"
    ["supportTeamWebsite"]="SupportTeamWebsite"
    ["hideSupportTeamWebsite"]="HideSupportTeamWebsite"
    ["supportKB"]="SupportKB"
    ["hideSupportKB"]="HideSupportKB"
    ["infobuttonaction"]="InfoButtonAction"
    ["supportKBURL"]="SupportKBURL"
    ["languageOverride"]="LanguageOverride"
    ["supportAssistanceMessage"]="SupportAssistanceMessage"
    ["hideSupportAssistanceMessage"]="HideSupportAssistanceMessage"
    ["title"]="Title"
    ["button1text"]="Button1Text"
    ["button2text"]="Button2Text"
    ["infobuttontext"]="InfoButtonText"
    ["excessiveUptimeWarningMessage"]="ExcessiveUptimeWarningMessage"
    ["diskSpaceWarningMessage"]="DiskSpaceWarningMessage"
    ["batteryWarningMessage"]="BatteryWarningMessage"
    ["stagedUpdateMessage"]="StagedUpdateMessage"
    ["partiallyStagedUpdateMessage"]="PartiallyStagedUpdateMessage"
    ["pendingDownloadMessage"]="PendingDownloadMessage"
    ["hideStagedInfo"]="HideStagedUpdateInfo"
    ["relativeDeadlineToday"]="RelativeDeadlineToday"
    ["relativeDeadlineTomorrow"]="RelativeDeadlineTomorrow"
    ["updateWord"]="UpdateWord"
    ["upgradeWord"]="UpgradeWord"
    ["softwareUpdateButtonTextUpdate"]="SoftwareUpdateButtonTextUpdate"
    ["softwareUpdateButtonTextUpgrade"]="SoftwareUpdateButtonTextUpgrade"
    ["restartNowButtonText"]="RestartNowButtonText"
    ["infoboxLabelCurrent"]="InfoboxLabelCurrent"
    ["infoboxLabelRequired"]="InfoboxLabelRequired"
    ["infoboxLabelDeadline"]="InfoboxLabelDeadline"
    ["infoboxLabelDaysRemaining"]="InfoboxLabelDaysRemaining"
    ["infoboxLabelLastRestart"]="InfoboxLabelLastRestart"
    ["infoboxLabelFreeDiskSpace"]="InfoboxLabelFreeDiskSpace"
    ["deadlineEnforcementMessageAbsolute"]="DeadlineEnforcementMessageAbsolute"
    ["deadlineEnforcementMessageRelative"]="DeadlineEnforcementMessageRelative"
    ["preDeadlineThresholdTitle"]="PreDeadlineThresholdTitle"
    ["preDeadlineThresholdMessage"]="PreDeadlineThresholdMessage"
    ["pastDeadlinePromptTitle"]="PastDeadlinePromptTitle"
    ["pastDeadlinePromptMessage"]="PastDeadlinePromptMessage"
    ["pastDeadlineForceTitle"]="PastDeadlineForceTitle"
    ["pastDeadlineForceMessage"]="PastDeadlineForceMessage"
    ["aggressiveModeTitle"]="AggressiveModeTitle"
    ["aggressiveModeMessage"]="AggressiveModeMessage"
    ["message"]="Message"
    ["infobox"]="InfoBox"
    ["helpmessage"]="HelpMessage"
    ["helpimage"]="HelpImage"
)



####################################################################################################
#
# Functions
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Client-side Logging (any formatting changes must also be reflected in "Quiet period")
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function updateScriptLog() {
    echo "${organizationScriptName} ($scriptVersion): $( date +%Y-%m-%d\ %H:%M:%S ) - ${1}" # | tee -a "${scriptLog}"
}

function preFlight()    { updateScriptLog "[PRE-FLIGHT]      ${1}"; }
function notice()       { updateScriptLog "[NOTICE]          ${1}"; }
function info()         { updateScriptLog "[INFO]            ${1}"; }
function error()        { updateScriptLog "[ERROR]           ${1}"; let errorCount++; }
function warning()      { updateScriptLog "[WARNING]         ${1}"; let errorCount++; }
function fatal()        { updateScriptLog "[FATAL ERROR]     ${1}"; exit 1; }
function quitOut()      { updateScriptLog "[QUIT]            ${1}"; }

# Plain-language outcome for Mac Admins: why no dialog appeared, then what to do next
function logNoReminder() {
    local reason="${1}"
    local nextStep="${2}"
    local level="${3:-quit}"

    case "${level}" in
        notice  ) notice "No reminder shown: ${reason}" ;;
        warning ) warning "No reminder shown: ${reason}" ;;
        *       ) quitOut "No reminder shown: ${reason}" ;;
    esac
    [[ -n "${nextStep}" ]] && notice "Next step: ${nextStep}"
}

# Record a no-dialog outcome now; logNoReminder writes it at exit, just before "Exiting …"
function setNoReminderOutcome() {
    noReminderLevel="${1}"
    noReminderReason="${2}"
    noReminderNextStep="${3}"
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# DDM Version Validation
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function isValidDDMVersionString() {
    local value="${1}"
    local ddmVersionRegex='^[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?$'

    if [[ -z "${value}" ]]; then
        return 1
    fi

    if [[ "${value}" =~ ${ddmVersionRegex} ]]; then
        return 0
    fi

    return 1
}

function isValidCivilDate() {
    local year="${1}"
    local month="${2}"
    local day="${3}"
    local daysInMonth=31

    (( month >= 1 && month <= 12 && day >= 1 )) || return 1

    case "${month}" in
        2)
            daysInMonth=28
            if (( (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 )); then
                daysInMonth=29
            fi
            ;;
        4|6|9|11)
            daysInMonth=30
            ;;
    esac

    (( day <= daysInMonth ))
}

function isValidFallbackEnforcementDate() {
    local value="${1}"
    local timestampRegex='^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(Z|[+-][0-9]{2}:[0-9]{2})?$'

    [[ "${value}" =~ ${timestampRegex} ]] || return 1
    epochFromISO8601Timestamp "${value}" >/dev/null 2>&1
}

# Sets fallbackDeclarationVersion, fallbackDeclarationBuild, and fallbackDeclarationDeadline; on failure, fallbackDeclarationReason
function readFallbackDeclaration() {
    local schemaVersion=""
    local fallbackSource=""

    fallbackDeclarationVersion=""
    fallbackDeclarationBuild=""
    fallbackDeclarationDeadline=""
    fallbackDeclarationReason=""

    if ! /usr/bin/plutil -lint "${dorFallbackDeclarationPlistPath}" >/dev/null 2>&1; then
        fallbackDeclarationReason="'${dorFallbackDeclarationPlistPath}' is unreadable or corrupt; redeploy with Parameters 5 and 6"
        return 1
    fi

    schemaVersion="$(/usr/bin/plutil -extract SchemaVersion raw -expect integer "${dorFallbackDeclarationPlistPath}" 2>/dev/null)" || schemaVersion=""
    fallbackDeclarationVersion="$(/usr/bin/plutil -extract VersionString raw -expect string "${dorFallbackDeclarationPlistPath}" 2>/dev/null)" || fallbackDeclarationVersion=""
    fallbackDeclarationBuild="$(/usr/bin/plutil -extract BuildVersionString raw -expect string "${dorFallbackDeclarationPlistPath}" 2>/dev/null)" || fallbackDeclarationBuild=""
    fallbackDeclarationDeadline="$(/usr/bin/plutil -extract EnforcedInstallDate raw -expect string "${dorFallbackDeclarationPlistPath}" 2>/dev/null)" || fallbackDeclarationDeadline=""
    fallbackSource="$(/usr/bin/plutil -extract Source raw -expect string "${dorFallbackDeclarationPlistPath}" 2>/dev/null)" || fallbackSource=""

    if [[ "${schemaVersion}" != "1" || "${fallbackDeclarationBuild}" != "(null)" || "${fallbackSource}" != "JamfProScriptParameters" ]]; then
        fallbackDeclarationReason="'${dorFallbackDeclarationPlistPath}' has an unexpected schema; redeploy with Parameters 5 and 6"
        return 1
    fi

    if ! isValidDDMVersionString "${fallbackDeclarationVersion}"; then
        fallbackDeclarationReason="macOS version '${fallbackDeclarationVersion:-missing}' is invalid; redeploy with a valid Parameter 5"
        return 1
    fi

    if ! isValidFallbackEnforcementDate "${fallbackDeclarationDeadline}"; then
        fallbackDeclarationReason="deadline '${fallbackDeclarationDeadline:-missing}' is invalid; redeploy with a valid Parameter 6"
        return 1
    fi

    return 0
}

function selectMDMFallbackRequirement() {
    local normalResolverStatus="${1:-${normalDDMResolverStatus:-unknown}}"

    if [[ ! -f "${dorFallbackDeclarationPlistPath}" ]]; then
        notice "DDM Emergency Fallback not configured (${dorFallbackDeclarationPlistPath:t} absent); nothing to fall back to (DDM status=${normalResolverStatus})"
        return 1
    fi

    if ! readFallbackDeclaration; then
        warning "DDM Emergency Fallback ignored: ${fallbackDeclarationReason} (DDM status=${normalResolverStatus})"
        return 1
    fi

    ddmResolverStatus="fallback"
    ddmResolverSource="mdmFallback"
    ddmResolverSuppressionType=""
    ddmResolverReason="DDM update check returned ${normalResolverStatus}; DDM Emergency Fallback selected"
    ddmVersionString="${fallbackDeclarationVersion}"
    ddmBuildVersionString="${fallbackDeclarationBuild}"
    ddmEnforcedInstallDate="${fallbackDeclarationDeadline}"
    ddmDeclarationLogTimestamp=""
    ddmDeclarationRawLine=""

    notice "Using DDM Emergency Fallback: macOS ${ddmVersionString}, deadline ${ddmEnforcedInstallDate} (DDM status=${normalResolverStatus})"
    return 0
}

# install.log line without computer name or PID: "<timestamp> <process>: <message>"
function installLogEvidence() {
    local line="${1}"

    if [[ "${line}" =~ '^([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}[+-][0-9:]{2,5}) [^ ]+ ([^ []+)\[[0-9]+\]: (.*)$' ]]; then
        echo "${match[1]} ${match[2]}: ${match[3]}"
    else
        echo "${line}"
    fi
}

function requirementLogLabel() {
    if [[ "${ddmResolverStatus}" == "fallback" ]]; then
        echo "DDM Emergency Fallback requirement"
    else
        echo "DDM-enforced requirement"
    fi
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Deadline Display Formatting
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function sanitizeLanguageCode() {
    local languageCode="${1:l}"

    languageCode="${languageCode#\"}"
    languageCode="${languageCode%\"}"
    languageCode="${languageCode#\'}"
    languageCode="${languageCode%\'}"
    languageCode="${languageCode//-/_}"
    languageCode="${languageCode// /}"

    while [[ "${languageCode}" == *"__"* ]]; do
        languageCode="${languageCode//__/_}"
    done

    while [[ "${languageCode}" == _* ]]; do
        languageCode="${languageCode#_}"
    done

    while [[ "${languageCode}" == *_ ]]; do
        languageCode="${languageCode%_}"
    done

    local languageCodeRegex='^[a-z]{2,3}(_[a-z0-9]{2,8})*$'
    [[ "${languageCode}" =~ ${languageCodeRegex} ]] || languageCode=""

    echo "${languageCode}"
}

function baseLanguageCodeForCode() {
    local languageCode=""

    languageCode="$(sanitizeLanguageCode "${1}")"
    echo "${languageCode%%_*}"
}

function requestedDialogLanguageValue() {
    if [[ -n "${languageOverride}" && "${languageOverride:l}" != "auto" ]]; then
        printf '%s\n' "${languageOverride}"
    else
        detectLoggedInUserLanguageCode
    fi
}

function localeForDialogLanguageCode() {
    local languageCode=""
    local baseLanguageCode=""
    local preferredUtf8Locale=""
    local discoveredLocale=""

    languageCode="$(sanitizeLanguageCode "${1}")"
    baseLanguageCode="$(baseLanguageCodeForCode "${languageCode}")"

    # Prefer an installed UTF-8 locale that matches the requested language code so
    # localized weekdays and %a/%b dates do not fall back to legacy encodings.
    preferredUtf8Locale=$(locale -a 2>/dev/null | awk -v code="${languageCode}" '
        BEGIN { IGNORECASE = 1 }
        {
            localeLower = tolower($0)
            if (localeLower ~ ("^" code "(_[^[:space:]]+)?\\.utf-?8$")) {
                print $0
                exit
            }
        }
    ')

    if [[ -n "${preferredUtf8Locale}" ]]; then
        echo "${preferredUtf8Locale}"
        return
    fi

    discoveredLocale=$(locale -a 2>/dev/null | awk -v code="${languageCode}" '
        BEGIN { IGNORECASE = 1 }
        {
            localeLower = tolower($0)
            if (localeLower ~ ("^" code "(_[^[:space:]]+)?$")) {
                print $0
                exit
            }
        }
    ')

    if [[ -n "${discoveredLocale}" ]]; then
        echo "${discoveredLocale}"
        return
    fi

    case "${baseLanguageCode}" in
        de) echo "de_DE.UTF-8" ;;
        en) echo "en_US.UTF-8" ;;
        es) echo "es_ES.UTF-8" ;;
        fr) echo "fr_FR.UTF-8" ;;
        it) echo "it_IT.UTF-8" ;;
        ja) echo "ja_JP.UTF-8" ;;
        nl) echo "nl_NL.UTF-8" ;;
        pt) echo "pt_PT.UTF-8" ;;
        *)  echo "" ;;
    esac
}

function formatDateWithLanguageCode() {
    local languageCode="${1}"
    local inputFormat="${2}"
    local inputValue="${3}"
    local outputFormat="${4}"
    local localeForDate=""
    local formattedDate=""

    localeForDate="$(localeForDialogLanguageCode "${languageCode}")"

    if [[ -n "${localeForDate}" ]]; then
        formattedDate=$(LC_TIME="${localeForDate}" date -jf "${inputFormat}" "${inputValue}" "${outputFormat}" 2>/dev/null)
    fi

    if [[ -z "${formattedDate}" ]]; then
        formattedDate=$(date -jf "${inputFormat}" "${inputValue}" "${outputFormat}" 2>/dev/null)
    fi

    echo "${formattedDate}"
}

function formatDateWithDialogLocale() {
    local inputFormat="${1}"
    local inputValue="${2}"
    local outputFormat="${3}"

    formatDateWithLanguageCode "${dialogLanguage}" "${inputFormat}" "${inputValue}" "${outputFormat}"
}

function trimSurroundingWhitespace() {
    local value="${1}"

    while [[ -n "${value}" && "${value[1]}" == [[:space:]] ]]; do
        value="${value[2,-1]}"
    done

    while [[ -n "${value}" && "${value[-1]}" == [[:space:]] ]]; do
        value="${value[1,-2]}"
    done

    echo "${value}"
}

function shouldManageDaemonScheduling() {
    [[ "${schedulerEnabledForCurrentRun}" == "YES" ]]
}

function removeDorPidFile() {
    if [[ "${ownsDorPidFile}" == "YES" && -f "${dorPidFilePath}" ]]; then
        rm -f "${dorPidFilePath}" 2>/dev/null || true
    fi
    ownsDorPidFile="NO"
}

function dorPidFileNamesActiveRuntime() {
    local pidFileEpoch=""
    local recordedPid=""
    local processCommand=""

    stalePidReason=""

    # A PID file from before this boot can name an unrelated process that reused the PID
    if [[ "${lastBootTime}" =~ ^[0-9]+$ ]]; then
        pidFileEpoch="$(stat -f %m "${dorPidFilePath}" 2>/dev/null)"
        if [[ ! "${pidFileEpoch}" =~ ^[0-9]+$ ]]; then
            stalePidReason="modification time unreadable"
            return 1
        elif (( pidFileEpoch < lastBootTime )); then
            stalePidReason="written before the current boot"
            return 1
        fi
    fi

    recordedPid="$(head -n 1 "${dorPidFilePath}" 2>/dev/null | tr -d '[:space:]')"
    if [[ ! "${recordedPid}" =~ ^[0-9]+$ ]] || (( recordedPid <= 1 )); then
        stalePidReason="no valid PID"
        return 1
    elif [[ "${recordedPid}" == "$$" ]]; then
        stalePidReason="PID ${recordedPid} is this run"
        return 1
    fi

    processCommand="$(ps -p "${recordedPid}" -o command= 2>/dev/null || true)"
    if [[ -z "${processCommand}" ]]; then
        stalePidReason="PID ${recordedPid} is not running"
        return 1
    elif [[ "${processCommand}" != *"${dorScriptPath}"* ]]; then
        stalePidReason="PID ${recordedPid} is not '${dorScriptPath}'"
        return 1
    fi
}

function initializeDorPidFile() {
    if ! shouldManageDaemonScheduling; then
        return 0
    fi

    mkdir -p "${deploymentScriptDirectory}"
    chown root:wheel "${deploymentScriptDirectory}" 2>/dev/null || true
    chmod 755 "${deploymentScriptDirectory}" 2>/dev/null || true

    if [[ -f "${dorPidFilePath}" ]]; then
        if dorPidFileNamesActiveRuntime; then
            fatal "No reminder shown: another ${humanReadableScriptName} process is already running. Next step: None; if this repeats, confirm the PID in '${dorPidFilePath}' belongs to a running ${humanReadableScriptName} process."
        fi

        warning "Removing stale PID file '${dorPidFilePath}' (${stalePidReason})."
        rm -f "${dorPidFilePath}" 2>/dev/null || true
    fi

    printf '%s\n' "$$" > "${dorPidFilePath}"
    chown root:wheel "${dorPidFilePath}" 2>/dev/null || true
    chmod 644 "${dorPidFilePath}" 2>/dev/null || true
    ownsDorPidFile="YES"
}

function terminateOwnedDialogProcesses() {
    local processPid=""
    local parentPid=""
    local attempt=0
    local processStillRunning="NO"
    local -a ownedProcessPids=( "${activeDialogMonitorPid}" "${activeDialogPid}" )

    for processPid in "${ownedProcessPids[@]}"; do
        [[ "${processPid}" =~ ^[0-9]+$ ]] || continue
        kill -TERM "${processPid}" >/dev/null 2>&1 || true
    done

    for (( attempt = 0; attempt < 20; attempt++ )); do
        processStillRunning="NO"
        for processPid in "${ownedProcessPids[@]}"; do
            [[ "${processPid}" =~ ^[0-9]+$ ]] || continue
            if kill -0 "${processPid}" >/dev/null 2>&1; then
                processStillRunning="YES"
                break
            fi
        done
        [[ "${processStillRunning}" == "NO" ]] && break
        sleep 0.1
    done

    if [[ "${processStillRunning}" == "YES" ]]; then
        for processPid in "${ownedProcessPids[@]}"; do
            [[ "${processPid}" =~ ^[0-9]+$ ]] || continue
            parentPid="$(ps -p "${processPid}" -o ppid= 2>/dev/null | tr -d '[:space:]')"
            if [[ "${parentPid}" == "$$" ]]; then
                kill -KILL "${processPid}" >/dev/null 2>&1 || true
            fi
        done
    fi

    activeDialogMonitorPid=""
    activeDialogPid=""
}

function handleRuntimeTermination() {
    local signalName="${1:-TERM}"

    [[ "${runtimeTerminationInProgress}" == "YES" ]] && exit 0
    runtimeTerminationInProgress="YES"
    trap - TERM INT HUP

    notice "Received ${signalName}; closing owned reminder dialog and exiting."
    cleanupDialogRuntimeArtifacts
    exit 0
}

function createEmptyReminderStatePlist() {
    local createStatus=""

    cat > "${dorStatePlistPath}" <<'ENDOFPLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
</dict>
</plist>
ENDOFPLIST
    createStatus="${?}"

    if (( createStatus != 0 )); then
        warning "Unable to create scheduler state plist '${dorStatePlistPath}'."
        return 1
    fi

    chown root:wheel "${dorStatePlistPath}" 2>/dev/null || true
    chmod 644 "${dorStatePlistPath}" 2>/dev/null || true

    if ! /usr/libexec/PlistBuddy -c "Print" "${dorStatePlistPath}" >/dev/null 2>&1; then
        warning "Created scheduler state plist '${dorStatePlistPath}' is not readable."
        return 1
    fi
}

function ensureReminderStatePlist() {
    local invalidStatePlistPath=""

    mkdir -p "${deploymentScriptDirectory}"
    chown root:wheel "${deploymentScriptDirectory}" 2>/dev/null || true
    chmod 755 "${deploymentScriptDirectory}" 2>/dev/null || true

    if [[ ! -f "${dorStatePlistPath}" ]]; then
        createEmptyReminderStatePlist || return 1
    elif ! /usr/libexec/PlistBuddy -c "Print" "${dorStatePlistPath}" >/dev/null 2>&1; then
        invalidStatePlistPath="${dorStatePlistPath}.invalid.$(date '+%Y%m%d%H%M%S')"
        warning "Unreadable scheduler state plist '${dorStatePlistPath}'; recreating empty state."
        if mv "${dorStatePlistPath}" "${invalidStatePlistPath}" 2>/dev/null; then
            warning "Moved unreadable scheduler state plist to '${invalidStatePlistPath}'."
        else
            warning "Unable to quarantine unreadable scheduler state plist '${dorStatePlistPath}'; replacing in place."
        fi
        createEmptyReminderStatePlist || return 1
    fi

    chown root:wheel "${dorStatePlistPath}" 2>/dev/null || true
    chmod 644 "${dorStatePlistPath}" 2>/dev/null || true

    /usr/libexec/PlistBuddy -c "Print" "${dorStatePlistPath}" >/dev/null 2>&1
}

function writeReminderStateKey() {
    local stateKey="${1}"
    local stateValue="${2}"
    local storedValue=""

    ensureReminderStatePlist || return 1

    if /usr/libexec/PlistBuddy -c "Print :${stateKey}" "${dorStatePlistPath}" >/dev/null 2>&1; then
        if ! /usr/libexec/PlistBuddy -c "Set :${stateKey} ${stateValue}" "${dorStatePlistPath}" >/dev/null 2>&1; then
            warning "Unable to set scheduler state key '${stateKey}' in '${dorStatePlistPath}'."
            return 1
        fi
    else
        if ! /usr/libexec/PlistBuddy -c "Add :${stateKey} string ${stateValue}" "${dorStatePlistPath}" >/dev/null 2>&1; then
            warning "Unable to add scheduler state key '${stateKey}' in '${dorStatePlistPath}'."
            return 1
        fi
    fi

    # PlistBuddy exits 0 even when it cannot save the plist (for example, a uchg flag); confirm the stored value
    if ! storedValue="$( /usr/libexec/PlistBuddy -c "Print :${stateKey}" "${dorStatePlistPath}" 2>/dev/null )" || [[ "${storedValue}" != "${stateValue}" ]]; then
        warning "Unable to save scheduler state key '${stateKey}' in '${dorStatePlistPath}'."
        return 1
    fi
}

function readReminderStateKey() {
    local stateKey="${1}"
    local stateValue=""

    if shouldManageDaemonScheduling; then
        ensureReminderStatePlist || return 1
    else
        [[ -f "${dorStatePlistPath}" ]] || return 0
        if ! /usr/libexec/PlistBuddy -c "Print" "${dorStatePlistPath}" >/dev/null 2>&1; then
            warning "Unreadable scheduler state plist '${dorStatePlistPath}'; ignoring state for non-daemon run."
            return 0
        fi
    fi

    # PlistBuddy prints "File Doesn't Exist, Will Create: …" on stdout when the plist vanishes; keep output only from a successful read
    if stateValue="$( /usr/libexec/PlistBuddy -c "Print :${stateKey}" "${dorStatePlistPath}" 2>/dev/null )"; then
        print -r -- "${stateValue}"
    fi
}

function deleteReminderStateKey() {
    local stateKey="${1}"

    if shouldManageDaemonScheduling; then
        ensureReminderStatePlist || return 1
    fi

    if [[ -f "${dorStatePlistPath}" ]]; then
        /usr/libexec/PlistBuddy -c "Delete :${stateKey}" "${dorStatePlistPath}" >/dev/null 2>&1 || true
    fi
}

function scheduleTimestampFromEpoch() {
    local targetEpoch="${1}"
    local scheduleTimestamp=""

    scheduleTimestamp=$(date -r "${targetEpoch}" "+%Y-%m-%d:%H:%M:%S" 2>/dev/null)
    echo "${scheduleTimestamp}"
}

function epochFromScheduleTimestamp() {
    local scheduleTimestamp="${1}"
    local scheduleEpoch=""

    scheduleEpoch=$(date -j -f "%Y-%m-%d:%H:%M:%S" "${scheduleTimestamp}" "+%s" 2>/dev/null)
    echo "${scheduleEpoch}"
}

function validateReminderTimeEntry() {
    local timeEntry="$(trimSurroundingWhitespace "${1}")"

    if [[ "${timeEntry}" =~ ^([01][0-9]|2[0-3]):([0-5][0-9])$ ]]; then
        echo "${timeEntry}"
        return 0
    fi

    return 1
}

function normalizeDailyReminderTimes() {
    # Result is returned in normalizedDailyReminderTimesCSV (not stdout) so warnings reach the log
    local rawValue="${1}"
    local warnOnInvalid="${2:-NO}"
    local rawEntry=""
    local normalizedEntry=""
    local -a rawEntries=()
    local -a validEntries=()

    normalizedDailyReminderTimesCSV=""

    IFS=',' read -r -A rawEntries <<< "${rawValue}"

    for rawEntry in "${rawEntries[@]}"; do
        normalizedEntry="$(validateReminderTimeEntry "${rawEntry}")"
        if [[ -n "${normalizedEntry}" ]]; then
            validEntries+=("${normalizedEntry}")
        elif [[ -n "$(trimSurroundingWhitespace "${rawEntry}")" && "${warnOnInvalid}" == "YES" ]]; then
            warning "Ignoring invalid DailyReminderTimes entry '${rawEntry}'. Expected HH:MM in 24-hour time."
        fi
    done

    if (( ${#validEntries[@]} == 0 )); then
        return 1
    fi

    validEntries=($(printf "%s\n" "${validEntries[@]}" | LC_ALL=C sort -u))
    normalizedDailyReminderTimesCSV="${(j:,:)validEntries}"
}

function parseDailyReminderTimes() {
    local rawValue="${1}"
    local warnOnInvalid="${2:-NO}"

    normalizeDailyReminderTimes "${rawValue}" "${warnOnInvalid}" || return 1

    dailyReminderTimesResolvedCSV="${normalizedDailyReminderTimesCSV}"
    IFS=',' read -r -A dailyReminderTimesResolved <<< "${dailyReminderTimesResolvedCSV}"
    echo "${dailyReminderTimesResolvedCSV}"
}

function normalizeMinuteThresholdSchedule() {
    # Result is returned in normalizedMinuteThresholdScheduleCSV (not stdout) so warnings reach the log
    local rawValue="${1}"
    local warnOnInvalid="${2:-NO}"
    local rawEntry=""
    local trimmedEntry=""
    local normalizedEntry=""
    local -a rawEntries=()
    local -a validEntries=()

    normalizedMinuteThresholdScheduleCSV=""

    rawValue="$(trimSurroundingWhitespace "${rawValue}")"
    if [[ -z "${rawValue}" ]]; then
        return 0
    fi

    IFS=',' read -r -A rawEntries <<< "${rawValue}"

    for rawEntry in "${rawEntries[@]}"; do
        trimmedEntry="$(trimSurroundingWhitespace "${rawEntry}")"
        if [[ "${trimmedEntry}" =~ ^[0-9]+$ ]]; then
            normalizedEntry=$(( 10#${trimmedEntry} ))
            if (( normalizedEntry >= 1 && normalizedEntry <= 999 )); then
                validEntries+=("${normalizedEntry}")
            elif [[ "${warnOnInvalid}" == "YES" ]]; then
                warning "Ignoring invalid MinutesBeforeDeadlineReminderSchedule entry '${rawEntry}'. Expected integer 1-999."
            fi
        elif [[ -n "${trimmedEntry}" && "${warnOnInvalid}" == "YES" ]]; then
            warning "Ignoring invalid MinutesBeforeDeadlineReminderSchedule entry '${rawEntry}'. Expected integer 1-999."
        fi
    done

    if (( ${#validEntries[@]} == 0 )); then
        return 1
    fi

    validEntries=($(printf "%s\n" "${validEntries[@]}" | LC_ALL=C sort -nr -u))
    normalizedMinuteThresholdScheduleCSV="${(j:,:)validEntries}"
}

function parseMinuteThresholdSchedule() {
    local rawValue="${1}"
    local warnOnInvalid="${2:-NO}"

    normalizeMinuteThresholdSchedule "${rawValue}" "${warnOnInvalid}" || return 1

    minutesBeforeDeadlineReminderScheduleResolvedCSV="${normalizedMinuteThresholdScheduleCSV}"
    minutesBeforeDeadlineReminderScheduleResolved=()
    if [[ -n "${minutesBeforeDeadlineReminderScheduleResolvedCSV}" ]]; then
        IFS=',' read -r -A minutesBeforeDeadlineReminderScheduleResolved <<< "${minutesBeforeDeadlineReminderScheduleResolvedCSV}"
    fi
    echo "${minutesBeforeDeadlineReminderScheduleResolvedCSV}"
}

function csvContainsValue() {
    local csvValue="${1}"
    local searchValue="${2}"
    local csvEntry=""
    local -a csvEntries=()

    [[ -n "${csvValue}" ]] || return 1

    IFS=',' read -r -A csvEntries <<< "${csvValue}"
    for csvEntry in "${csvEntries[@]}"; do
        [[ "${csvEntry}" == "${searchValue}" ]] && return 0
    done

    return 1
}

function appendValueToNumericCSV() {
    local csvValue="${1}"
    local valueToAdd="${2}"
    local csvEntry=""
    local normalizedCSV=""
    local -a csvEntries=()
    local -a mergedEntries=()

    [[ -n "${valueToAdd}" ]] || return 1

    if [[ -n "${csvValue}" ]]; then
        IFS=',' read -r -A csvEntries <<< "${csvValue}"
        for csvEntry in "${csvEntries[@]}"; do
            [[ -n "${csvEntry}" ]] && mergedEntries+=("${csvEntry}")
        done
    fi

    mergedEntries+=("${valueToAdd}")
    mergedEntries=($(printf "%s\n" "${mergedEntries[@]}" | LC_ALL=C sort -nr -u))
    normalizedCSV="${(j:,:)mergedEntries}"
    echo "${normalizedCSV}"
}

function resolveNextBaselineReminderEpoch() {
    local nowEpoch="${1:-$(date +%s)}"
    local scheduleDate=""
    local scheduleTime=""
    local scheduleTimestamp=""
    local scheduleEpoch=""
    local dayOffset=0

    if [[ -z "${dailyReminderTimesResolvedCSV}" ]]; then
        parseDailyReminderTimes "${dailyReminderTimes}" >/dev/null 2>&1 || return 1
    fi

    while (( dayOffset <= 1 )); do
        scheduleDate=$(date -v+${dayOffset}d -r "${nowEpoch}" "+%Y-%m-%d")

        for scheduleTime in "${dailyReminderTimesResolved[@]}"; do
            scheduleTimestamp="${scheduleDate}:${scheduleTime}:00"
            scheduleEpoch="$(epochFromScheduleTimestamp "${scheduleTimestamp}")"
            if [[ -n "${scheduleEpoch}" ]] && (( scheduleEpoch > nowEpoch )); then
                echo "${scheduleEpoch}"
                return 0
            fi
        done

        ((dayOffset++))
    done

    return 1
}

function preDeadlineThresholdStateSignature() {
    local deadlineReferenceEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"

    [[ -n "${deadlineReferenceEpoch}" ]] || return 1

    echo "${ddmVersionString}|${ddmBuildVersionString}|${deadlineReferenceEpoch}"
}

function ensurePreDeadlineThresholdStateForSignature() {
    local currentSignature="${1}"
    local storedSignature=""

    preDeadlineThresholdDeliveredCSV=""
    preDeadlineThresholdSkippedCSV=""

    [[ -n "${currentSignature}" ]] || return 1

    storedSignature="$(readReminderStateKey "PreDeadlineThresholdSignature")"
    if [[ "${storedSignature}" != "${currentSignature}" ]]; then
        notice "Pre-deadline threshold state reset for deadline/version signature '${currentSignature}'."
        if shouldManageDaemonScheduling; then
            writeReminderStateKey "PreDeadlineThresholdSignature" "${currentSignature}" || return 1
            deleteReminderStateKey "PreDeadlineThresholdDelivered" || return 1
            deleteReminderStateKey "PreDeadlineThresholdSkipped" || return 1
        fi
        return 0
    fi

    preDeadlineThresholdDeliveredCSV="$(readReminderStateKey "PreDeadlineThresholdDelivered")"
    preDeadlineThresholdSkippedCSV="$(readReminderStateKey "PreDeadlineThresholdSkipped")"
}

function markPreDeadlineThresholdStateValue() {
    local stateKey="${1}"
    local currentCSV="${2}"
    local thresholdMinutes="${3}"
    local updatedCSV=""

    [[ -n "${thresholdMinutes}" ]] || return 1
    csvContainsValue "${currentCSV}" "${thresholdMinutes}" && return 0

    updatedCSV="$(appendValueToNumericCSV "${currentCSV}" "${thresholdMinutes}")" || return 1
    writeReminderStateKey "${stateKey}" "${updatedCSV}"
}

function markPreDeadlineThresholdDelivered() {
    local thresholdMinutes="${1}"

    shouldManageDaemonScheduling || return 0

    ensurePreDeadlineThresholdStateForSignature "${preDeadlineThresholdSignature}" >/dev/null 2>&1 || return 0
    markPreDeadlineThresholdStateValue "PreDeadlineThresholdDelivered" "${preDeadlineThresholdDeliveredCSV}" "${thresholdMinutes}" || return 1
    preDeadlineThresholdDeliveredCSV="$(readReminderStateKey "PreDeadlineThresholdDelivered")"
    notice "Marked ${thresholdMinutes}-minute pre-deadline threshold delivered for current deadline/version."
}

function markPreDeadlineThresholdSkipped() {
    local thresholdMinutes="${1}"

    shouldManageDaemonScheduling || return 0

    ensurePreDeadlineThresholdStateForSignature "${preDeadlineThresholdSignature}" >/dev/null 2>&1 || return 0
    markPreDeadlineThresholdStateValue "PreDeadlineThresholdSkipped" "${preDeadlineThresholdSkippedCSV}" "${thresholdMinutes}" || return 1
    preDeadlineThresholdSkippedCSV="$(readReminderStateKey "PreDeadlineThresholdSkipped")"
    notice "Marked stale ${thresholdMinutes}-minute pre-deadline threshold skipped for current deadline/version."
}

function isPreDeadlineThresholdAlreadyHandled() {
    local thresholdMinutes="${1}"

    csvContainsValue "${preDeadlineThresholdDeliveredCSV}" "${thresholdMinutes}" && return 0
    csvContainsValue "${preDeadlineThresholdSkippedCSV}" "${thresholdMinutes}" && return 0

    return 1
}

function resolveNextPendingPreDeadlineThresholdEpoch() {
    local nowEpoch="${1:-$(date +%s)}"
    local deadlineReferenceEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"
    local thresholdMinutes=""
    local thresholdEpoch=""

    [[ -n "${minutesBeforeDeadlineReminderScheduleResolvedCSV}" ]] || return 1
    [[ -n "${deadlineReferenceEpoch}" && "${deadlineReferenceEpoch}" =~ ^[0-9]+$ ]] || return 1
    (( deadlineReferenceEpoch > nowEpoch )) || return 1

    preDeadlineThresholdSignature="$(preDeadlineThresholdStateSignature)" || return 1
    ensurePreDeadlineThresholdStateForSignature "${preDeadlineThresholdSignature}"

    for thresholdMinutes in "${minutesBeforeDeadlineReminderScheduleResolved[@]}"; do
        isPreDeadlineThresholdAlreadyHandled "${thresholdMinutes}" && continue
        thresholdEpoch=$(( deadlineReferenceEpoch - (thresholdMinutes * 60) ))
        if (( thresholdEpoch > nowEpoch )); then
            echo "${thresholdEpoch}|${thresholdMinutes}"
            return 0
        fi
    done

    return 1
}

function resolveAggressiveModeStartEpoch() {
    # Silent by design: callers use command substitution and notice() writes to stdout
    local nowEpoch="${1:-$(date +%s)}"
    local deadlineReferenceEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"
    local aggressiveStartEpoch=""

    [[ "${versionComparisonResult}" == "Update Required" ]] || return 1
    [[ -n "${deadlineReferenceEpoch}" && "${deadlineReferenceEpoch}" =~ ^[0-9]+$ ]] || return 1
    [[ "${aggressiveModePastDeadlineHours}" =~ ^[0-9]+$ ]] || return 1
    [[ -e "${aggressiveModeKillSwitchPath}" ]] && return 1

    aggressiveStartEpoch=$(( deadlineReferenceEpoch + (aggressiveModePastDeadlineHours * 3600) ))
    (( aggressiveStartEpoch > nowEpoch )) || return 1

    echo "${aggressiveStartEpoch}"
}

function setNextReminderScheduleForPendingThresholdOrBaseline() {
    local scheduleReason="${1:-Pre-deadline threshold or baseline schedule}"
    local nowEpoch="$(date +%s)"
    local thresholdResult=""
    local thresholdEpoch=""
    local thresholdMinutes=""
    local baselineEpoch=""
    local aggressiveStartEpoch=""

    shouldManageDaemonScheduling || return 0

    thresholdResult="$(resolveNextPendingPreDeadlineThresholdEpoch "${nowEpoch}")"
    if [[ -n "${thresholdResult}" ]]; then
        thresholdEpoch="${thresholdResult%%|*}"
        thresholdMinutes="${thresholdResult##*|}"
    fi

    baselineEpoch="$(resolveNextBaselineReminderEpoch "${nowEpoch}")"
    aggressiveStartEpoch="$(resolveAggressiveModeStartEpoch "${nowEpoch}")"

    # Thresholds always precede the deadline, so they always precede the aggressive-mode start
    if [[ -n "${thresholdEpoch}" ]] && { [[ -z "${baselineEpoch}" ]] || (( thresholdEpoch < baselineEpoch )); }; then
        setNextReminderScheduleExactEpoch "${thresholdEpoch}" "${scheduleReason}: ${thresholdMinutes}-minute pre-deadline threshold"
    elif [[ -n "${aggressiveStartEpoch}" ]] && { [[ -z "${baselineEpoch}" ]] || (( aggressiveStartEpoch < baselineEpoch )); }; then
        setNextReminderScheduleExactEpoch "${aggressiveStartEpoch}" "${scheduleReason}: aggressive-mode start (${aggressiveModePastDeadlineHours} hour(s) past effective deadline)"
    else
        setNextReminderScheduleBaseline "${scheduleReason}: baseline"
    fi
}

function setNextReminderScheduleForReevaluation() {
    local nowEpoch="$(date +%s)"
    local storedSchedule=""
    local storedEpoch=""
    local thresholdResult=""
    local thresholdEpoch=""
    local thresholdMinutes=""
    local aggressiveStartEpoch=""

    shouldManageDaemonScheduling || return 1

    storedSchedule="$(readReminderStateKey "NextScheduledReminder")"
    storedEpoch="$(epochFromScheduleTimestamp "${storedSchedule}")"
    [[ "${storedEpoch}" =~ ^[0-9]+$ ]] && (( storedEpoch > nowEpoch )) || return 1

    thresholdResult="$(resolveNextPendingPreDeadlineThresholdEpoch "${nowEpoch}")"
    if [[ -n "${thresholdResult}" ]]; then
        thresholdEpoch="${thresholdResult%%|*}"
        thresholdMinutes="${thresholdResult##*|}"
    fi

    aggressiveStartEpoch="$(resolveAggressiveModeStartEpoch "${nowEpoch}")"

    # Pull the stored schedule earlier when the re-resolved deadline needs it; never push it later
    if [[ -n "${thresholdEpoch}" ]] && (( thresholdEpoch < storedEpoch )); then
        setNextReminderScheduleExactEpoch "${thresholdEpoch}" "${reevaluationLabel} re-evaluation: ${thresholdMinutes}-minute pre-deadline threshold"
    elif [[ -n "${aggressiveStartEpoch}" ]] && (( aggressiveStartEpoch < storedEpoch )); then
        setNextReminderScheduleExactEpoch "${aggressiveStartEpoch}" "${reevaluationLabel} re-evaluation: aggressive-mode start (${aggressiveModePastDeadlineHours} hour(s) past effective deadline)"
    else
        setNextReminderScheduleExactEpoch "${storedEpoch}" "${reevaluationLabel} re-evaluation kept existing schedule"
    fi
}

function setNextReminderScheduleForQuietOrThreshold() {
    local quietTargetEpoch="${1}"
    local scheduleReason="${2:-Quiet period remains active from recent reminder interaction}"
    local nowEpoch="$(date +%s)"
    local thresholdResult=""
    local thresholdEpoch=""
    local thresholdMinutes=""
    local aggressiveStartEpoch=""

    shouldManageDaemonScheduling || return 0

    thresholdResult="$(resolveNextPendingPreDeadlineThresholdEpoch "${nowEpoch}")"
    if [[ -n "${thresholdResult}" ]]; then
        thresholdEpoch="${thresholdResult%%|*}"
        thresholdMinutes="${thresholdResult##*|}"
    fi

    aggressiveStartEpoch="$(resolveAggressiveModeStartEpoch "${nowEpoch}")"

    if [[ -n "${thresholdEpoch}" && -n "${quietTargetEpoch}" && "${quietTargetEpoch}" =~ ^[0-9]+$ ]] && (( thresholdEpoch < quietTargetEpoch )); then
        setNextReminderScheduleExactEpoch "${thresholdEpoch}" "Quiet-period bypass for ${thresholdMinutes}-minute pre-deadline threshold"
    elif [[ -n "${aggressiveStartEpoch}" && -n "${quietTargetEpoch}" && "${quietTargetEpoch}" =~ ^[0-9]+$ ]] && (( aggressiveStartEpoch < quietTargetEpoch )); then
        setNextReminderScheduleExactEpoch "${aggressiveStartEpoch}" "Quiet-period bypass for aggressive-mode start (${aggressiveModePastDeadlineHours} hour(s) past effective deadline)"
    else
        setNextReminderScheduleExactEpoch "${quietTargetEpoch}" "${scheduleReason}"
    fi
}

function computePreDeadlineThresholdMinutesRemaining() {
    local nowEpoch="$(date +%s)"
    local deadlineReferenceEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"
    local remainingSeconds=""

    preDeadlineThresholdMinutesRemaining=""
    [[ "${preDeadlineThresholdMinutes}" =~ ^[0-9]+$ && "${deadlineReferenceEpoch}" =~ ^[0-9]+$ ]] || return 1

    # Round up so on-time runs keep the threshold label; never exceed the crossed threshold.
    remainingSeconds=$(( deadlineReferenceEpoch - nowEpoch ))
    preDeadlineThresholdMinutesRemaining=$(( (remainingSeconds + 59) / 60 ))
    (( preDeadlineThresholdMinutesRemaining < 1 )) && preDeadlineThresholdMinutesRemaining=1
    (( preDeadlineThresholdMinutesRemaining > preDeadlineThresholdMinutes )) && preDeadlineThresholdMinutesRemaining="${preDeadlineThresholdMinutes}"

    return 0
}

function resolveDuePreDeadlineThresholdReminder() {
    local nowEpoch="$(date +%s)"
    local deadlineReferenceEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"
    local thresholdMinutes=""
    local thresholdEpoch=""
    local dueThreshold=""
    local staleThreshold=""
    local -a crossedThresholds=()
    local -a staleThresholds=()

    preDeadlineThresholdReminderMode="NO"
    preDeadlineThresholdMinutes=""
    preDeadlineThresholdMinutesRemaining=""

    [[ "${versionComparisonResult}" == "Update Required" ]] || return 1
    [[ "${pastDeadlineRestartEffective}" == "Off" ]] || return 1
    [[ -n "${minutesBeforeDeadlineReminderScheduleResolvedCSV}" ]] || return 1
    [[ -n "${deadlineReferenceEpoch}" && "${deadlineReferenceEpoch}" =~ ^[0-9]+$ ]] || return 1
    (( deadlineReferenceEpoch > nowEpoch )) || return 1

    preDeadlineThresholdSignature="$(preDeadlineThresholdStateSignature)" || return 1
    ensurePreDeadlineThresholdStateForSignature "${preDeadlineThresholdSignature}"

    for thresholdMinutes in "${minutesBeforeDeadlineReminderScheduleResolved[@]}"; do
        isPreDeadlineThresholdAlreadyHandled "${thresholdMinutes}" && continue
        thresholdEpoch=$(( deadlineReferenceEpoch - (thresholdMinutes * 60) ))
        if (( nowEpoch >= thresholdEpoch )); then
            crossedThresholds+=("${thresholdMinutes}")
        fi
    done

    (( ${#crossedThresholds[@]} > 0 )) || return 1

    dueThreshold="${crossedThresholds[-1]}"
    for staleThreshold in "${crossedThresholds[@]}"; do
        [[ "${staleThreshold}" == "${dueThreshold}" ]] && continue
        staleThresholds+=("${staleThreshold}")
    done

    for staleThreshold in "${staleThresholds[@]}"; do
        markPreDeadlineThresholdSkipped "${staleThreshold}"
    done

    preDeadlineThresholdReminderMode="YES"
    preDeadlineThresholdMinutes="${dueThreshold}"
    computePreDeadlineThresholdMinutesRemaining
    notice "Pre-deadline threshold reminder due: ${preDeadlineThresholdMinutes} minute(s) before enforcement deadline (${preDeadlineThresholdMinutesRemaining:-${preDeadlineThresholdMinutes}} minute(s) remaining)."
    return 0
}

function isPreDeadlineThresholdReminderMode() {
    [[ "${preDeadlineThresholdReminderMode}" == "YES" ]]
}

function completePreDeadlineThresholdReminderDelivery() {
    local deliveredThresholdMinutes="${preDeadlineThresholdMinutes}"

    isPreDeadlineThresholdReminderMode || return 0

    markPreDeadlineThresholdDelivered "${deliveredThresholdMinutes}"
    if resolveDuePreDeadlineThresholdReminder; then
        setNextReminderScheduleImmediate "Scheduled after pre-deadline threshold dialog remained open: ${preDeadlineThresholdMinutes}-minute pre-deadline threshold already due"
    elif isAggressiveModeActive; then
        setNextReminderScheduleInSeconds "$(( aggressiveModeFrequencyMinutes * 60 ))" "Scheduled aggressive-mode redisplay after late ${deliveredThresholdMinutes}-minute pre-deadline threshold acknowledgment"
    else
        setNextReminderScheduleForPendingThresholdOrBaseline "Scheduled after ${deliveredThresholdMinutes}-minute pre-deadline threshold reminder"
    fi
}

function shouldAutoRefreshOpenDialogAtPreDeadlineThreshold() {
    shouldManageDaemonScheduling || return 1
    isPastDeadlineForceMode && return 1
    [[ -n "${minutesBeforeDeadlineReminderScheduleResolvedCSV}" ]] || return 1

    return 0
}

function monitorOpenDialogForPreDeadlineThreshold() {
    local dialogPid="${1}"
    local refreshMarkerPath="${2}"
    local deadlineReferenceEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"
    local thresholdResult=""
    local watchedThresholdEpoch=""
    local watchedThresholdMinutes=""
    local nowEpoch=""
    local sleepSeconds=5

    shouldAutoRefreshOpenDialogAtPreDeadlineThreshold || return 0
    [[ -n "${dialogPid}" && -n "${refreshMarkerPath}" ]] || return 0

    while kill -0 "${dialogPid}" >/dev/null 2>&1; do
        nowEpoch="$(date +%s)"

        if [[ -n "${watchedThresholdEpoch}" && "${watchedThresholdEpoch}" =~ ^[0-9]+$ ]] && (( nowEpoch >= watchedThresholdEpoch )); then
            # A wake from sleep can also cross the deadline; no refreshed threshold dialog would replace this one
            if [[ "${deadlineReferenceEpoch}" =~ ^[0-9]+$ ]] && (( nowEpoch >= deadlineReferenceEpoch )); then
                notice "Pre-deadline threshold ${watchedThresholdMinutes}-minute reminder became due while a reminder dialog was open, but the effective deadline has passed; leaving the open dialog in place."
                watchedThresholdEpoch=""
                watchedThresholdMinutes=""
            else
                notice "Pre-deadline threshold ${watchedThresholdMinutes}-minute reminder became due while a reminder dialog was open; refreshing dialog."
                printf "%s|%s\n" "${watchedThresholdMinutes}" "${watchedThresholdEpoch}" > "${refreshMarkerPath}" 2>/dev/null || true
                kill -TERM "${dialogPid}" >/dev/null 2>&1 || return 0
                sleep 2
                if kill -0 "${dialogPid}" >/dev/null 2>&1; then
                    warning "swiftDialog process ${dialogPid} did not exit after threshold auto-refresh request; forcing termination."
                    kill -KILL "${dialogPid}" >/dev/null 2>&1 || true
                fi
                return 0
            fi
        fi

        thresholdResult="$(resolveNextPendingPreDeadlineThresholdEpoch "${nowEpoch}")"
        if [[ -n "${thresholdResult}" ]]; then
            watchedThresholdEpoch="${thresholdResult%%|*}"
            watchedThresholdMinutes="${thresholdResult##*|}"
            if [[ "${watchedThresholdEpoch}" =~ ^[0-9]+$ ]]; then
                sleepSeconds=$(( watchedThresholdEpoch - nowEpoch ))
                if (( sleepSeconds > 30 )); then
                    sleepSeconds=30
                elif (( sleepSeconds < 1 )); then
                    sleepSeconds=1
                fi
            else
                sleepSeconds=5
            fi
        else
            watchedThresholdEpoch=""
            watchedThresholdMinutes=""
            sleepSeconds=5
        fi

        sleep "${sleepSeconds}"
    done
}

function handlePreDeadlineThresholdDialogAutoRefresh() {
    local triggeredThresholdMinutes="${1}"

    if isPreDeadlineThresholdReminderMode; then
        completePreDeadlineThresholdReminderDelivery
    elif resolveDuePreDeadlineThresholdReminder; then
        setNextReminderScheduleImmediate "Scheduled after open reminder dialog crossed ${preDeadlineThresholdMinutes}-minute pre-deadline threshold"
    elif isAggressiveModeActive; then
        setNextReminderScheduleInSeconds "$(( aggressiveModeFrequencyMinutes * 60 ))" "Scheduled aggressive-mode redisplay after dialog auto-refresh for ${triggeredThresholdMinutes:-unknown}-minute pre-deadline threshold"
    else
        warning "Dialog auto-refresh requested for ${triggeredThresholdMinutes:-unknown}-minute pre-deadline threshold, but no threshold is currently due; falling back to pending threshold or baseline schedule."
        setNextReminderScheduleForPendingThresholdOrBaseline "Scheduled after threshold dialog auto-refresh fallback"
    fi
}

function ensureLaunchDaemonHeartbeat() {
    local bootstrapOutput=""

    shouldManageDaemonScheduling || return 0

    if launchctl print "system/${dorLaunchDaemonLabel}" >/dev/null 2>&1; then
        return 0
    fi

    if [[ ! -f "${dorLaunchDaemonPath}" ]]; then
        warning "Unable to recover LaunchDaemon heartbeat because '${dorLaunchDaemonPath}' is missing; controlled redeployment is required."
        return 0
    fi

    if /usr/bin/xattr -p com.apple.quarantine "${dorLaunchDaemonPath}" >/dev/null 2>&1; then
        warning "LaunchDaemon plist '${dorLaunchDaemonPath}' carries com.apple.quarantine. Runtime recovery will not remove trust metadata; validate the plist and perform a controlled redeployment or targeted quarantine removal."
    fi

    if ! bootstrapOutput="$(launchctl bootstrap system "${dorLaunchDaemonPath}" 2>&1)"; then
        bootstrapOutput="${bootstrapOutput//$'\n'/; }"
        warning "Unable to recover LaunchDaemon heartbeat for '${dorLaunchDaemonLabel}': ${bootstrapOutput:-no launchctl output}"
        return 0
    fi

    if ! launchctl print "system/${dorLaunchDaemonLabel}" >/dev/null 2>&1; then
        warning "launchctl bootstrap returned success, but '${dorLaunchDaemonLabel}' could not be verified with label-specific launchctl print."
        return 0
    fi

    notice "Recovered LaunchDaemon heartbeat '${dorLaunchDaemonLabel}'."
    return 0
}

function scheduleNextReminderAtEpoch() {
    local targetEpoch="${1}"
    local scheduleReason="${2:-Scheduled next reminder}"
    local scheduleTimestamp=""
    local nowEpoch="$(date +%s)"

    shouldManageDaemonScheduling || return 0

    if [[ -z "${targetEpoch}" ]]; then
        warning "scheduleNextReminderAtEpoch called without a target epoch; falling back to baseline scheduling."
        scheduleNextBaselineReminder "${scheduleReason}"
        return 0
    fi

    if (( targetEpoch <= nowEpoch )); then
        queueImmediateReminderCheck "${scheduleReason}"
        return 0
    fi

    scheduleTimestamp="$(scheduleTimestampFromEpoch "${targetEpoch}")"
    if [[ -z "${scheduleTimestamp}" ]]; then
        warning "Unable to format scheduled reminder epoch '${targetEpoch}'; falling back to baseline scheduling."
        scheduleNextBaselineReminder "${scheduleReason}"
        return 0
    fi

    if ! writeReminderStateKey "NextScheduledReminder" "${scheduleTimestamp}"; then
        warning "Unable to update NextScheduledReminder; leaving daemon scheduler state unchanged."
        return 1
    fi
    notice "Scheduled next daemon reminder for ${scheduleTimestamp} (${scheduleReason})."
    ensureLaunchDaemonHeartbeat
}

function scheduleNextReminderInMinutes() {
    local minutesUntilReminder="${1}"
    local scheduleReason="${2:-Scheduled next reminder in minutes}"
    local targetEpoch=""

    shouldManageDaemonScheduling || return 0

    if [[ ! "${minutesUntilReminder}" =~ ^[0-9]+$ ]]; then
        warning "Invalid scheduleNextReminderInMinutes value '${minutesUntilReminder}'; falling back to baseline scheduling."
        scheduleNextBaselineReminder "${scheduleReason}"
        return 0
    fi

    targetEpoch=$(( $(date +%s) + (minutesUntilReminder * 60) ))
    scheduleNextReminderAtEpoch "${targetEpoch}" "${scheduleReason}"
}

function scheduleNextBaselineReminder() {
    local scheduleReason="${1:-Baseline reminder schedule}"
    local targetEpoch=""

    shouldManageDaemonScheduling || return 0

    targetEpoch="$(resolveNextBaselineReminderEpoch "$(date +%s)")"
    if [[ -z "${targetEpoch}" ]]; then
        warning "Unable to resolve next baseline reminder time from DailyReminderTimes; leaving existing scheduler state unchanged."
        return 1
    fi

    scheduleNextReminderAtEpoch "${targetEpoch}" "${scheduleReason}"
}

function disableDaemonDrivenRuns() {
    local scheduleReason="${1:-Daemon-driven reminders disabled}"

    shouldManageDaemonScheduling || return 0

    if ! writeReminderStateKey "NextScheduledReminder" "FALSE"; then
        warning "Unable to disable daemon-driven reminders in scheduler state."
        return 1
    fi
    notice "${scheduleReason}."
    ensureLaunchDaemonHeartbeat
}

function queueImmediateReminderCheck() {
    local scheduleReason="${1:-Queued immediate reminder check}"

    shouldManageDaemonScheduling || return 0

    if ! deleteReminderStateKey "NextScheduledReminder"; then
        warning "Unable to clear NextScheduledReminder for immediate daemon check."
        return 1
    fi
    notice "${scheduleReason}."
    ensureLaunchDaemonHeartbeat
    removeDorPidFile
    launchctl kickstart -k "system/${dorLaunchDaemonLabel}" >/dev/null 2>&1 || true
}

function setNextReminderScheduleBaseline() {
    nextReminderScheduleMode="baseline"
    nextReminderScheduleEpoch=""
    nextReminderScheduleReason="${1:-Baseline reminder schedule}"
}

function setNextReminderScheduleExactEpoch() {
    nextReminderScheduleMode="exact"
    nextReminderScheduleEpoch="${1}"
    nextReminderScheduleReason="${2:-Scheduled exact reminder time}"
}

function setNextReminderScheduleImmediate() {
    nextReminderScheduleMode="immediate"
    nextReminderScheduleEpoch=""
    nextReminderScheduleReason="${1:-Queued immediate reminder check}"
}

function setNextReminderScheduleDisabled() {
    nextReminderScheduleMode="disabled"
    nextReminderScheduleEpoch=""
    nextReminderScheduleReason="${1:-Daemon-driven reminders disabled}"
}

function setNextReminderScheduleInSeconds() {
    local secondsUntilReminder="${1}"
    local scheduleReason="${2:-Scheduled reminder after quiet period}"
    local targetEpoch=""

    if [[ ! "${secondsUntilReminder}" =~ ^[0-9]+$ ]]; then
        return 1
    fi

    targetEpoch=$(( $(date +%s) + secondsUntilReminder ))
    setNextReminderScheduleExactEpoch "${targetEpoch}" "${scheduleReason}"
}

function applyScheduledExitAction() {
    shouldManageDaemonScheduling || return 0

    case "${nextReminderScheduleMode}" in
        disabled)
            disableDaemonDrivenRuns "${nextReminderScheduleReason}"
            ;;
        immediate)
            queueImmediateReminderCheck "${nextReminderScheduleReason}"
            ;;
        exact)
            scheduleNextReminderAtEpoch "${nextReminderScheduleEpoch}" "${nextReminderScheduleReason}"
            ;;
        baseline|*)
            scheduleNextBaselineReminder "${nextReminderScheduleReason}"
            ;;
    esac
}

# Fatal and direct exits must also remove this run's private /var/tmp directory
trap cleanupDialogRuntimeArtifacts EXIT

function formatDeadlineFromISO8601() {
    local sourceTimestamp="${1}"
    local requestedFormat="${2}"
    local formattedDeadline=""
    local sourceEpoch=""

    sourceEpoch="$(epochFromISO8601Timestamp "${sourceTimestamp}")"
    if [[ -n "${sourceEpoch}" ]]; then
        formattedDeadline=$(formatDeadlineFromEpoch "${sourceEpoch}" "${requestedFormat}")
    fi
    if [[ -z "${formattedDeadline}" ]]; then
        formattedDeadline=$(formatDateWithLanguageCode "${deadlineFormatLanguageCode}" "%Y-%m-%dT%H:%M:%S" "${sourceTimestamp}" "${requestedFormat}")
    fi
    if [[ -z "${formattedDeadline}" ]]; then
        if [[ -n "${sourceEpoch}" ]]; then
            formattedDeadline=$(formatDeadlineFromEpoch "${sourceEpoch}" "+%a, %d-%b-%Y, %-l:%M %p")
        else
            formattedDeadline=$(formatDateWithLanguageCode "${deadlineFormatLanguageCode}" "%Y-%m-%dT%H:%M:%S" "${sourceTimestamp}" "+%a, %d-%b-%Y, %-l:%M %p")
        fi
    fi

    formattedDeadline="$(trimSurroundingWhitespace "${formattedDeadline}")"
    echo "${formattedDeadline}"
}

function epochFromISO8601Timestamp() {
    local sourceTimestamp="${1}"
    local year=0
    local month=0
    local day=0
    local hour=0
    local minute=0
    local second=0
    local offsetSign="+"
    local offsetHours=0
    local offsetMinutes=0
    local totalOffsetMinutes=0
    local days=0
    local parsedEpoch=""

    if [[ "${sourceTimestamp}" =~ '^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$' ]]; then
        year=$(( 10#${match[1]} ))
        month=$(( 10#${match[2]} ))
        day=$(( 10#${match[3]} ))
        hour=$(( 10#${match[4]} ))
        minute=$(( 10#${match[5]} ))
        second=$(( 10#${match[6]} ))
    elif [[ "${sourceTimestamp}" =~ '^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})([+-])([0-9]{2}):?([0-9]{2})$' ]]; then
        year=$(( 10#${match[1]} ))
        month=$(( 10#${match[2]} ))
        day=$(( 10#${match[3]} ))
        hour=$(( 10#${match[4]} ))
        minute=$(( 10#${match[5]} ))
        second=$(( 10#${match[6]} ))
        offsetSign="${match[7]}"
        offsetHours=$(( 10#${match[8]} ))
        offsetMinutes=$(( 10#${match[9]} ))
    elif [[ "${sourceTimestamp}" =~ '^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})$' ]]; then
        # Device-local (no zone); date -jf silently rolls impossible values forward (02-30 becomes 03-02), so range-check first
        year=$(( 10#${match[1]} ))
        month=$(( 10#${match[2]} ))
        day=$(( 10#${match[3]} ))
        hour=$(( 10#${match[4]} ))
        minute=$(( 10#${match[5]} ))
        second=$(( 10#${match[6]} ))
        isValidCivilDate "${year}" "${month}" "${day}" || return 1
        (( hour <= 23 && minute <= 59 && second <= 59 )) || return 1
        parsedEpoch=$(date -jf "%Y-%m-%dT%H:%M:%S" "${sourceTimestamp}" "+%s" 2>/dev/null)
        [[ -n "${parsedEpoch}" ]] || return 1
        echo "${parsedEpoch}"
        return 0
    else
        return 1
    fi

    if ! isValidCivilDate "${year}" "${month}" "${day}"; then
        return 1
    fi

    if (( hour > 23 || minute > 59 || second > 59 || offsetHours > 23 || offsetMinutes > 59 )); then
        return 1
    fi

    if ! ddmDaysFromCivil "${year}" "${month}" "${day}"; then
        return 1
    fi
    days="${ddmDaysFromCivilResult}"

    totalOffsetMinutes=$(( (offsetHours * 60) + offsetMinutes ))
    if [[ "${offsetSign}" == "-" ]]; then
        totalOffsetMinutes=$(( -totalOffsetMinutes ))
    fi

    parsedEpoch=$(( (days * 86400) + (hour * 3600) + (minute * 60) + second - (totalOffsetMinutes * 60) ))
    echo "${parsedEpoch}"
}

function formatDeadlineFromEpoch() {
    local sourceEpoch="${1}"
    local requestedFormat="${2}"
    local formattedDeadline=""

    formattedDeadline=$(formatDateWithLanguageCode "${deadlineFormatLanguageCode}" "%s" "${sourceEpoch}" "${requestedFormat}")
    if [[ -z "${formattedDeadline}" ]]; then
        formattedDeadline=$(formatDateWithLanguageCode "${deadlineFormatLanguageCode}" "%s" "${sourceEpoch}" "+%a, %d-%b-%Y, %-l:%M %p")
    fi

    formattedDeadline="$(trimSurroundingWhitespace "${formattedDeadline}")"
    echo "${formattedDeadline}"
}

function deriveRelativeDeadlineTimeFormat() {
    local deadlineFormat="${1}"
    local normalizedFormat="${deadlineFormat#+}"
    local derivedFormat=""

    derivedFormat=$(printf '%s' "${normalizedFormat}" | /usr/bin/perl -ne '
        if (/(%[-_0^#]*[kKlHIrRTX].*)/) {
            $value = $1;
            $prefix = $`;
            if ($prefix =~ /(%[-_0^#]*[pP][[:space:],;:|\/.-]*)$/) {
                $value = $1 . $value;
            }
            $value =~ s/^[[:space:],;:|\/.-]+//;
            print "+$value";
            exit;
        }
    ')

    if [[ -z "${derivedFormat}" ]]; then
        case "${deadlineFormat}" in
            *%H*|*%k*|*%R*|*%T*) derivedFormat="+%H:%M" ;;
            *)                   derivedFormat="+%-l:%M %p" ;;
        esac
    fi

    echo "${derivedFormat}"
}

function formatTimeHumanReadableFromEpoch() {
    local targetEpoch="${1}"
    local timeHumanReadable=""

    if [[ -z "${targetEpoch}" ]] || ! [[ "${targetEpoch}" =~ ^[0-9]+$ ]]; then
        return 1
    fi

    timeHumanReadable=$( formatDateWithLanguageCode "${deadlineFormatLanguageCode}" "%s" "${targetEpoch}" "${relativeDeadlineTimeFormatHumanReadable}" )
    if [[ -z "${timeHumanReadable}" ]]; then
        return 1
    fi

    timeHumanReadable=${timeHumanReadable// AM/ a.m.}
    timeHumanReadable=${timeHumanReadable// PM/ p.m.}
    timeHumanReadable="$(trimSurroundingWhitespace "${timeHumanReadable}")"

    echo "${timeHumanReadable}"
}

function formatRelativeDeadlineHumanReadable() {
    local targetEpoch="${1}"
    local absoluteFallback="${2}"
    local targetDate=""
    local todayDate=""
    local tomorrowDate=""
    local targetTime=""
    local relativeDeadlineHumanReadable=""

    if [[ -n "${targetEpoch}" ]] && [[ "${targetEpoch}" =~ ^[0-9]+$ ]]; then
        targetDate=$( date -jf "%s" "${targetEpoch}" "+%Y-%m-%d" 2>/dev/null )
        todayDate=$( date "+%Y-%m-%d" )
        tomorrowDate=$( date -v+1d "+%Y-%m-%d" )
        targetTime=$( formatTimeHumanReadableFromEpoch "${targetEpoch}" 2>/dev/null )

        if [[ -n "${targetDate}" ]] && [[ -n "${targetTime}" ]]; then
            if [[ "${targetDate}" == "${todayDate}" ]]; then
                relativeDeadlineHumanReadable="${relativeDeadlineToday}, ${targetTime}"
            elif [[ "${targetDate}" == "${tomorrowDate}" ]]; then
                relativeDeadlineHumanReadable="${relativeDeadlineTomorrow}, ${targetTime}"
            fi
        fi
    fi

    if [[ -z "${relativeDeadlineHumanReadable}" ]]; then
        relativeDeadlineHumanReadable="${absoluteFallback}"
    fi

    relativeDeadlineHumanReadable="$(trimSurroundingWhitespace "${relativeDeadlineHumanReadable}")"
    echo "${relativeDeadlineHumanReadable}"
}

function computeSignedDaysRemainingDisplay() {
    local targetEpoch="${1}"
    local referenceEpoch="${2:-$(date +%s)}"
    local secondsUntilDeadline=0
    local overdueSeconds=0
    local daysRemaining=0

    if [[ -z "${targetEpoch}" || ! "${targetEpoch}" =~ ^[0-9]+$ ]]; then
        return 1
    fi

    if [[ -z "${referenceEpoch}" || ! "${referenceEpoch}" =~ ^[0-9]+$ ]]; then
        referenceEpoch=$(date +%s)
    fi

    secondsUntilDeadline=$(( targetEpoch - referenceEpoch ))

    if (( secondsUntilDeadline >= 0 )); then
        daysRemaining=$(( (secondsUntilDeadline + 43200) / 86400 ))
    else
        overdueSeconds=$(( -secondsUntilDeadline ))
        daysRemaining=$(( -1 - (overdueSeconds / 86400) ))
    fi

    echo "${daysRemaining}"
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Preference Loading and Management
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function normalizeBooleanValue() {
    local value="${1}"
    case "${value:l}" in
        1|true|yes) echo "YES" ;;
        0|false|no) echo "NO" ;;
        *)         echo "" ;;
    esac
}

function normalizePastDeadlineRestartBehaviorValue() {
    local value="${1}"
    local normalizedValue="${value//[[:space:]]/}"

    case "${normalizedValue:l}" in
        off)    echo "Off" ;;
        prompt) echo "Prompt" ;;
        force)  echo "Force" ;;
        *)      echo "Off" ;;
    esac
}

function setPreferenceValue() {
    local targetVariable="${1}"
    local managedValue="${2}"
    local managedKeyExists="${3}"
    local localValue="${4}"
    local localKeyExists="${5}"
    local defaultValue="${6}"
    local chosenValue=""

    if [[ "${managedKeyExists}" == "true" ]]; then
        chosenValue="${managedValue}"
        preferenceExplicitlySet["${targetVariable}"]="true"
    elif [[ "${localKeyExists}" == "true" ]]; then
        chosenValue="${localValue}"
        preferenceExplicitlySet["${targetVariable}"]="true"
    else
        chosenValue="${defaultValue}"
        unset "preferenceExplicitlySet[${targetVariable}]"
    fi

    printf -v "${targetVariable}" '%s' "${chosenValue}"
}

function setAllowlistPreferenceValue() {
    local targetVariable="${1}"
    local managedValue="${2}"
    local managedKeyExists="${3}"
    local localValue="${4}"
    local localKeyExists="${5}"
    local defaultValue="${6}"
    local chosenValue="${defaultValue}"

    # Preserve intentional empty-string overrides for this specific key.
    if [[ "${managedKeyExists}" == "true" ]]; then
        chosenValue="${managedValue}"
    elif [[ "${localKeyExists}" == "true" ]]; then
        chosenValue="${localValue}"
    fi

    printf -v "${targetVariable}" '%s' "${chosenValue}"
}

function setNumericPreferenceValue() {
    local targetVariable="${1}"
    local managedValue="${2}"
    local managedKeyExists="${3}"
    local localValue="${4}"
    local localKeyExists="${5}"
    local defaultValue="${6}"
    local candidate="${defaultValue}"

    if [[ "${managedKeyExists}" == "true" ]]; then
        if [[ "${managedValue}" =~ ^[0-9]+$ ]] && (( managedValue >= 0 && managedValue <= 999 )); then
            candidate="${managedValue}"
            preferenceExplicitlySet["${targetVariable}"]="true"
        else
            warning "Invalid managed numeric preference '${targetVariable}' value '${managedValue}'; using default '${defaultValue}'."
            unset "preferenceExplicitlySet[${targetVariable}]"
        fi
    elif [[ "${localKeyExists}" == "true" ]]; then
        if [[ "${localValue}" =~ ^[0-9]+$ ]] && (( localValue >= 0 && localValue <= 999 )); then
            candidate="${localValue}"
            preferenceExplicitlySet["${targetVariable}"]="true"
        else
            warning "Invalid local numeric preference '${targetVariable}' value '${localValue}'; using default '${defaultValue}'."
            unset "preferenceExplicitlySet[${targetVariable}]"
        fi
    else
        unset "preferenceExplicitlySet[${targetVariable}]"
    fi

    printf -v "${targetVariable}" '%s' "${candidate}"
}

function setBooleanPreferenceValue() {
    local targetVariable="${1}"
    local managedValue="${2}"
    local localValue="${3}"
    local defaultValue="${4}"
    local chosenValue="${defaultValue}"
    local normalized=""

    # Managed takes precedence
    if [[ -n "${managedValue}" ]]; then
        normalized=$(normalizeBooleanValue "${managedValue}")
        [[ -n "${normalized}" ]] && chosenValue="${normalized}"
    elif [[ -n "${localValue}" ]]; then
        normalized=$(normalizeBooleanValue "${localValue}")
        [[ -n "${normalized}" ]] && chosenValue="${normalized}"
    fi

    printf -v "${targetVariable}" '%s' "${chosenValue}"
}

function loadDefaultPreferences() {
    preferenceExplicitlySet=()

    for prefKey in "${(@k)preferenceConfiguration}"; do
        local prefConfig="${preferenceConfiguration[$prefKey]}"
        local defaultValue="${prefConfig#*|}"
        printf -v "${prefKey}" '%s' "${defaultValue}"
    done
}

# One PlistBuddy call per key: PlistBuddy prints "File Doesn't Exist, Will Create: <path>"
# on stdout when the plist vanishes, so never store output from a failed read.
# Returns 0 = found (value in preferencePlistReadValue), 1 = key absent, 2 = plist missing or unreadable.
function readPreferencePlistValue() {
    local plistPath="${1}"
    local plistKey="${2}"
    local readOutput=""
    local readStatus=0

    preferencePlistReadValue=""

    readOutput=$(/usr/libexec/PlistBuddy -c "Print :${plistKey}" "${plistPath}" 2>/dev/null)
    readStatus=$?

    if (( readStatus == 0 )); then
        preferencePlistReadValue="${readOutput}"
        return 0
    fi

    if [[ ! -f "${plistPath}" || "${readOutput}" == "File Doesn't Exist"* || "${readOutput}" == "Error Reading File"* ]]; then
        preferencePlistReadDisturbed="true"
        return 2
    fi

    return 1
}

function preferencePlistFingerprint() {
    [[ -f "${1}" ]] || return 0
    stat -f '%i:%m:%z' "${1}" 2>/dev/null
}

# Ready = plist exists, passes plutil -lint, and fingerprint is stable across two checks 1 second apart
function waitForPreferencePlistStable() {
    local plistPath="${1}"
    local deadlineSeconds="${2}"
    local previousFingerprint=""
    local currentFingerprint=""

    while (( SECONDS < deadlineSeconds )); do
        currentFingerprint="$(preferencePlistFingerprint "${plistPath}")"
        if [[ -n "${currentFingerprint}" && "${currentFingerprint}" == "${previousFingerprint}" ]] && /usr/bin/plutil -lint "${plistPath}" >/dev/null 2>&1; then
            return 0
        fi
        previousFingerprint="${currentFingerprint}"
        sleep 1
    done

    return 1
}

function resetPreferenceLoadState() {
    local dynamicVariable=""

    for dynamicVariable in "${dynamicLocalizedPreferenceVariables[@]}"; do
        unset "${dynamicVariable}"
    done

    dynamicLocalizedPreferenceVariables=()
    preferenceExplicitlySet=()
    dateFormatDeadlineHumanReadableLocalized=()
    preferencePlistReadValue=""
    preferencePlistReadDisturbed="false"
}

function isKnownPreferencePlistKey() {
    internalPreferenceKeyForPlistKey "${1}" >/dev/null 2>&1
}

function internalPreferenceKeyForPlistKey() {
    local plistKey="${1}"
    local prefKey=""

    for prefKey in "${(@k)preferenceConfiguration}"; do
        if [[ "${plistKeyMap[$prefKey]:-$prefKey}" == "${plistKey}" ]]; then
            echo "${prefKey}"
            return 0
        fi
    done

    return 1
}

function loadDynamicLocalizedPreferenceOverridesFromPlist() {
    local plistPath="${1}"
    local rawKey=""
    local plistKeys=()
    local variableNameRegex='^[A-Za-z][A-Za-z0-9_]*$'

    while IFS= read -r rawKey; do
        [[ -n "${rawKey}" ]] && plistKeys+=("${rawKey}")
    done < <(/usr/libexec/PlistBuddy -c "Print" "${plistPath}" 2>/dev/null | awk '
        /^    / && /Localized_/ {
            key=$0
            sub(/^    /, "", key)
            sub(/ =.*/, "", key)
            print key
        }
    ')

    for rawKey in "${plistKeys[@]}"; do
        local baseRaw="${rawKey%%Localized_*}"
        local codePart="${rawKey##*Localized_}"
        local languageCode=""
        local internalBase=""
        local internalSuffix=""
        local internalKey=""
        local dynamicValue=""

        [[ -z "${baseRaw}" || -z "${codePart}" ]] && continue

        if isKnownPreferencePlistKey "${rawKey}"; then
            continue
        fi

        languageCode="$(sanitizeLanguageCode "${codePart}")"
        if [[ -z "${languageCode}" ]]; then
            warning "Ignoring localized preference key ${(q)rawKey}; language code is not recognized."
            continue
        fi

        if internalBase="$(internalPreferenceKeyForPlistKey "${baseRaw}")"; then
            :
        else
            internalBase="${baseRaw:0:1:l}${baseRaw:1}"
        fi

        if [[ "${internalBase}" == "dateFormatDeadlineHumanReadable" ]]; then
            if readPreferencePlistValue "${plistPath}" "${rawKey}"; then
                dateFormatDeadlineHumanReadableLocalized[${languageCode}]="${preferencePlistReadValue}"
            fi
            continue
        fi

        internalSuffix="$(languageSuffixForCode "${languageCode}")"
        internalKey="${internalBase}Localized${internalSuffix}"
        if [[ ! "${internalKey}" =~ ${variableNameRegex} ]]; then
            warning "Ignoring localized preference key ${(q)rawKey}; preference name is not recognized."
            continue
        fi

        readPreferencePlistValue "${plistPath}" "${rawKey}" || continue
        dynamicValue="${preferencePlistReadValue}"

        printf -v "${internalKey}" '%s' "${dynamicValue}"
        preferenceExplicitlySet["${internalKey}"]="true"
        dynamicLocalizedPreferenceVariables+=("${internalKey}")
    done
}

# Returns 1 when neither managed nor local preferences exist (defaults loaded)
function loadPreferenceOverridesOnce() {
    # Check if managed preferences exist
    local hasManagedPrefs=false
    if [[ -f ${managedPreferencesPlist}.plist ]]; then
        hasManagedPrefs=true
        preFlight "Reading preference overrides from '${managedPreferencesPlist}.plist'"
    fi
    
    # Check if local preferences exist
    local hasLocalPrefs=false
    if [[ -f ${localPreferencesPlist}.plist ]]; then
        hasLocalPrefs=true
        preFlight "Reading preference overrides from '${localPreferencesPlist}.plist'"
    fi
    
    if [[ "${hasManagedPrefs}" == "false" && "${hasLocalPrefs}" == "false" ]]; then
        preFlight "No client-side preferences found; using script-defined defaults"
        loadDefaultPreferences
        resolveDiskSpaceWarningThreshold
        return 1
    fi
    
    # Load all preferences using the configuration map
    for prefKey in "${(@k)preferenceConfiguration}"; do
        local prefConfig="${preferenceConfiguration[$prefKey]}"
        local prefType="${prefConfig%%|*}"
        local defaultValue="${prefConfig#*|}"
        local plistKey="${plistKeyMap[$prefKey]:-$prefKey}"
        
        # Read managed value
        local managedValue=""
        local managedKeyExists="false"
        if [[ "${hasManagedPrefs}" == "true" ]]; then
            if readPreferencePlistValue "${managedPreferencesPlist}.plist" "${plistKey}"; then
                managedKeyExists="true"
                managedValue="${preferencePlistReadValue}"
            fi
        fi
        
        # Read local value
        local localValue=""
        local localKeyExists="false"
        if [[ "${hasLocalPrefs}" == "true" ]]; then
            if readPreferencePlistValue "${localPreferencesPlist}.plist" "${plistKey}"; then
                localKeyExists="true"
                localValue="${preferencePlistReadValue}"
            fi
        fi
        
        # Apply the preference based on type
        case "${prefType}" in
            numeric)
                setNumericPreferenceValue "${prefKey}" "${managedValue}" "${managedKeyExists}" "${localValue}" "${localKeyExists}" "${defaultValue}"
                ;;
            boolean)
                setBooleanPreferenceValue "${prefKey}" "${managedValue}" "${localValue}" "${defaultValue}"
                ;;
            string|*)
                if [[ "${prefKey}" == "acceptableAssertionApplicationNames" ]]; then
                    setAllowlistPreferenceValue "${prefKey}" "${managedValue}" "${managedKeyExists}" "${localValue}" "${localKeyExists}" "${defaultValue}"
                else
                    setPreferenceValue "${prefKey}" "${managedValue}" "${managedKeyExists}" "${localValue}" "${localKeyExists}" "${defaultValue}"
                fi
                ;;
        esac
    done

    if [[ "${hasLocalPrefs}" == "true" ]]; then
        loadDynamicLocalizedPreferenceOverridesFromPlist "${localPreferencesPlist}.plist"
    fi

    if [[ "${hasManagedPrefs}" == "true" ]]; then
        loadDynamicLocalizedPreferenceOverridesFromPlist "${managedPreferencesPlist}.plist"
    fi

    resolveDateFormatDeadlineHumanReadable
    resolveDiskSpaceWarningThreshold

    return 0
}

# macOS can rewrite the managed plist at login; reload once rather than silently mix managed values and defaults
function loadPreferenceOverrides() {
    local managedPlist="${managedPreferencesPlist}.plist"
    local localPlist="${localPreferencesPlist}.plist"
    local managedFingerprintBefore=""
    local localFingerprintBefore=""
    local managedFingerprintAfter=""
    local localFingerprintAfter=""
    local preferencesFound="true"
    local waitDeadline=0

    resetPreferenceLoadState
    managedFingerprintBefore="$(preferencePlistFingerprint "${managedPlist}")"
    localFingerprintBefore="$(preferencePlistFingerprint "${localPlist}")"

    loadPreferenceOverridesOnce || preferencesFound="false"

    managedFingerprintAfter="$(preferencePlistFingerprint "${managedPlist}")"
    localFingerprintAfter="$(preferencePlistFingerprint "${localPlist}")"

    if [[ "${preferencePlistReadDisturbed}" == "true" || "${managedFingerprintBefore}" != "${managedFingerprintAfter}" || "${localFingerprintBefore}" != "${localFingerprintAfter}" ]]; then
        warning "Preference plist changed or became unreadable during load; waiting up to 10 seconds and reloading once."

        waitDeadline=$(( SECONDS + 10 ))
        if [[ -n "${managedFingerprintBefore}" || -n "${managedFingerprintAfter}" ]]; then
            waitForPreferencePlistStable "${managedPlist}" "${waitDeadline}"
        fi
        if [[ -n "${localFingerprintBefore}" || -n "${localFingerprintAfter}" ]]; then
            waitForPreferencePlistStable "${localPlist}" "${waitDeadline}"
        fi

        resetPreferenceLoadState
        loadDefaultPreferences
        preferencesFound="true"
        loadPreferenceOverridesOnce || preferencesFound="false"

        if [[ "${preferencePlistReadDisturbed}" == "true" ]]; then
            warning "Preference plist still unreadable during reload; affected keys use local preferences or script-defined defaults."
        elif [[ -n "${managedFingerprintBefore}" && ! -f "${managedPlist}" ]]; then
            warning "Managed preferences '${managedPlist}' missing after reload; using local preferences and script-defined defaults."
        fi
    fi

    if [[ "${preferencesFound}" == "true" ]]; then
        preFlight "Preferences loaded"
    fi
}

function resolveDateFormatDeadlineHumanReadable() {
    local requestedLanguageValue=""
    local requestedLanguageCode=""
    local baseLanguageCode=""
    local resolvedDialogLanguage=""
    local exactValue=""
    local baseValue=""
    local defaultFormat="+%a, %d-%b-%Y, %-l:%M %p"
    local resolvedDateFormatSource="built-in default"

    requestedLanguageValue="$(requestedDialogLanguageValue)"
    requestedLanguageCode="$(sanitizeLanguageCode "${requestedLanguageValue}")"
    if [[ -n "${requestedLanguageValue}" && -z "${requestedLanguageCode}" ]]; then
        warning "Requested language (${#requestedLanguageValue} characters) is not a recognized language code; ignoring localized deadline date formats."
    fi
    baseLanguageCode="$(baseLanguageCodeForCode "${requestedLanguageCode}")"
    resolvedDialogLanguage="$(normalizeDialogLanguageCode "${requestedLanguageCode}")"

    deadlineFormatLanguageCode="${resolvedDialogLanguage:-en}"
    if [[ "${preferenceExplicitlySet["dateFormatDeadlineHumanReadable"]}" == "true" ]]; then
        resolvedDateFormatSource="global preference"
    fi

    if [[ -n "${requestedLanguageCode}" ]] && (( ${+dateFormatDeadlineHumanReadableLocalized[${requestedLanguageCode}]} )); then
        exactValue="$(trimSurroundingWhitespace "${dateFormatDeadlineHumanReadableLocalized[${requestedLanguageCode}]}")"
        if [[ -n "${exactValue}" ]]; then
            dateFormatDeadlineHumanReadable="${exactValue}"
            deadlineFormatLanguageCode="${requestedLanguageCode}"
            resolvedDateFormatSource="exact locale preference (${requestedLanguageCode})"
        fi
    fi

    if [[ "${deadlineFormatLanguageCode}" == "${resolvedDialogLanguage:-en}" && -n "${baseLanguageCode}" && "${baseLanguageCode}" != "${requestedLanguageCode}" ]]; then
        if (( ${+dateFormatDeadlineHumanReadableLocalized[${baseLanguageCode}]} )); then
            baseValue="$(trimSurroundingWhitespace "${dateFormatDeadlineHumanReadableLocalized[${baseLanguageCode}]}")"
            if [[ -n "${baseValue}" ]]; then
                dateFormatDeadlineHumanReadable="${baseValue}"
                deadlineFormatLanguageCode="${baseLanguageCode}"
                resolvedDateFormatSource="base language preference (${baseLanguageCode})"
            fi
        fi
    fi

    dateFormatDeadlineHumanReadable="$(trimSurroundingWhitespace "${dateFormatDeadlineHumanReadable}")"
    [[ -z "${dateFormatDeadlineHumanReadable}" ]] && dateFormatDeadlineHumanReadable="${defaultFormat}"
    [[ "${dateFormatDeadlineHumanReadable}" != +* ]] && dateFormatDeadlineHumanReadable="+${dateFormatDeadlineHumanReadable}"

    relativeDeadlineTimeFormatHumanReadable="$(deriveRelativeDeadlineTimeFormat "${dateFormatDeadlineHumanReadable}")"
    notice "Resolved deadline date format using ${resolvedDateFormatSource}: requested language '${requestedLanguageCode:-auto}', dialog language '${resolvedDialogLanguage:-en}', format language '${deadlineFormatLanguageCode}', absolute format '${dateFormatDeadlineHumanReadable}', relative time format '${relativeDeadlineTimeFormatHumanReadable}'"
}

function validatePreferenceLoad() {
    # Verify critical preferences loaded correctly
    local criticalVars=("scriptLog" "daysBeforeDeadlineDisplayReminder" "supportTeamName")
    local defaultDailyReminderTimes="${preferenceConfiguration[dailyReminderTimes]#*|}"
    local defaultMinuteThresholdSchedule="${preferenceConfiguration[minutesBeforeDeadlineReminderSchedule]#*|}"
    local defaultAggressiveModePastDeadlineHours="${preferenceConfiguration[aggressiveModePastDeadlineHours]#*|}"
    local defaultAggressiveModeFrequencyMinutes="${preferenceConfiguration[aggressiveModeFrequencyMinutes]#*|}"
    local defaultPastDeadlineForceTimerSeconds="${preferenceConfiguration[pastDeadlineForceTimerSeconds]#*|}"
    local defaultPastDeadlineForceRedisplayDelaySeconds="${preferenceConfiguration[pastDeadlineForceRedisplayDelaySeconds]#*|}"
    local defaultMinimumBatteryPercentage="${preferenceConfiguration[minimumBatteryPercentage]#*|}"
    for var in "${criticalVars[@]}"; do
        if [[ -z "${(P)var}" ]]; then
            warning "Critical preference '${var}' is empty; using default"
        fi
    done

    local originalPastDeadlineRestartBehavior="${pastDeadlineRestartBehavior}"
    local normalizedPastDeadlineRestartBehavior="${originalPastDeadlineRestartBehavior//[[:space:]]/}"
    pastDeadlineRestartBehavior=$(normalizePastDeadlineRestartBehaviorValue "${originalPastDeadlineRestartBehavior}")

    case "${normalizedPastDeadlineRestartBehavior:l}" in
        off|prompt|force)
            ;;
        *)
            warning "Invalid pastDeadlineRestartBehavior value '${originalPastDeadlineRestartBehavior}'; defaulting to '${pastDeadlineRestartBehavior}'. Valid values: Off, Prompt, Force."
            ;;
    esac

    normalizeDailyReminderTimes "${dailyReminderTimes}" "YES" || {
        warning "DailyReminderTimes value '${dailyReminderTimes}' is invalid; defaulting to '${defaultDailyReminderTimes}'."
        normalizeDailyReminderTimes "${defaultDailyReminderTimes}"
    }

    dailyReminderTimes="${normalizedDailyReminderTimesCSV}"
    parseDailyReminderTimes "${dailyReminderTimes}" >/dev/null 2>&1
    preFlight "Resolved DailyReminderTimes: ${dailyReminderTimesResolvedCSV}"

    normalizeMinuteThresholdSchedule "${minutesBeforeDeadlineReminderSchedule}" "YES" || {
        warning "MinutesBeforeDeadlineReminderSchedule value '${minutesBeforeDeadlineReminderSchedule}' is invalid; defaulting to '${defaultMinuteThresholdSchedule}'."
        normalizeMinuteThresholdSchedule "${defaultMinuteThresholdSchedule}"
    }

    minutesBeforeDeadlineReminderSchedule="${normalizedMinuteThresholdScheduleCSV}"
    parseMinuteThresholdSchedule "${minutesBeforeDeadlineReminderSchedule}" >/dev/null 2>&1
    if [[ -n "${minutesBeforeDeadlineReminderScheduleResolvedCSV}" ]]; then
        preFlight "Resolved MinutesBeforeDeadlineReminderSchedule: ${minutesBeforeDeadlineReminderScheduleResolvedCSV}"
    else
        preFlight "MinutesBeforeDeadlineReminderSchedule is empty; pre-deadline threshold reminders disabled."
    fi

    if [[ ! "${aggressiveModePastDeadlineHours}" =~ ^[0-9]+$ ]] || (( aggressiveModePastDeadlineHours < 0 || aggressiveModePastDeadlineHours > 999 )); then
        warning "AggressiveModePastDeadlineHours value '${aggressiveModePastDeadlineHours}' is invalid; defaulting to '${defaultAggressiveModePastDeadlineHours}'."
        aggressiveModePastDeadlineHours="${defaultAggressiveModePastDeadlineHours}"
    fi

    if [[ ! "${aggressiveModeFrequencyMinutes}" =~ ^[0-9]+$ ]] || (( aggressiveModeFrequencyMinutes < 1 || aggressiveModeFrequencyMinutes > 999 )); then
        warning "AggressiveModeFrequencyMinutes value '${aggressiveModeFrequencyMinutes}' is invalid; defaulting to '${defaultAggressiveModeFrequencyMinutes}'."
        aggressiveModeFrequencyMinutes="${defaultAggressiveModeFrequencyMinutes}"
    fi

    if [[ ! "${pastDeadlineForceTimerSeconds}" =~ ^[0-9]+$ ]] || (( pastDeadlineForceTimerSeconds < 1 || pastDeadlineForceTimerSeconds > 999 )); then
        warning "PastDeadlineForceTimerSeconds value '${pastDeadlineForceTimerSeconds}' is invalid; defaulting to '${defaultPastDeadlineForceTimerSeconds}'."
        pastDeadlineForceTimerSeconds="${defaultPastDeadlineForceTimerSeconds}"
    fi

    if [[ ! "${pastDeadlineForceRedisplayDelaySeconds}" =~ ^[0-9]+$ ]] || (( pastDeadlineForceRedisplayDelaySeconds < 1 || pastDeadlineForceRedisplayDelaySeconds > 999 )); then
        warning "PastDeadlineForceRedisplayDelaySeconds value '${pastDeadlineForceRedisplayDelaySeconds}' is invalid; defaulting to '${defaultPastDeadlineForceRedisplayDelaySeconds}'."
        pastDeadlineForceRedisplayDelaySeconds="${defaultPastDeadlineForceRedisplayDelaySeconds}"
    fi

    if [[ ! "${minimumBatteryPercentage}" =~ ^[0-9]+$ ]] || (( minimumBatteryPercentage < 0 || minimumBatteryPercentage > 100 )); then
        warning "MinimumBatteryPercentage value '${minimumBatteryPercentage}' is invalid; defaulting to '${defaultMinimumBatteryPercentage}'. Valid range: 0-100 (0 disables the low-battery warning)."
        minimumBatteryPercentage="${defaultMinimumBatteryPercentage}"
    fi
}

function buildPlaceholderMap() {
    local preDeadlineThresholdEmphasisOpen=""
    local preDeadlineThresholdEmphasisClose=""

    if [[ "${dialogSupportsMarkdownColor}" == "YES" ]]; then
        preDeadlineThresholdEmphasisOpen=":red["
        preDeadlineThresholdEmphasisClose="]"
    fi

    declare -gA PLACEHOLDER_MAP=(
        [weekday]="$(localizedWeekdayName "${dialogLanguage}")"
        [userfirstname]="${loggedInUserFirstname}"
        [loggedInUserFirstname]="${loggedInUserFirstname}"
        [ddmVersionString]="${ddmVersionString}"
        [ddmEnforcedInstallDateHumanReadable]="${ddmEnforcedInstallDateHumanReadable}"
        [ddmEnforcedInstallDateRelativeHumanReadable]="${ddmEnforcedInstallDateRelativeHumanReadable}"
        [installedmacOSVersion]="${installedmacOSVersion}"
        [ddmVersionStringDeadlineHumanReadable]="${ddmVersionStringDeadlineHumanReadable}"
        [ddmVersionStringDaysRemaining]="${ddmVersionStringDaysRemaining}"
        [infoboxDeadlineDisplay]="${infoboxDeadlineDisplay}"
        [infoboxDaysRemainingDisplay]="${infoboxDaysRemainingDisplay}"
        [infoboxLastRestartDisplay]="${infoboxLastRestartDisplay}"
        [titleMessageUpdateOrUpgrade]="${titleMessageUpdateOrUpgrade}"
        [titleMessageUpdateOrUpgradeLower]="${titleMessageUpdateOrUpgrade:l}"
        [uptimeHumanReadable]="${uptimeHumanReadable}"
        [excessiveUptimeWarningMessage]="${excessiveUptimeWarningMessage}"
        [updateReadyMessage]="${updateReadyMessage}"
        [diskSpaceHumanReadable]="${diskSpaceHumanReadable}"
        [diskSpaceWarningMessage]="${diskSpaceWarningMessage}"
        [batteryPercentage]="${batteryPercentage}"
        [batteryWarningMessage]="${batteryWarningMessage}"
        [softwareUpdateButtonText]="${softwareUpdateButtonText}"
        [infoboxLabelCurrent]="${infoboxLabelCurrent}"
        [infoboxLabelRequired]="${infoboxLabelRequired}"
        [infoboxLabelDeadline]="${infoboxLabelDeadline}"
        [infoboxLabelDaysRemaining]="${infoboxLabelDaysRemaining}"
        [infoboxLabelLastRestart]="${infoboxLabelLastRestart}"
        [infoboxLabelFreeDiskSpace]="${infoboxLabelFreeDiskSpace}"
        [deadlineEnforcementMessage]="${deadlineEnforcementMessage}"
        [button1text]="${button1text}"
        [button2text]="${button2text}"
        [supportTeamName]="${supportTeamName}"
        [supportTeamPhone]="${supportTeamPhone}"
        [supportTeamEmail]="${supportTeamEmail}"
        [supportTeamWebsite]="${supportTeamWebsite}"
        [supportKBURL]="${supportKBURL}"
        [supportKB]="${supportKB}"
        [supportAssistanceMessage]="${supportAssistanceMessage}"
        [infobuttonaction]="${infobuttonaction}"
        [dialogVersion]="${dialogVersion}"
        [scriptVersion]="${scriptVersion}"
        [minutesBeforeDeadline]="${preDeadlineThresholdMinutesRemaining:-${preDeadlineThresholdMinutes}}"
        [preDeadlineThresholdEmphasisOpen]="${preDeadlineThresholdEmphasisOpen}"
        [preDeadlineThresholdEmphasisClose]="${preDeadlineThresholdEmphasisClose}"
        [aggressiveModeHoursPastDeadline]="${aggressiveModeHoursPastDeadline}"
        [aggressiveModeFrequencyMinutes]="${aggressiveModeFrequencyMinutes}"
    )
}

function replacePlaceholders() {
    local targetVariable="${1}"
    local value="${(P)targetVariable}"
    local lowercaseUpdateOrUpgrade="${titleMessageUpdateOrUpgrade:l}"

    # Localization strings should use explicit placeholder names instead of modifiers.
    # Use {titleMessageUpdateOrUpgrade} for the default/title-case form and
    # {titleMessageUpdateOrUpgradeLower} when sentence grammar needs lowercase.
    # Keep legacy {titleMessageUpdateOrUpgrade:l} forms working for older configs.
    # Keep multiple passes so placeholders embedded in other localized strings still resolve.
    local maxPasses=5
    local pass=0
    local previousValue

    while (( pass < maxPasses )); do
        previousValue="${value}"
        value=${value//\$\{titleMessageUpdateOrUpgrade:l\}/${lowercaseUpdateOrUpgrade}}
        value=${value//\{titleMessageUpdateOrUpgrade:l\}/${lowercaseUpdateOrUpgrade}}

        for placeholder replaceValue in "${(@kv)PLACEHOLDER_MAP}"; do
            value=${value//\{${placeholder}\}/${replaceValue}}
        done

        ((pass++))

        # Stop if nothing changed in this pass
        [[ "${value}" == "${previousValue}" ]] && break
    done

    value="${value//a.m../a.m.}"
    value="${value//p.m../p.m.}"
    value="${value//A.M../A.M.}"
    value="${value//P.M../P.M.}"
    value="${value//AM../AM.}"
    value="${value//PM../PM.}"

    printf -v "${targetVariable}" '%s' "${value}"
}

function removeHelpMessageRowForPlaceholder() {
    local placeholderName="${1}"

    helpmessage="$(printf "%s" "${helpmessage}" | /usr/bin/perl -0pe '
        BEGIN { $placeholder = shift @ARGV }
        s#<br>- [^{}]*\{\Q$placeholder\E\}##g
    ' "${placeholderName}")"
}

function removeHelpMessageSupportIntro() {
    helpmessage="$(printf "%s" "${helpmessage}" | /usr/bin/perl -0pe '
        s#^.*?(?=<br><br>\*\*[^{}]*\*\*<br>- \*\*[^{}]*\*\*: \{(?:userfullname|username|computername|serialnumber|osversion|dialogVersion|scriptVersion)\})##s
        s#^(?:<br>)+##
    ')"
}

function applySupportFieldVisibility() {
    local allSupportRowsHidden="YES"

    if [[ "${hideSupportTeamPhone}" == "YES" ]]; then
        supportTeamPhone=""
        removeHelpMessageRowForPlaceholder "supportTeamPhone"
    else
        allSupportRowsHidden="NO"
    fi

    if [[ "${hideSupportTeamEmail}" == "YES" ]]; then
        supportTeamEmail=""
        removeHelpMessageRowForPlaceholder "supportTeamEmail"
    else
        allSupportRowsHidden="NO"
    fi

    if [[ "${hideSupportTeamWebsite}" == "YES" ]]; then
        supportTeamWebsite=""
        removeHelpMessageRowForPlaceholder "supportTeamWebsite"
    else
        allSupportRowsHidden="NO"
    fi

    if [[ "${hideSupportKB}" == "YES" ]]; then
        supportKB=""
        supportKBURL=""
        removeHelpMessageRowForPlaceholder "supportKBURL"
    else
        allSupportRowsHidden="NO"
    fi

    if [[ "${hideSupportAssistanceMessage}" == "YES" ]]; then
        supportAssistanceMessage=""
    fi

    if [[ "${allSupportRowsHidden}" == "YES" && "${helpmessage}" == *"{supportTeamName}"* ]]; then
        removeHelpMessageSupportIntro
    fi
}

function setHideSecondaryButtonState() {
    local secondsUntilDeadlineValue="${1}"
    local hideThresholdSecondsValue="${2}"

    if (( secondsUntilDeadlineValue > hideThresholdSecondsValue )); then
        hideSecondaryButton="NO"
        return
    fi

    case "${disableButton2InsteadOfHide}" in
        "YES")
            hideSecondaryButton="DISABLED"
            ;;
        *)
            hideSecondaryButton="YES"
            ;;
    esac
}

function applyHideRules() {
    # Hide info button explicitly
    case "${infobuttontext}" in
        "hide")
            infobuttontext=""
            ;;
    esac

    # Hide help image (QR) if requested
    case "${helpimage}" in
        "hide")
            helpimage=""
            ;;
    esac

    # Handle secondary button based on computed deadline window flag
    # hideSecondaryButton can be: "NO" (show), "YES" (hide), or "DISABLED" (greyed out)
    case "${hideSecondaryButton}" in
        "YES")
            button2text=""
            ;;
    esac
    # Note: DISABLED state is handled in displayReminderDialog() via --button2disabled flag
}

function normalizeDialogLanguageCode() {
    local languageCode=""
    local sentinelKey=""

    languageCode="$(sanitizeLanguageCode "${1}")"
    languageCode="${languageCode%%-*}"
    languageCode="${languageCode%%_*}"

    [[ -z "${languageCode}" || "${languageCode}" == "en" ]] && echo "en" && return

    sentinelKey="TitleLocalized_${languageCode}"
    if [[ -f "${managedPreferencesPlist}.plist" ]]; then
        if /usr/libexec/PlistBuddy -c "Print :${sentinelKey}" "${managedPreferencesPlist}.plist" >/dev/null 2>&1; then
            echo "${languageCode}"
            return
        fi
    fi

    if [[ -f "${localPreferencesPlist}.plist" ]]; then
        if /usr/libexec/PlistBuddy -c "Print :${sentinelKey}" "${localPreferencesPlist}.plist" >/dev/null 2>&1; then
            echo "${languageCode}"
            return
        fi
    fi

    echo "en"
}

function detectLoggedInUserLanguageCode() {
    local globalPreferencesPath="${loggedInUserHomeDirectory}/Library/Preferences/.GlobalPreferences.plist"
    local detectedLanguage=""

    if [[ -z "${loggedInUserHomeDirectory}" ]]; then
        globalPreferencesPath="/Users/${loggedInUser}/Library/Preferences/.GlobalPreferences.plist"
    fi

    if [[ -r "${globalPreferencesPath}" ]]; then
        detectedLanguage=$(/usr/libexec/PlistBuddy -c "Print :AppleLanguages:0" "${globalPreferencesPath}" 2>/dev/null)
    fi

    echo "${detectedLanguage}"
}

function languageSuffixForCode() {
    local code=""
    local firstSegment=""
    local segmentIndex=0
    local -a codeSegments=()

    code="$(sanitizeLanguageCode "${1}")"
    [[ -z "${code}" ]] && echo "" && return

    IFS='_' read -r -A codeSegments <<< "${code}"
    firstSegment="${codeSegments[1]:l}"
    code="${(C)firstSegment}"

    if (( ${#codeSegments[@]} > 1 )); then
        for (( segmentIndex=2; segmentIndex<=${#codeSegments[@]}; segmentIndex++ )); do
            code="${code}_${codeSegments[segmentIndex]:u}"
        done
    fi

    echo "${code}"
}

function localizedWeekdayName() {
    local languageCode="${1}"
    local localeForWeekday=""
    local localizedWeekday=""

    localeForWeekday="$(localeForDialogLanguageCode "${languageCode}")"
    if [[ -n "${localeForWeekday}" ]]; then
        localizedWeekday=$(LC_TIME="${localeForWeekday}" date "+%A" 2>/dev/null)
    fi

    if [[ -z "${localizedWeekday}" ]]; then
        localizedWeekday=$(date "+%A")
    fi

    echo "${localizedWeekday}"
}

function localizedDurationSeparator() {
    case "${dialogLanguage}" in
        ja) echo "、" ;;
        *)  echo ", " ;;
    esac
}

function localizedDurationComponent() {
    local quantity="${1}"
    local unit="${2}"
    local localizedComponent=""

    case "${dialogLanguage}" in
        de)
            case "${unit}" in
                day)    localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "Tag" || echo "Tage")" ;;
                hour)   localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "Stunde" || echo "Stunden")" ;;
                minute) localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "Minute" || echo "Minuten")" ;;
            esac
            ;;
        es)
            case "${unit}" in
                day)    localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "día" || echo "días")" ;;
                hour)   localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "hora" || echo "horas")" ;;
                minute) localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "minuto" || echo "minutos")" ;;
            esac
            ;;
        fr)
            case "${unit}" in
                day)    localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "jour" || echo "jours")" ;;
                hour)   localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "heure" || echo "heures")" ;;
                minute) localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "minute" || echo "minutes")" ;;
            esac
            ;;
        it)
            case "${unit}" in
                day)    localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "giorno" || echo "giorni")" ;;
                hour)   localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "ora" || echo "ore")" ;;
                minute) localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "minuto" || echo "minuti")" ;;
            esac
            ;;
        ja)
            case "${unit}" in
                day)    localizedComponent="${quantity}日" ;;
                hour)   localizedComponent="${quantity}時間" ;;
                minute) localizedComponent="${quantity}分" ;;
            esac
            ;;
        nl)
            case "${unit}" in
                day)    localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "dag" || echo "dagen")" ;;
                hour)   localizedComponent="${quantity} uur" ;;
                minute) localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "minuut" || echo "minuten")" ;;
            esac
            ;;
        pt)
            case "${unit}" in
                day)    localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "dia" || echo "dias")" ;;
                hour)   localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "hora" || echo "horas")" ;;
                minute) localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "minuto" || echo "minutos")" ;;
            esac
            ;;
        en|*)
            case "${unit}" in
                day)    localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "day" || echo "days")" ;;
                hour)   localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "hour" || echo "hours")" ;;
                minute) localizedComponent="${quantity} $([[ "${quantity}" -eq 1 ]] && echo "minute" || echo "minutes")" ;;
            esac
            ;;
    esac

    echo "${localizedComponent}"
}

function localizedLessThanOneMinute() {
    case "${dialogLanguage}" in
        de) echo "weniger als 1 Minute" ;;
        es) echo "menos de 1 minuto" ;;
        fr) echo "moins d'une minute" ;;
        it) echo "meno di 1 minuto" ;;
        ja) echo "1分未満" ;;
        nl) echo "minder dan 1 minuut" ;;
        pt) echo "menos de 1 minuto" ;;
        en|*) echo "less than 1 minute" ;;
    esac
}

function localizedDiskAvailabilitySuffix() {
    local percentage="${1}"

    case "${dialogLanguage}" in
        de) echo "(${percentage}% verfügbar)" ;;
        es) echo "(${percentage}% disponible)" ;;
        fr) echo "(${percentage}% disponibles)" ;;
        it) echo "(${percentage}% disponibile)" ;;
        ja) echo "(${percentage}% 利用可能)" ;;
        nl) echo "(${percentage}% beschikbaar)" ;;
        pt) echo "(${percentage}% disponível)" ;;
        en|*) echo "(${percentage}% available)" ;;
    esac
}

function refreshLocalizedRuntimeFacts() {
    local separator=""
    local component=""
    local -a durationComponents=()

    if [[ "${upTimeDays:-0}" =~ ^[0-9]+$ ]] && (( upTimeDays > 0 )); then
        durationComponents+=( "$(localizedDurationComponent "${upTimeDays}" day)" )
    fi

    if [[ "${upTimeHoursRemainder:-0}" =~ ^[0-9]+$ ]] && (( upTimeHoursRemainder > 0 )); then
        durationComponents+=( "$(localizedDurationComponent "${upTimeHoursRemainder}" hour)" )
    fi

    if [[ "${upTimeMinutesRemainder:-0}" =~ ^[0-9]+$ ]] && (( upTimeMinutesRemainder > 0 )); then
        durationComponents+=( "$(localizedDurationComponent "${upTimeMinutesRemainder}" minute)" )
    fi

    if (( ${#durationComponents[@]} > 0 )); then
        separator="$(localizedDurationSeparator)"
        uptimeHumanReadable=""

        for component in "${durationComponents[@]}"; do
            if [[ -n "${uptimeHumanReadable}" ]]; then
                uptimeHumanReadable="${uptimeHumanReadable}${separator}"
            fi

            uptimeHumanReadable="${uptimeHumanReadable}${component}"
        done
    else
        uptimeHumanReadable="$(localizedLessThanOneMinute)"
    fi

    if [[ -n "${freeSpace:-}" && -n "${freePercentage:-}" && "${freePercentage}" != "Unknown" ]]; then
        diskSpaceHumanReadable="${freeSpace} $(localizedDiskAvailabilitySuffix "${freePercentage}")"
    else
        diskSpaceHumanReadable="${freeSpace:-Unknown}"
    fi
}

# First decision logs during pre-flight; later calls log only when the decision changes
function logDialogLanguageDecision() {
    local message="${1}"

    [[ "${message}" == "${loggedDialogLanguageDecision}" ]] && return
    if [[ -z "${loggedDialogLanguageDecision}" ]]; then
        preFlight "${message}"
    else
        notice "${message}"
    fi
    loggedDialogLanguageDecision="${message}"
}

function resolveDialogLanguage() {
    local normalizedOverride=""
    local detectedLanguage=""

    if [[ -n "${languageOverride}" && "${languageOverride:l}" != "auto" ]]; then
        if [[ -z "$(sanitizeLanguageCode "${languageOverride}")" ]]; then
            dialogLanguage="en"
            warning "LanguageOverride is not a recognized language code; using '${dialogLanguage}'"
            return
        fi
        normalizedOverride="$(normalizeDialogLanguageCode "${languageOverride}")"
        dialogLanguage="${normalizedOverride}"
        logDialogLanguageDecision "LanguageOverride is '${languageOverride}'; using '${dialogLanguage}'"
        return
    fi

    detectedLanguage="$(detectLoggedInUserLanguageCode)"
    if [[ -z "${detectedLanguage}" ]]; then
        dialogLanguage="en"
        logDialogLanguageDecision "Could not detect logged-in user language; defaulting to '${dialogLanguage}'"
        return
    fi

    if [[ -z "$(sanitizeLanguageCode "${detectedLanguage}")" ]]; then
        dialogLanguage="en"
        warning "Logged-in user language (${#detectedLanguage} characters) is not a recognized language code; defaulting to '${dialogLanguage}'"
        return
    fi

    dialogLanguage="$(normalizeDialogLanguageCode "${detectedLanguage}")"
    logDialogLanguageDecision "Detected logged-in user language '${detectedLanguage}'; using '${dialogLanguage}'"
}

function initializeLocalizedRuntimeFields() {
    local runtimeField
    local runtimeFields=("relativeDeadlineToday" "relativeDeadlineTomorrow")

    for runtimeField in "${runtimeFields[@]}"; do
        applyLocalizedFieldValue "${runtimeField}" "${dialogLanguage}"
    done
}

function applyLocalizedFieldValue() {
    local baseVariable="${1}"
    local languageCode="${2}"
    local variableNameRegex='^[A-Za-z][A-Za-z0-9_]*$'
    local localizedSuffix
    localizedSuffix="$(languageSuffixForCode "${languageCode}")"
    [[ -z "${localizedSuffix}" ]] && return 0
    local localizedVariable="${baseVariable}Localized${localizedSuffix}"
    [[ "${localizedVariable}" =~ ${variableNameRegex} ]] || return 0
    local localizedValue="${(P)localizedVariable}"
    local baseValue="${(P)baseVariable}"

    # Base values remain shared fallback text; matching localized overrides should
    # still win when present. Preserve the special InfoButtonText=hide sentinel.
    if [[ "${baseVariable}" == "infobuttontext" && "${preferenceExplicitlySet["${baseVariable}"]}" == "true" && "${baseValue}" == "hide" ]]; then
        return
    fi

    if [[ "${preferenceExplicitlySet["${localizedVariable}"]}" == "true" ]]; then
        printf -v "${baseVariable}" '%s' "${localizedValue}"
        return
    fi

    if [[ -n "${localizedValue}" ]]; then
        printf -v "${baseVariable}" '%s' "${localizedValue}"
    fi
}

function applyLocalizedDialogText() {
    local localizedField
    local localizedFields=("title" "button1text" "button2text" "infobuttontext"
                        "message" "helpmessage"
                        "excessiveUptimeWarningMessage" "diskSpaceWarningMessage" "batteryWarningMessage"
                        "stagedUpdateMessage" "partiallyStagedUpdateMessage" "pendingDownloadMessage"
                        "supportAssistanceMessage"
                        "updateWord" "upgradeWord"
                        "softwareUpdateButtonTextUpdate" "softwareUpdateButtonTextUpgrade" "restartNowButtonText"
                        "infoboxLabelCurrent" "infoboxLabelRequired" "infoboxLabelDeadline"
                        "infoboxLabelDaysRemaining" "infoboxLabelLastRestart" "infoboxLabelFreeDiskSpace"
                        "deadlineEnforcementMessageAbsolute" "deadlineEnforcementMessageRelative"
                        "preDeadlineThresholdTitle" "preDeadlineThresholdMessage"
                        "pastDeadlinePromptTitle" "pastDeadlinePromptMessage"
                        "pastDeadlineForceTitle" "pastDeadlineForceMessage"
                        "aggressiveModeTitle" "aggressiveModeMessage")

    resolveDialogLanguage

    for localizedField in "${localizedFields[@]}"; do
        applyLocalizedFieldValue "${localizedField}" "${dialogLanguage}"
    done
}

function applyLocalizedUpdateVocabulary() {
    local mode="${updateOrUpgradeMode:l}"
    [[ "${mode}" != "upgrade" ]] && mode="update"

    # Set canonical vocabulary here; explicit lowercase placeholders derive later.
    if [[ "${mode}" == "upgrade" ]]; then
        titleMessageUpdateOrUpgrade="${upgradeWord}"
        softwareUpdateButtonText="${softwareUpdateButtonTextUpgrade}"
    else
        titleMessageUpdateOrUpgrade="${updateWord}"
        softwareUpdateButtonText="${softwareUpdateButtonTextUpdate}"
    fi
}

function applyLocalizedInfoboxLabels() {
    return
}

function updateRequiredVariables() {
    # Check swiftDialog before creating the runtime directory or downloading icons
    dialogBinary="/Library/Application Support/Dialog/Dialog.app/Contents/MacOS/dialogcli"
    if [[ ! -x "${dialogBinary}" ]]; then
        fatal "No reminder shown: swiftDialog not found at '${dialogBinary}'. Next step: install swiftDialog (https://github.com/swiftDialog/swiftDialog/releases), or confirm downloads from GitHub are not blocked on this Mac."
    fi
    downloadBrandingAssets

    action="x-apple.systempreferences:com.apple.preferences.softwareupdate"
    applyLocalizedDialogText
    applyLocalizedUpdateVocabulary
    refreshLocalizedRuntimeFacts
    applyLocalizedInfoboxLabels
    
    computeDynamicWarnings
    computeUpdateStagingMessage
    computeDeadlineEnforcementMessage
    computeInfoboxHighlights
    applyPastDeadlineDialogOverrides
    applyAggressiveModeDialogOverrides
    applyPreDeadlineThresholdDialogOverrides

    applySupportFieldVisibility

    buildPlaceholderMap
    
    local textFields=("title" "button1text" "button2text" "infobuttontext"
                    "infobox" "helpmessage" "helpimage"
                    "excessiveUptimeWarningMessage" "diskSpaceWarningMessage" "batteryWarningMessage"
                    "message")
    
    for field in "${textFields[@]}"; do
        replacePlaceholders "${field}"
    done
    
    applyHideRules
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Current Logged-in User
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function currentLoggedInUser() {
    loggedInUser=$( echo "show State:/Users/ConsoleUser" | scutil | awk '/Name :/ { print $3 }' )
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Read Staged macOS Version from cryptex1 Metadata
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function readStagedMacOSVersion() {

    local basePath="${1}"
    local candidatePath=""
    local stagedVersion=""
    local stagedBuild=""
    local cryptexBasePath=""
    local -a candidatePlists=()

    stagedProposedVersion=""
    stagedProposedBuild=""

    if [[ -z "${basePath}" ]]; then
        return 1
    fi

    cryptexBasePath="${basePath}"
    if [[ "${cryptexBasePath:t}" != "cryptex1" ]]; then
        cryptexBasePath="${basePath}/cryptex1"
    fi

    candidatePlists+=("${cryptexBasePath}/proposed/SystemVersion.plist")
    candidatePlists+=("${cryptexBasePath}/proposed/BuildManifest.plist")

    for candidatePath in "${candidatePlists[@]}"; do
        if [[ ! -f "${candidatePath}" ]]; then
            continue
        fi

        stagedVersion=$( /usr/libexec/PlistBuddy -c "Print :ProductVersion" "${candidatePath}" 2>/dev/null )
        stagedBuild=$( /usr/libexec/PlistBuddy -c "Print :ProductBuildVersion" "${candidatePath}" 2>/dev/null )

        # Some staged plists can fail PlistBuddy parsing; fall back to plutil output parsing.
        if [[ -z "${stagedVersion}" ]]; then
            local plistDump=""
            plistDump=$( /usr/bin/plutil -p "${candidatePath}" 2>/dev/null )

            if [[ -n "${plistDump}" ]]; then
                stagedVersion=$( echo "${plistDump}" | awk -F'=> ' '/"ProductVersion"/ { gsub(/[",]/, "", $2); gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit }' )
                stagedBuild=$( echo "${plistDump}" | awk -F'=> ' '/"ProductBuildVersion"/ { gsub(/[",]/, "", $2); gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit }' )
            fi
        fi

        if isValidDDMVersionString "${stagedVersion}"; then
            stagedProposedVersion="${stagedVersion}"
            stagedProposedBuild="${stagedBuild}"
            notice "Detected staged proposed macOS version ${stagedProposedVersion}${stagedProposedBuild:+ (${stagedProposedBuild})} from ${candidatePath}."
            return 0
        fi
    done

    return 1

}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Detect Staged macOS Updates
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function detectStagedUpdate() {

    local stagedUpdateSize="0"
    local stagedUpdateLocation="Not detected"
    local stagedUpdateStatus="Pending download"
    
    # Check for APFS snapshots indicating staged updates
    local updateSnapshots=$(tmutil listlocalsnapshots / 2>/dev/null | grep -c "com.apple.os.update")
    
    if [[ "${updateSnapshots}" -gt 0 ]]; then
        info "Found ${updateSnapshots} update snapshot(s)"
        stagedUpdateStatus="Partially staged"
    fi
    
    # Identify Preboot UUID directory
    local systemVolumeUUID
    systemVolumeUUID=$(
        ls -1 /System/Volumes/Preboot 2>/dev/null \
        | grep -E '^[A-F0-9]{8}-[A-F0-9]{4}-[A-F0-9]{4}-[A-F0-9]{4}-[A-F0-9]{12}$' \
        | head -1
    )

    if [[ -z "${systemVolumeUUID}" ]]; then
        info "No Preboot UUID directory found; staging cannot be evaluated."
        updateStagingStatus="Pending download"
        return
    fi

    local prebootPath="/System/Volumes/Preboot/${systemVolumeUUID}"
    info "Using Preboot UUID directory: ${prebootPath}"

    # Diagnostic Logging (Preboot visibility)
    info "Analyzing Preboot path: ${prebootPath}"

    if [[ ! -d "${prebootPath}" ]]; then
        info "Preboot path does not exist or is not a directory."
    else
        info "Listing contents of Preboot UUID directory:"
        ls -l "${prebootPath}" 2>/dev/null | sed 's/^/    /' || info "Unable to list Preboot contents"

        # Check for expected staging directories
        if [[ ! -d "${prebootPath}/cryptex1" ]]; then
            info "No 'cryptex1' directory present (normal until staging begins)"
        fi
        if [[ ! -d "${prebootPath}/restore-staged" ]]; then
            info "No 'restore-staged' directory present (normal until later staging phase)"
        fi
    fi

    # Check cryptex1 for staged update content
    if [[ -d "${prebootPath}/cryptex1" ]]; then
        local cryptexSize=$(du -sk "${prebootPath}/cryptex1" 2>/dev/null | awk '{print $1}')
        
        # Typical cryptex1 is < 1GB; if > 1GB, staging is very likely underway
        if [[ -n "${cryptexSize}" ]] && [[ ${cryptexSize} -gt 1048576 ]]; then
            stagedUpdateSize=$(echo "scale=2; ${cryptexSize} / 1048576" | bc)
            stagedUpdateLocation="${prebootPath}/cryptex1"
            stagedUpdateStatus="Fully staged"
            info "Staged update detected: ${stagedUpdateSize} GB in cryptex1"
        fi
    fi
    
    # Check restore-staged directory (optional supplemental assets)
    if [[ -d "${prebootPath}/restore-staged" ]]; then
        local restoreSize=$(du -sk "${prebootPath}/restore-staged" 2>/dev/null | awk '{print $1}')
        if [[ -n "${restoreSize}" ]] && [[ ${restoreSize} -gt 102400 ]]; then
            local restoreSizeGB=$(echo "scale=2; ${restoreSize} / 1048576" | bc)
            info "Additional staged content: ${restoreSizeGB} GB in restore-staged"
        fi
    fi
    
    # Check total Preboot volume usage
    local totalPrebootSize=$(du -sk "${prebootPath}" 2>/dev/null | awk '{print $1}')
    if [[ -n "${totalPrebootSize}" ]]; then
        local prebootGB=$(echo "scale=2; ${totalPrebootSize} / 1048576" | bc)
        
        # Typical Preboot is 1–3 GB; if > 8 GB, major update assets are staged
        if [[ $(echo "${prebootGB} > 8" | bc) -eq 1 ]]; then
            if [[ "${stagedUpdateStatus}" != "Fully staged" ]]; then
                stagedUpdateSize="${prebootGB}"
                stagedUpdateLocation="${prebootPath}"
                stagedUpdateStatus="Fully staged"
                info "Large Preboot volume detected: ${prebootGB} GB total (threshold 8 GB)"
            fi
        fi
    fi
    
    # Attempt to surface staged target version/build metadata when update assets are present.
    if [[ "${stagedUpdateStatus}" == "Partially staged" || "${stagedUpdateStatus}" == "Fully staged" ]]; then
        local stagedMetadataPath="${stagedUpdateLocation}"
        if [[ "${stagedMetadataPath}" == "Not detected" ]]; then
            stagedMetadataPath="${prebootPath}"
        fi
        if readStagedMacOSVersion "${stagedMetadataPath}"; then
            if isValidDDMVersionString "${ddmVersionString}"; then
                if is-at-least "${ddmVersionString}" "${stagedProposedVersion}" && is-at-least "${stagedProposedVersion}" "${ddmVersionString}"; then
                    notice "Staged proposed macOS version ${stagedProposedVersion} matches $(requirementLogLabel) version ${ddmVersionString}."
                else
                    warning "Staged proposed macOS version ${stagedProposedVersion} does not match $(requirementLogLabel) version ${ddmVersionString}; treating staged status as Pending download."
                    stagedUpdateStatus="Pending download"
                    stagedUpdateSize="0"
                    stagedUpdateLocation="Not detected"
                fi
            fi
        else
            info "No staged proposed macOS version metadata detected."

            # Missing proposed metadata means we cannot trust staged-state attribution.
            # Normalize to pending so reminder flow can proceed without a false quiet exit.
            notice "Staged proposed metadata unavailable; treating staged update status as Pending download."
            stagedUpdateStatus="Pending download"
            stagedUpdateSize="0"
            stagedUpdateLocation="Not detected"
        fi
    fi

    # Export variables for use in dialog
    updateStagedSize="${stagedUpdateSize}"
    updateStagedLocation="${stagedUpdateLocation}"
    updateStagingStatus="${stagedUpdateStatus}"
    
    notice "Update Staging Status: ${stagedUpdateStatus}"
    if [[ "${stagedUpdateStatus}" == "Fully staged" ]]; then
        notice "Update Size: ${stagedUpdateSize} GB"
        notice "Location: ${stagedUpdateLocation}"
    fi

}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Update Tonight Detection (i.e., user scheduled the required update for overnight installation)
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function resolveLocalMidnightEpochs() {
    local nowEpoch="${1:-$(date +%s)}"
    local todayDate=""

    updateTonightTodayMidnightEpoch=""
    updateTonightNextMidnightEpoch=""

    todayDate=$(date -r "${nowEpoch}" "+%Y-%m-%d" 2>/dev/null)
    [[ -n "${todayDate}" ]] || return 1

    # Resolve calendar midnights (not +86400) so DST transitions stay accurate
    updateTonightTodayMidnightEpoch=$(date -j -f "%Y-%m-%d %H:%M:%S" "${todayDate} 00:00:00" "+%s" 2>/dev/null)
    updateTonightNextMidnightEpoch=$(date -j -v+1d -f "%Y-%m-%d %H:%M:%S" "${todayDate} 00:00:00" "+%s" 2>/dev/null)

    [[ "${updateTonightTodayMidnightEpoch}" =~ ^[0-9]+$ && "${updateTonightNextMidnightEpoch}" =~ ^[0-9]+$ ]]
}

function detectUpdateTonightScheduled() {
    local nowEpoch="${1:-$(date +%s)}"
    local lowerBoundEpoch=""
    local queuedVersionPattern=""
    local logLine=""
    local lineEpoch=""
    local candidateEpoch=""
    local candidateArmed="NO"
    local candidateConfirmed="NO"
    local invalidatingLine=""
    local untrustedEvidenceLine=""
    local -a updateTonightLogLines=()

    updateTonightEvidenceEpoch=""
    updateTonightEvidenceLine=""
    updateTonightSettingsConfirmed="NO"

    isValidDDMVersionString "${ddmVersionString}" || return 1
    [[ -r "${installLogPath}" ]] || return 1
    resolveLocalMidnightEpochs "${nowEpoch}" || return 1

    # Only same-day evidence recorded since the most recent boot is current
    lowerBoundEpoch="${updateTonightTodayMidnightEpoch}"
    if [[ "${lastBootTime}" =~ ^[0-9]+$ ]] && (( lastBootTime > lowerBoundEpoch )); then
        lowerBoundEpoch="${lastBootTime}"
    fi

    queuedVersionPattern="macOS ${ddmVersionString//./\\.}[ )]"

    # Scan the full log (not the resolver lookback window); continuation lines lack timestamps and are skipped
    updateTonightLogLines=( ${(f)"$(grep -a -E 'SUOSUInstallTonightManager:|SUOSUScheduler:|Updated install tonight state' "${installLogPath}" 2>/dev/null)"} )

    for logLine in "${updateTonightLogLines[@]}"; do
        extractDDMLogTimestamp "${logLine}" || continue
        ddmLogTimestampToEpoch "${parsedDDMLogTimestamp}" || continue
        lineEpoch="${parsedDDMLogTimestampEpoch}"
        (( lineEpoch >= lowerBoundEpoch && lineEpoch <= nowEpoch )) || continue

        # Only softwareupdated may supply suppression evidence; invalidating lines from any sender still fail closed
        if [[ "${logLine}" == *"SUOSUInstallTonightManager: Queued"* || "${logLine}" == *"SUOSUScheduler: ARMED"* ]] && [[ ! "${logLine}" =~ ${ddmSoftwareUpdatedSenderRegex} ]]; then
            untrustedEvidenceLine="${logLine}"
            continue
        fi

        if [[ "${logLine}" == *"SUOSUInstallTonightManager: Queued"* && "${logLine}" =~ ${queuedVersionPattern} ]]; then
            candidateEpoch="${lineEpoch}"
            candidateArmed="NO"
            candidateConfirmed="NO"
            invalidatingLine=""
            updateTonightEvidenceLine="${logLine}"
        elif [[ "${logLine}" == *"SUOSUScheduler: ARMED"* && "${logLine}" == *"simulated=NO"* ]]; then
            if [[ -n "${candidateEpoch}" ]] && (( lineEpoch - candidateEpoch <= 120 )); then
                candidateArmed="YES"
            fi
        elif [[ "${logLine}" == *"Updated install tonight state (enabled = true"* ]]; then
            [[ -n "${candidateEpoch}" ]] && candidateConfirmed="YES"
        elif [[ "${logLine}" == *"SUOSUInstallTonightManager:"* || "${logLine}" == *"SUOSUScheduler:"* || "${logLine}" == *"Updated install tonight state"* ]]; then
            # Fail closed: superseded, disarmed, canceled, or unrecognized scheduling state
            if [[ -n "${candidateEpoch}" ]]; then
                invalidatingLine="${logLine}"
                candidateEpoch=""
                candidateArmed="NO"
                candidateConfirmed="NO"
                updateTonightEvidenceLine=""
            fi
        fi
    done

    if [[ -n "${untrustedEvidenceLine}" ]]; then
        notice "Ignored Update Tonight evidence not logged by softwareupdated: ${untrustedEvidenceLine}"
    fi

    if [[ -n "${invalidatingLine}" ]]; then
        notice "Update Tonight scheduling evidence for $(requirementLogLabel) version ${ddmVersionString} was superseded or canceled; not suppressing. Log entry: ${invalidatingLine}"
        return 1
    fi

    [[ -n "${candidateEpoch}" ]] || return 1

    if [[ "${candidateArmed}" != "YES" ]]; then
        notice "Update Tonight queue evidence for $(requirementLogLabel) version ${ddmVersionString} lacks confirmed scheduler arming; not suppressing."
        updateTonightEvidenceLine=""
        return 1
    fi

    updateTonightEvidenceEpoch="${candidateEpoch}"
    updateTonightSettingsConfirmed="${candidateConfirmed}"
    return 0
}

function evaluateUpdateTonightSuppression() {
    local deadlineReferenceEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"
    local suppressionUntilTimestamp=""
    local evidenceTimestamp=""

    [[ "${versionComparisonResult}" == "Update Required" ]] || return 1
    [[ -n "${updateTonightEvidenceEpoch}" && -n "${updateTonightNextMidnightEpoch}" ]] || return 1

    evidenceTimestamp=$(date -r "${updateTonightEvidenceEpoch}" "+%Y-%m-%d %H:%M:%S" 2>/dev/null)

    # DDM enforces at the deadline, before the overnight installation window
    if [[ ! "${deadlineReferenceEpoch}" =~ ^[0-9]+$ ]] || (( deadlineReferenceEpoch <= updateTonightNextMidnightEpoch )); then
        notice "Update Tonight scheduled for $(requirementLogLabel) version ${ddmVersionString} at ${evidenceTimestamp}, but the effective deadline precedes local midnight; not suppressing reminders."
        return 1
    fi

    suppressionUntilTimestamp="$(scheduleTimestampFromEpoch "${updateTonightNextMidnightEpoch}")"
    notice "Update Tonight scheduled for $(requirementLogLabel) version ${ddmVersionString} at ${evidenceTimestamp} (System Settings confirmation: ${updateTonightSettingsConfirmed}); suppressing normal reminders until local midnight (${suppressionUntilTimestamp})."
    info "Update Tonight evidence: ${updateTonightEvidenceLine}"

    if shouldManageDaemonScheduling; then
        writeReminderStateKey "UpdateTonightSuppressionUntil" "${suppressionUntilTimestamp}" || warning "Unable to record UpdateTonightSuppressionUntil in scheduler state."
    fi

    return 0
}

function clearUpdateTonightSuppressionState() {
    local clearReason="${1:-cleared}"
    local storedTimestamp=""

    shouldManageDaemonScheduling || return 0

    storedTimestamp="$(readReminderStateKey "UpdateTonightSuppressionUntil")"
    [[ -n "${storedTimestamp}" ]] || return 0

    notice "Update Tonight suppression (until ${storedTimestamp}) ${clearReason}; resuming normal reminder scheduling."
    deleteReminderStateKey "UpdateTonightSuppressionUntil"
}

function reconcileUpdateTonightSuppressionState() {
    local nowEpoch="$(date +%s)"
    local storedTimestamp=""
    local storedEpoch=""

    shouldManageDaemonScheduling || return 0

    storedTimestamp="$(readReminderStateKey "UpdateTonightSuppressionUntil")"
    [[ -n "${storedTimestamp}" ]] || return 0

    storedEpoch="$(epochFromScheduleTimestamp "${storedTimestamp}")"
    if [[ ! "${storedEpoch}" =~ ^[0-9]+$ ]]; then
        warning "Invalid UpdateTonightSuppressionUntil '${storedTimestamp}'; clearing."
        deleteReminderStateKey "UpdateTonightSuppressionUntil"
    elif (( nowEpoch >= storedEpoch )); then
        notice "Update Tonight suppression expired at ${storedTimestamp}; resuming normal reminder scheduling."
        deleteReminderStateKey "UpdateTonightSuppressionUntil"
    elif [[ "${versionComparisonResult}" != "Update Required" ]]; then
        clearUpdateTonightSuppressionState "cleared (${versionComparisonResult})"
    fi
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Installed OS vs. DDM-enforced OS Comparison
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function tailRecentInstallLogWindow() {
    if [[ ! -r "${installLogPath}" ]]; then
        ddmRecentInstallLogWindow=()
        return 1
    fi

    ddmRecentInstallLogWindow=( ${(f)"$(tail -n "${ddmResolverLookbackLines}" "${installLogPath}" 2>/dev/null)"} )

    if [[ ${#ddmRecentInstallLogWindow[@]} -eq 0 ]]; then
        return 1
    fi

    return 0
}

function loadDDMStatePersistenceSignatures() {
    local persistenceOutput=""
    local persistenceLine=""
    local trimmedLine=""
    local dictionaryDepth=0
    local targetOSVersion=""
    local targetLocalDateTime=""
    local declarationSignature=""

    ddmStatePersistenceStatus="unavailable"
    ddmStatePersistenceSignatures=()

    [[ -r "${ddmStatePersistencePlistPath}" ]] || return 1

    if ! /usr/libexec/PlistBuddy -c "Print :SUCorePersistedStatePolicyFields" "${ddmStatePersistencePlistPath}" >/dev/null 2>&1; then
        ddmStatePersistenceStatus="unrecognized"
        return 1
    fi

    ddmStatePersistenceStatus="available"

    # A missing Declarations dictionary means softwareupdated persists no active declarations
    persistenceOutput="$(/usr/libexec/PlistBuddy -c "Print :SUCorePersistedStatePolicyFields:Declarations" "${ddmStatePersistencePlistPath}" 2>/dev/null)" || return 0

    for persistenceLine in "${(@f)persistenceOutput}"; do
        trimmedLine="${persistenceLine#"${persistenceLine%%[![:space:]]*}"}"

        case "${trimmedLine}" in
            *"Dict {"|*"Array {")
                dictionaryDepth=$(( dictionaryDepth + 1 ))
                if (( dictionaryDepth == 2 )); then
                    targetOSVersion=""
                    targetLocalDateTime=""
                fi
                ;;
            "}")
                if (( dictionaryDepth == 2 )) && [[ -n "${targetOSVersion}" && -n "${targetLocalDateTime}" ]]; then
                    declarationSignature="${targetOSVersion}|${targetLocalDateTime//[^0-9]/}"
                    ddmStatePersistenceSignatures[${declarationSignature}]="1"
                fi
                dictionaryDepth=$(( dictionaryDepth - 1 ))
                ;;
            "TargetOSVersion = "*)
                (( dictionaryDepth == 2 )) && targetOSVersion="${trimmedLine#TargetOSVersion = }"
                ;;
            "TargetLocalDateTime = "*)
                (( dictionaryDepth == 2 )) && targetLocalDateTime="${trimmedLine#TargetLocalDateTime = }"
                ;;
        esac
    done

    return 0
}

function ddmDeclarationIsCorroborated() {
    local declarationVersion="${1}"
    local declarationEnforcedInstallDate="${2}"
    local declarationSignature="${declarationVersion}|${declarationEnforcedInstallDate//[^0-9]/}"

    # Only the root-owned softwareupdate state can corroborate user-appendable install.log text;
    # when it is unavailable, uncorroborated trust is intentional backward compatibility
    [[ "${ddmStatePersistenceStatus}" == "available" ]] || return 0
    (( ${+ddmStatePersistenceSignatures[${declarationSignature}]} ))
}

function extractDDMLogTimestamp() {
    local logLine="${1}"
    local dateToken="${logLine%% *}"
    local remainder="${logLine#* }"
    local timeToken=""

    parsedDDMLogTimestamp=""

    if [[ "${remainder}" == "${logLine}" ]]; then
        return 1
    fi

    timeToken="${remainder%% *}"
    parsedDDMLogTimestamp="${dateToken} ${timeToken}"

    if [[ ! "${parsedDDMLogTimestamp}" =~ ${ddmLogTimestampRegex} ]]; then
        parsedDDMLogTimestamp=""
        return 1
    fi

    return 0
}

function ddmDaysFromCivil() {
    local year="${1}"
    local month="${2}"
    local day="${3}"
    local monthAdjustment=9
    local era=0
    local yearOfEra=0
    local dayOfYear=0
    local dayOfEra=0

    if (( month <= 2 )); then
        (( year-- ))
    fi

    if (( month > 2 )); then
        monthAdjustment=-3
    fi

    if (( year >= 0 )); then
        (( era = year / 400 ))
    else
        (( era = (year - 399) / 400 ))
    fi

    (( yearOfEra = year - (era * 400) ))
    (( dayOfYear = ((153 * (month + monthAdjustment)) + 2) / 5 + day - 1 ))
    (( dayOfEra = (yearOfEra * 365) + (yearOfEra / 4) - (yearOfEra / 100) + dayOfYear ))

    ddmDaysFromCivilResult=$(( (era * 146097) + dayOfEra - 719468 ))
    return 0
}

function ddmLogTimestampToEpoch() {
    local rawTimestamp="${1}"
    local dateToken="${rawTimestamp%% *}"
    local timeAndOffset="${rawTimestamp#* }"
    local timeToken="${timeAndOffset[1,8]}"
    local offsetToken="${timeAndOffset[9,-1]}"
    local year=0
    local month=0
    local day=0
    local hour=0
    local minute=0
    local second=0
    local offsetSign=""
    local offsetHours=0
    local offsetMinutes=0
    local totalOffsetMinutes=0
    local days=0
    local parsedEpoch=""

    parsedDDMLogTimestampEpoch=""

    if [[ -n "${ddmTimestampEpochCache[${rawTimestamp}]:-}" ]]; then
        parsedDDMLogTimestampEpoch="${ddmTimestampEpochCache[${rawTimestamp}]}"
        return 0
    fi

    case "${offsetToken}" in
        [+-][0-9][0-9])
            offsetSign="${offsetToken[1,1]}"
            offsetHours=$(( 10#${offsetToken[2,3]} ))
            offsetMinutes=0
            ;;
        [+-][0-9][0-9]:[0-9][0-9])
            offsetSign="${offsetToken[1,1]}"
            offsetHours=$(( 10#${offsetToken[2,3]} ))
            offsetMinutes=$(( 10#${offsetToken[5,6]} ))
            ;;
        *)
            return 1
            ;;
    esac

    year=$(( 10#${dateToken[1,4]} ))
    month=$(( 10#${dateToken[6,7]} ))
    day=$(( 10#${dateToken[9,10]} ))
    hour=$(( 10#${timeToken[1,2]} ))
    minute=$(( 10#${timeToken[4,5]} ))
    second=$(( 10#${timeToken[7,8]} ))

    if ! ddmDaysFromCivil "${year}" "${month}" "${day}"; then
        return 1
    fi
    days="${ddmDaysFromCivilResult}"

    totalOffsetMinutes=$(( (offsetHours * 60) + offsetMinutes ))
    if [[ "${offsetSign}" == "-" ]]; then
        totalOffsetMinutes=$(( -totalOffsetMinutes ))
    fi

    parsedEpoch=$(( (days * 86400) + (hour * 3600) + (minute * 60) + second - (totalOffsetMinutes * 60) ))
    ddmTimestampEpochCache[${rawTimestamp}]="${parsedEpoch}"
    parsedDDMLogTimestampEpoch="${parsedEpoch}"
    return 0
}

function parseDDMDeclarationFieldsFromText() {
    local declarationText="${1}"

    if [[ "${declarationText}" != *"|EnforcedInstallDate:"* || "${declarationText}" != *"|VersionString:"* || "${declarationText}" != *"|BuildVersionString:"* ]]; then
        return 1
    fi

    parsedDDMEnforcedInstallDate="${${declarationText##*|EnforcedInstallDate:}%%|*}"
    parsedDDMVersionString="${${declarationText##*|VersionString:}%%|*}"
    parsedDDMBuildVersionString="${${declarationText##*|BuildVersionString:}%%|*}"

    if [[ -z "${parsedDDMEnforcedInstallDate}" || -z "${parsedDDMVersionString}" || -z "${parsedDDMBuildVersionString}" ]]; then
        return 1
    fi

    return 0
}

function parseDDMDeclarationFromLine() {
    local logLine="${1}"
    local uncorroboratedSignature=""

    parsedDDMSourceType=""
    parsedDDMLogTimestamp=""
    parsedDDMEnforcedInstallDate=""
    parsedDDMVersionString=""
    parsedDDMBuildVersionString=""
    parsedDDMRawLine="${logLine}"

    if [[ "${logLine}" == *"declarationFromKeys]: Found currently applicable declaration"* ]]; then
        parsedDDMSourceType="currentApplicableDeclaration"
    elif [[ "${logLine}" == *"declarationFromKeys]: Falling back to default applicable declaration"* ]]; then
        parsedDDMSourceType="defaultApplicableDeclaration"
    elif [[ "${logLine}" == *"Found DDM enforced install ("* ]]; then
        parsedDDMSourceType="foundDdmEnforcedInstall"
    elif [[ "${logLine}" == *"EnforcedInstallDate:"* && "${logLine}" == *"softwareupdated["* ]]; then
        parsedDDMSourceType="genericEnforcedInstallDate"
    else
        return 1
    fi

    if ! extractDDMLogTimestamp "${logLine}"; then
        return 1
    fi

    if ! parseDDMDeclarationFieldsFromText "${logLine}"; then
        return 1
    fi

    if ! ddmDeclarationIsCorroborated "${parsedDDMVersionString}" "${parsedDDMEnforcedInstallDate}"; then
        uncorroboratedSignature="${parsedDDMEnforcedInstallDate}|${parsedDDMVersionString}|${parsedDDMBuildVersionString}"
        ddmUncorroboratedCandidates[${uncorroboratedSignature}]="${parsedDDMVersionString} | ${parsedDDMEnforcedInstallDate} | ${parsedDDMBuildVersionString} | ${parsedDDMSourceType} | ${parsedDDMLogTimestamp}"
        ddmResolverUncorroboratedSummary="${ddmUncorroboratedCandidates[${uncorroboratedSignature}]}"
        return 1
    fi

    return 0
}

function ddmSourcePriority() {
    local sourceType="${1}"

    case "${sourceType}" in
        currentApplicableDeclaration)
            echo "4"
            ;;
        defaultApplicableDeclaration)
            echo "3"
            ;;
        foundDdmEnforcedInstall)
            echo "2"
            ;;
        genericEnforcedInstallDate)
            echo "1"
            ;;
        *)
            echo "0"
            ;;
    esac
}

function parseDDMDescriptorVersionFromLine() {
    local logLine="${1}"
    local descriptorText=""
    local descriptorToken=""
    local -a descriptorTokens=( )

    parsedDDMDescriptorVersion=""

    if [[ "${logLine}" != *"PrimaryDescriptor:"* || "${logLine}" == *"PrimaryDescriptor: (null)"* || "${logLine}" != *"SU:"* ]]; then
        return 1
    fi

    descriptorText="${logLine##* SU:}"
    descriptorTokens=( ${=descriptorText} )

    for descriptorToken in "${descriptorTokens[@]}"; do
        if isValidDDMVersionString "${descriptorToken}"; then
            parsedDDMDescriptorVersion="${descriptorToken}"
            break
        fi
    done

    if [[ -z "${parsedDDMDescriptorVersion}" ]]; then
        return 1
    fi

    return 0
}

function noteInvalidDDMDeclarationFromLine() {
    local logLine="${1}"
    local candidateSignature=""

    if [[ "${logLine}" != *"Failed to add declaration:"* || "${logLine}" != *"Invalid declaration:"* ]]; then
        return 1
    fi

    if ! extractDDMLogTimestamp "${logLine}"; then
        return 1
    fi

    if ! parseDDMDeclarationFieldsFromText "${logLine}"; then
        return 1
    fi

    candidateSignature="${parsedDDMEnforcedInstallDate}|${parsedDDMVersionString}|${parsedDDMBuildVersionString}"
    ddmInvalidCandidateContexts[${candidateSignature}]="${logLine}"

    return 0
}

function latestDDMResolverContextLine() {
    local lineIndex=0

    ddmResolverIgnoredInvalidContext=""

    for (( lineIndex = ${#ddmRecentInstallLogWindow[@]}; lineIndex >= 1; lineIndex-- )); do
        if [[ "${ddmRecentInstallLogWindow[$lineIndex]}" == *"Failed to add declaration:"* && "${ddmRecentInstallLogWindow[$lineIndex]}" == *"Invalid declaration:"* ]]; then
            ddmResolverIgnoredInvalidContext="${ddmRecentInstallLogWindow[$lineIndex]}"
            return 0
        fi
    done

    for (( lineIndex = ${#ddmRecentInstallLogWindow[@]}; lineIndex >= 1; lineIndex-- )); do
        if [[ "${ddmRecentInstallLogWindow[$lineIndex]}" =~ Removed\ [0-9]+\ invalid\ declarations ]]; then
            ddmResolverIgnoredInvalidContext="${ddmRecentInstallLogWindow[$lineIndex]}"
            return 0
        fi
    done

    return 1
}

function candidateHasNoMatchScanFailure() {
    local candidateVersion="${1}"
    local declarationEpoch="${2}"
    local lineIndex=0
    local currentLine=""
    local lineTimestamp=""
    local lineEpoch=""
    local segmentActive="NO"

    ddmResolverFailureMarker=""

    for (( lineIndex = 1; lineIndex <= ${#ddmRecentInstallLogWindow[@]}; lineIndex++ )); do
        currentLine="${ddmRecentInstallLogWindow[$lineIndex]}"

        if [[ "${currentLine}" == *"requestedPMV="* ]]; then
            if ! extractDDMLogTimestamp "${currentLine}"; then
                continue
            fi
            lineTimestamp="${parsedDDMLogTimestamp}"

            if ! ddmLogTimestampToEpoch "${lineTimestamp}"; then
                continue
            fi
            lineEpoch="${parsedDDMLogTimestampEpoch}"

            if (( lineEpoch < declarationEpoch )); then
                continue
            fi

            if [[ "${currentLine}" == *"requestedPMV=${candidateVersion},"* || "${currentLine}" == *"requestedPMV=${candidateVersion})"* ]]; then
                segmentActive="YES"
            else
                segmentActive="NO"
            fi
            continue
        fi

        if [[ "${segmentActive}" != "YES" ]]; then
            continue
        fi

        if [[ "${currentLine}" != *"MADownloadNoMatchFound"* && "${currentLine}" != *"pallasNoPMVMatchFound=true"* && "${currentLine}" != *"No available updates found. Please try again later."* ]]; then
            continue
        fi

        if ! extractDDMLogTimestamp "${currentLine}"; then
            continue
        fi
        lineTimestamp="${parsedDDMLogTimestamp}"

        if ! ddmLogTimestampToEpoch "${lineTimestamp}"; then
            continue
        fi
        lineEpoch="${parsedDDMLogTimestampEpoch}"

        if (( lineEpoch < declarationEpoch )); then
            continue
        fi

        if [[ "${currentLine}" == *"MADownloadNoMatchFound"* ]]; then
            ddmResolverFailureMarker="MADownloadNoMatchFound"
            return 0
        fi

        if [[ "${currentLine}" == *"pallasNoPMVMatchFound=true"* ]]; then
            ddmResolverFailureMarker="pallasNoPMVMatchFound=true"
            return 0
        fi

        if [[ "${currentLine}" == *"No available updates found. Please try again later."* ]]; then
            ddmResolverFailureMarker="No available updates found. Please try again later."
            return 0
        fi
    done

    return 1
}

function candidateHasConflictingEvidence() {
    local candidateSignature="${1}"
    local candidateVersion="${2}"
    local firstDeclarationEpoch="${3}"
    local declarationEpoch="${4}"
    local lineIndex=0
    local currentLine=""
    local lineTimestamp=""
    local lineEpoch=""
    local parsedSignature=""
    local noUpdatesEpoch=""
    local noUpdatesTimestamp=""
    local noUpdatesRawLine=""
    local candidateEnforcedInstallDate="${candidateSignature%%|*}"
    local recoveryMarker=""
    local armedDateRaw=""
    local armedDateNormalized=""
    local pendingNoUpdatesConflictContext=""

    ddmResolverConflictSummary=""
    ddmResolverConflictContext=""

    for (( lineIndex = 1; lineIndex <= ${#ddmRecentInstallLogWindow[@]}; lineIndex++ )); do
        currentLine="${ddmRecentInstallLogWindow[$lineIndex]}"

        if [[ "${currentLine}" != *"EnforcedInstallDate:"* && "${currentLine}" != *"PrimaryDescriptor:"* && "${currentLine}" != *"No updates found for DDM to enforce"* && "${currentLine}" != *"Found product with requested PMV ("* && "${currentLine}" != *"Armed DDM activity scheduler for "* ]]; then
            continue
        fi

        if ! extractDDMLogTimestamp "${currentLine}"; then
            continue
        fi
        lineTimestamp="${parsedDDMLogTimestamp}"

        if ! ddmLogTimestampToEpoch "${lineTimestamp}"; then
            continue
        fi
        lineEpoch="${parsedDDMLogTimestampEpoch}"

        if (( lineEpoch < firstDeclarationEpoch )); then
            continue
        fi

        # A transient "No updates found" marker is superseded when softwareupdated later
        # matches the candidate version or re-arms the scheduler for the candidate deadline
        if [[ "${currentLine}" == *"Found product with requested PMV ("* || "${currentLine}" == *"Armed DDM activity scheduler for "* ]]; then
            if [[ -n "${noUpdatesEpoch}" ]] && (( lineEpoch >= noUpdatesEpoch )); then
                recoveryMarker=""
                if [[ "${currentLine}" == *"Found product with requested PMV (${candidateVersion})"* ]]; then
                    recoveryMarker="Found product with requested PMV (${candidateVersion})"
                elif [[ "${currentLine}" == *"Armed DDM activity scheduler for "*": YES"* ]]; then
                    armedDateRaw="${${currentLine#*Armed DDM activity scheduler for }%%: YES*}"
                    armedDateNormalized="$( date -j -f "%a %b %e %H:%M:%S %Y" "${armedDateRaw}" "+%Y-%m-%dT%H:%M:%S" 2>/dev/null )"
                    if [[ -n "${armedDateNormalized}" && "${armedDateNormalized}" == "${candidateEnforcedInstallDate}" ]]; then
                        recoveryMarker="Armed DDM activity scheduler for ${armedDateRaw}: YES"
                    fi
                fi

                if [[ -n "${recoveryMarker}" ]]; then
                    notice "Superseded 'No updates found for DDM to enforce' (${noUpdatesTimestamp}) with later recovery at ${lineTimestamp}: ${recoveryMarker}"
                    noUpdatesEpoch=""
                    noUpdatesTimestamp=""
                    noUpdatesRawLine=""
                    pendingNoUpdatesConflictContext=""
                fi
            fi
            continue
        fi

        if [[ "${currentLine}" == *"EnforcedInstallDate:"* ]] && parseDDMDeclarationFromLine "${currentLine}"; then
            parsedSignature="${parsedDDMEnforcedInstallDate}|${parsedDDMVersionString}|${parsedDDMBuildVersionString}"

            if (( ${+ddmInvalidCandidateContexts[${parsedSignature}]} )); then
                continue
            fi

            if [[ -n "${noUpdatesEpoch}" ]]; then
                if [[ "${parsedSignature}" == "${candidateSignature}" ]]; then
                    if (( lineEpoch >= noUpdatesEpoch )); then
                        pendingNoUpdatesConflictContext="${noUpdatesRawLine}"
                    fi
                fi
            fi

            if (( lineEpoch < declarationEpoch )); then
                continue
            fi

            if [[ "${parsedSignature}" != "${candidateSignature}" ]]; then
                ddmResolverConflictSummary="Conflicting declaration: ${parsedDDMVersionString} | ${parsedDDMEnforcedInstallDate} | ${parsedDDMBuildVersionString} | ${parsedDDMSourceType}"
                return 0
            fi
        fi

        if (( lineEpoch < declarationEpoch )); then
            if [[ "${currentLine}" == *"No updates found for DDM to enforce"* ]]; then
                noUpdatesEpoch="${lineEpoch}"
                noUpdatesTimestamp="${lineTimestamp}"
                noUpdatesRawLine="${currentLine}"
            fi
            continue
        fi

        if parseDDMDescriptorVersionFromLine "${currentLine}"; then
            if [[ "${parsedDDMDescriptorVersion}" != "${candidateVersion}" ]]; then
                ddmResolverConflictSummary="Available descriptor ${parsedDDMDescriptorVersion} disagrees with DDM declaration ${candidateVersion}"
                return 0
            fi
        fi

        if [[ "${currentLine}" == *"No updates found for DDM to enforce"* ]]; then
            noUpdatesEpoch="${lineEpoch}"
            noUpdatesTimestamp="${lineTimestamp}"
            noUpdatesRawLine="${currentLine}"
        fi
    done

    # Persisted declaration after "No updates found" only conflicts when no later recovery superseded it
    if [[ -n "${pendingNoUpdatesConflictContext}" ]]; then
        ddmResolverConflictSummary="Declaration persisted after 'No updates found for DDM to enforce'"
        ddmResolverConflictContext="${pendingNoUpdatesConflictContext}"
        return 0
    fi

    return 1
}

function resolveDDMEnforcementFromInstallLog() {
    local line=""
    local candidateKey=""
    local candidateSignature=""
    local latestTimestamp=""
    local index=0
    local latestIndex=0
    local candidateSummary=""
    local distinctCandidateCount=0
    local highestPriority=0
    local currentPriority=0
    local candidateEpoch=""
    local latestEpoch=0
    local uncorroboratedKey=""
    local uncorroboratedVersion=""
    local allUncorroboratedMet=""

    local -a candidateSourceTypes=()
    local -a candidateFirstTimestamps=()
    local -a candidateFirstEpochs=()
    local -a candidateTimestamps=()
    local -a candidateEpochs=()
    local -a candidateEnforcedDates=()
    local -a candidateVersions=()
    local -a candidateBuilds=()
    local -a candidateRawLines=()
    local -a filteredIndexes=()
    typeset -A seenCandidateIndexes=()

    ddmResolverStatus=""
    ddmResolverReason=""
    ddmResolverNextStep=""
    ddmResolverSource=""
    ddmResolverSuppressionType=""
    ddmDeclarationLogTimestamp=""
    ddmDeclarationRawLine=""
    ddmBuildVersionString=""
    ddmResolverFailureMarker=""
    ddmResolverConflictSummary=""
    ddmResolverConflictContext=""
    ddmResolverIgnoredInvalidSummary=""
    ddmResolverIgnoredInvalidContext=""
    ddmResolverUncorroboratedSummary=""
    ddmTimestampEpochCache=()
    ddmInvalidCandidateContexts=()
    ddmUncorroboratedCandidates=()

    if ! loadDDMStatePersistenceSignatures; then
        warning "softwareupdate DDM state is ${ddmStatePersistenceStatus} at '${ddmStatePersistencePlistPath}'; trusting uncorroborated install.log declarations."
    fi

    if ! tailRecentInstallLogWindow; then
        ddmResolverStatus="missing"
        ddmResolverSuppressionType="missing"
        ddmResolverReason="install.log is missing or unreadable"
        ddmResolverNextStep="Confirm '${installLogPath}' exists and is readable by root."
        return 1
    fi

    for line in "${ddmRecentInstallLogWindow[@]}"; do
        noteInvalidDDMDeclarationFromLine "${line}" >/dev/null
    done

    for line in "${ddmRecentInstallLogWindow[@]}"; do
        if ! parseDDMDeclarationFromLine "${line}"; then
            continue
        fi

        if ! ddmLogTimestampToEpoch "${parsedDDMLogTimestamp}"; then
            continue
        fi
        candidateEpoch="${parsedDDMLogTimestampEpoch}"

        candidateSignature="${parsedDDMEnforcedInstallDate}|${parsedDDMVersionString}|${parsedDDMBuildVersionString}"
        if (( ${+ddmInvalidCandidateContexts[${candidateSignature}]} )); then
            ddmResolverIgnoredInvalidSummary="${parsedDDMVersionString} | ${parsedDDMEnforcedInstallDate} | ${parsedDDMBuildVersionString}"
            ddmResolverIgnoredInvalidContext="${ddmInvalidCandidateContexts[${candidateSignature}]}"
            continue
        fi

        candidateKey="${parsedDDMSourceType}|${parsedDDMEnforcedInstallDate}|${parsedDDMVersionString}|${parsedDDMBuildVersionString}"

        if (( ${+seenCandidateIndexes[${candidateKey}]} )); then
            index="${seenCandidateIndexes[${candidateKey}]}"
            if (( candidateEpoch > candidateEpochs[$index] )); then
                candidateTimestamps[$index]="${parsedDDMLogTimestamp}"
                candidateEpochs[$index]="${candidateEpoch}"
                candidateRawLines[$index]="${parsedDDMRawLine}"
            fi
            continue
        fi

        candidateSourceTypes+=( "${parsedDDMSourceType}" )
        candidateFirstTimestamps+=( "${parsedDDMLogTimestamp}" )
        candidateFirstEpochs+=( "${candidateEpoch}" )
        candidateTimestamps+=( "${parsedDDMLogTimestamp}" )
        candidateEpochs+=( "${candidateEpoch}" )
        candidateEnforcedDates+=( "${parsedDDMEnforcedInstallDate}" )
        candidateVersions+=( "${parsedDDMVersionString}" )
        candidateBuilds+=( "${parsedDDMBuildVersionString}" )
        candidateRawLines+=( "${parsedDDMRawLine}" )
        seenCandidateIndexes[${candidateKey}]="${#candidateSourceTypes[@]}"
    done

    if (( ${#ddmUncorroboratedCandidates[@]} > 0 )); then
        # Leftover declarations the installed macOS already meets are expected; keep them out of [WARNING]
        allUncorroboratedMet="NO"
        if isValidDDMVersionString "${installedmacOSVersion}"; then
            allUncorroboratedMet="YES"
            for uncorroboratedKey in "${(@k)ddmUncorroboratedCandidates}"; do
                uncorroboratedVersion="${${(@s:|:)uncorroboratedKey}[2]}"
                if ! isValidDDMVersionString "${uncorroboratedVersion}" || ! is-at-least "${uncorroboratedVersion}" "${installedmacOSVersion}"; then
                    allUncorroboratedMet="NO"
                    break
                fi
            done
        fi

        if [[ "${allUncorroboratedMet}" == "YES" ]]; then
            notice "Ignoring ${#ddmUncorroboratedCandidates[@]} install.log DDM declaration(s) absent from softwareupdate DDM state; macOS ${installedmacOSVersion} already meets them; latest: ${ddmResolverUncorroboratedSummary}"
        else
            warning "Ignoring ${#ddmUncorroboratedCandidates[@]} install.log DDM declaration(s) absent from softwareupdate DDM state; latest: ${ddmResolverUncorroboratedSummary}"
        fi
    fi

    if [[ ${#candidateSourceTypes[@]} -eq 0 ]]; then
        ddmResolverStatus="missing"
        ddmResolverSuppressionType="missing"
        if [[ -n "${ddmResolverIgnoredInvalidSummary}" ]]; then
            ddmResolverReason="install.log has only expired or invalid DDM update entries"
            ddmResolverNextStep="Confirm this Mac is in scope of a current DDM software-update declaration in your MDM."
            notice "Ignoring invalid stale DDM declaration: ${ddmResolverIgnoredInvalidSummary}"
            if [[ -n "${ddmResolverIgnoredInvalidContext}" ]] || latestDDMResolverContextLine; then
                info "install.log context: $(installLogEvidence "${ddmResolverIgnoredInvalidContext}")"
            fi
        elif (( ${#ddmUncorroboratedCandidates[@]} > 0 )); then
            ddmResolverReason="install.log DDM update entries are not active in softwareupdate DDM state"
            ddmResolverNextStep="Confirm the DDM software-update declaration is still active in your MDM; install.log entries do not match '${ddmStatePersistencePlistPath}'."
        else
            ddmResolverReason="No DDM-enforced macOS update found in install.log"
            ddmResolverNextStep="If an update should be enforced, confirm this Mac is in scope of a DDM software-update declaration in your MDM, then search '${installLogPath}' for 'EnforcedInstallDate'."
        fi
        return 1
    fi

    latestTimestamp="${candidateTimestamps[1]}"
    latestEpoch="${candidateEpochs[1]}"
    for (( index = 2; index <= ${#candidateTimestamps[@]}; index++ )); do
        if (( candidateEpochs[$index] > latestEpoch )); then
            latestTimestamp="${candidateTimestamps[$index]}"
            latestEpoch="${candidateEpochs[$index]}"
        fi
    done

    for (( index = 1; index <= ${#candidateSourceTypes[@]}; index++ )); do
        if (( candidateEpochs[$index] == latestEpoch )); then
            filteredIndexes+=( "${index}" )
        fi
    done

    highestPriority=0
    for index in "${filteredIndexes[@]}"; do
        currentPriority="$(ddmSourcePriority "${candidateSourceTypes[$index]}")"
        if (( currentPriority > highestPriority )); then
            highestPriority="${currentPriority}"
        fi
    done

    filteredIndexes=( )
    for (( index = 1; index <= ${#candidateSourceTypes[@]}; index++ )); do
        if (( candidateEpochs[$index] == latestEpoch )); then
            currentPriority="$(ddmSourcePriority "${candidateSourceTypes[$index]}")"
            if (( currentPriority == highestPriority )); then
                filteredIndexes+=( "${index}" )
            fi
        fi
    done

    distinctCandidateCount="${#filteredIndexes[@]}"
    if (( distinctCandidateCount != 1 )); then
        ddmResolverStatus="conflict"
        ddmResolverSuppressionType="conflict"
        ddmResolverReason="install.log shows conflicting DDM-enforced macOS updates"
        ddmResolverNextStep="Scope this Mac to a single DDM software-update declaration in your MDM, or configure a DDM Emergency Fallback (Parameters 5 and 6)."
        warning "${ddmResolverReason}"

        for index in "${filteredIndexes[@]}"; do
            candidateSummary="${candidateVersions[$index]} | ${candidateEnforcedDates[$index]} | ${candidateBuilds[$index]} | ${candidateSourceTypes[$index]} | ${candidateTimestamps[$index]}"
            warning "Conflicting candidate: ${candidateSummary}"
        done

        if latestDDMResolverContextLine; then
            info "install.log context: $(installLogEvidence "${ddmResolverIgnoredInvalidContext}")"
        fi

        return 1
    fi

    latestIndex="${filteredIndexes[1]}"
    ddmResolverSource="${candidateSourceTypes[$latestIndex]}"
    ddmDeclarationLogTimestamp="${candidateTimestamps[$latestIndex]}"
    ddmDeclarationRawLine="${candidateRawLines[$latestIndex]}"
    ddmEnforcedInstallDate="${candidateEnforcedDates[$latestIndex]}"
    ddmVersionString="${candidateVersions[$latestIndex]}"
    ddmBuildVersionString="${candidateBuilds[$latestIndex]}"
    candidateSignature="${ddmEnforcedInstallDate}|${ddmVersionString}|${ddmBuildVersionString}"

    if ! isValidDDMVersionString "${ddmVersionString}"; then
        ddmResolverStatus="invalidVersion"
        ddmResolverSuppressionType="invalidVersion"
        ddmResolverReason="DDM-enforced macOS version in install.log is invalid"
        ddmResolverNextStep="Correct the target macOS version in your MDM's DDM software-update declaration, or configure a DDM Emergency Fallback (Parameters 5 and 6)."
        warning "${ddmResolverReason}: ${ddmVersionString}"
        return 1
    fi

    if candidateHasConflictingEvidence "${candidateSignature}" "${ddmVersionString}" "${candidateFirstEpochs[$latestIndex]}" "${candidateEpochs[$latestIndex]}"; then
        ddmResolverStatus="conflict"
        ddmResolverSuppressionType="conflict"
        case "${ddmResolverConflictSummary}" in
            "Declaration persisted after"* )
                ddmResolverReason="softwareupdated found no update to enforce, yet DDM-enforced macOS ${ddmVersionString} is still declared"
                ddmResolverNextStep="Confirm the target macOS version and deadline of this Mac's DDM software-update declaration in your MDM; if this Mac already meets it, a later softwareupdate scan may clear this, otherwise update or remove the declaration."
                ;;
            "Available descriptor"* )
                ddmResolverReason="softwareupdated offers macOS ${${ddmResolverConflictSummary#Available descriptor }%% *}, not DDM-enforced macOS ${ddmVersionString}"
                ddmResolverNextStep="Confirm this Mac's DDM software-update declaration targets a macOS version offered in System Settings > General > Software Update; a later softwareupdate scan may resolve this."
                ;;
            * )
                ddmResolverReason="install.log shows two different DDM-enforced macOS updates"
                ddmResolverNextStep="Scope this Mac to a single DDM software-update declaration in your MDM, or configure a DDM Emergency Fallback (Parameters 5 and 6)."
                ;;
        esac
        # A leftover declaration, or a newer offered update, on a Mac that meets the declaration is expected; keep it out of [WARNING]
        if [[ "${ddmResolverConflictSummary}" == ("Declaration persisted after"|"Available descriptor")* ]] && currentMacSatisfiesResolvedDeclaration; then
            notice "${ddmResolverReason}: ${ddmResolverConflictSummary}; macOS ${installedmacOSVersion} already meets it"
        else
            warning "${ddmResolverReason}: ${ddmResolverConflictSummary}"
        fi

        if [[ -n "${ddmResolverConflictContext}" ]]; then
            info "install.log context: $(installLogEvidence "${ddmResolverConflictContext}")"
        elif latestDDMResolverContextLine; then
            info "install.log context: $(installLogEvidence "${ddmResolverIgnoredInvalidContext}")"
        fi

        return 1
    fi

    if candidateHasNoMatchScanFailure "${ddmVersionString}" "${candidateEpochs[$latestIndex]}"; then
        ddmResolverStatus="noMatch"
        ddmResolverSuppressionType="noMatch"
        ddmResolverReason="DDM-enforced macOS version in install.log does not match an available update"
        ddmResolverNextStep="Confirm the declared macOS version is offered to this Mac in System Settings > General > Software Update, or configure a DDM Emergency Fallback (Parameters 5 and 6)."
        warning "${ddmResolverReason}: ${ddmVersionString} (${ddmResolverFailureMarker})"

        if latestDDMResolverContextLine; then
            info "install.log context: $(installLogEvidence "${ddmResolverIgnoredInvalidContext}")"
        fi

        return 1
    fi

    ddmResolverStatus="resolved"
    ddmResolverSuppressionType=""
    if [[ -n "${ddmResolverIgnoredInvalidSummary}" ]]; then
        notice "Ignored invalid stale DDM declaration: ${ddmResolverIgnoredInvalidSummary}"
        if [[ -n "${ddmResolverIgnoredInvalidContext}" ]]; then
            info "install.log context: $(installLogEvidence "${ddmResolverIgnoredInvalidContext}")"
        fi
    fi
    info "DDM declaration logged by softwareupdated at ${ddmDeclarationLogTimestamp} (${ddmResolverSource})"

    return 0
}

function resolvePaddedEnforcementDateForCandidate() {
    local maxWaitSeconds=300
    local checkIntervalSeconds=10
    local elapsedSeconds=0
    local waitStartEpoch=""
    local waitDeadlineEpoch=""
    local sleepSeconds=""
    local line=""
    local lineTimestamp=""
    local latestPaddedLine=""
    local latestPaddedDateRaw=""
    local paddedEpoch=""
    local nowEpoch=""
    local conflictDetected="NO"
    local conflictSummary=""
    local declarationEpoch=""
    local lineEpoch=""
    local parsedSignature=""

    ddmResolvedPaddedEpoch=""
    ddmResolvedPaddedRawLine=""

    if ! ddmLogTimestampToEpoch "${ddmDeclarationLogTimestamp}"; then
        warning "Unable to normalize resolved declaration timestamp: ${ddmDeclarationLogTimestamp}"
        return 1
    fi
    declarationEpoch="${parsedDDMLogTimestampEpoch}"
    waitStartEpoch=$(date +%s)
    waitDeadlineEpoch=$(( waitStartEpoch + maxWaitSeconds ))

    while true; do
        nowEpoch=$(date +%s)
        if (( nowEpoch >= waitDeadlineEpoch )); then
            break
        fi

        tailRecentInstallLogWindow
        latestPaddedLine=""
        latestPaddedDateRaw=""
        paddedEpoch=""
        conflictDetected="NO"
        conflictSummary=""

        for line in "${ddmRecentInstallLogWindow[@]}"; do
            if [[ "${line}" != *"EnforcedInstallDate:"* && "${line}" != *"setPastDuePaddedEnforcementDate is set: "* ]]; then
                continue
            fi

            if ! extractDDMLogTimestamp "${line}"; then
                continue
            fi
            lineTimestamp="${parsedDDMLogTimestamp}"

            if ! ddmLogTimestampToEpoch "${lineTimestamp}"; then
                continue
            fi
            lineEpoch="${parsedDDMLogTimestampEpoch}"

            if (( lineEpoch < declarationEpoch )); then
                continue
            fi

            if [[ "${line}" == *"EnforcedInstallDate:"* ]] && parseDDMDeclarationFromLine "${line}"; then
                parsedSignature="${parsedDDMEnforcedInstallDate}|${parsedDDMVersionString}|${parsedDDMBuildVersionString}"
                if (( ${+ddmInvalidCandidateContexts[${parsedSignature}]} )); then
                    continue
                fi

                if [[ "${parsedSignature}" != "${ddmEnforcedInstallDate}|${ddmVersionString}|${ddmBuildVersionString}" ]]; then
                    conflictDetected="YES"
                    conflictSummary="${parsedDDMVersionString} | ${parsedDDMEnforcedInstallDate} | ${parsedDDMBuildVersionString} | ${parsedDDMSourceType}"
                    break
                fi
            fi

            if [[ "${line}" == *"setPastDuePaddedEnforcementDate is set: "* ]]; then
                latestPaddedLine="${line}"
            fi
        done

        if [[ "${conflictDetected}" == "YES" ]]; then
            warning "Rejected padded enforcement date because a later conflicting declaration was detected: ${conflictSummary}"
            return 1
        fi

        if [[ -n "${latestPaddedLine}" ]]; then
            latestPaddedDateRaw="${latestPaddedLine#*setPastDuePaddedEnforcementDate is set: }"
            paddedEpoch=$( date -jf "%a %b %d %H:%M:%S %Y" "${latestPaddedDateRaw}" "+%s" 2>/dev/null )

            if [[ -z "${paddedEpoch}" ]]; then
                warning "Unable to parse setPastDuePaddedEnforcementDate: ${latestPaddedDateRaw}"
                return 1
            fi

            nowEpoch=$(date +%s)
            if (( paddedEpoch > nowEpoch )); then
                ddmResolvedPaddedEpoch="${paddedEpoch}"
                ddmResolvedPaddedRawLine="${latestPaddedLine}"
                notice "Accepted padded enforcement date from install.log: ${latestPaddedDateRaw}"
                return 0
            fi

            warning "Found setPastDuePaddedEnforcementDate after resolved declaration, but it is already in the past: ${latestPaddedDateRaw}"
        else
            if (( elapsedSeconds == 0 )); then
                notice "No safe setPastDuePaddedEnforcementDate found after resolved declaration; waiting up to 5 minutes …"
            fi
        fi

        nowEpoch=$(date +%s)
        sleepSeconds=$(( waitDeadlineEpoch - nowEpoch ))
        if (( sleepSeconds <= 0 )); then
            break
        elif (( sleepSeconds > checkIntervalSeconds )); then
            sleepSeconds="${checkIntervalSeconds}"
        fi

        sleep "${sleepSeconds}"
        elapsedSeconds=$(( $(date +%s) - waitStartEpoch ))

        if (( elapsedSeconds < maxWaitSeconds )); then
            info "Retrying padded-date resolution (elapsed: ${elapsedSeconds}s / ${maxWaitSeconds}s) …"
        fi
    done

    elapsedSeconds=$(( $(date +%s) - waitStartEpoch ))
    warning "Timed out waiting for a safe setPastDuePaddedEnforcementDate after ${elapsedSeconds} wall-clock seconds (configured maximum: ${maxWaitSeconds}s)"
    return 1
}

function currentMacSatisfiesResolvedDeclaration() {
    if ! isValidDDMVersionString "${ddmVersionString}"; then
        return 1
    fi

    if [[ -n "${installedmacOSBuild}" && -n "${ddmBuildVersionString}" && "${ddmBuildVersionString}" != "(null)" && "${installedmacOSBuild}" == "${ddmBuildVersionString}" ]]; then
        return 0
    fi

    if [[ -n "${installedmacOSVersion}" ]] && isValidDDMVersionString "${installedmacOSVersion}" && is-at-least "${ddmVersionString}" "${installedmacOSVersion}"; then
        return 0
    fi

    return 1
}

installedOSvsDDMenforcedOS() {

    # Installed macOS Version
    installedmacOSVersion=$( sw_vers -productVersion )
    installedmacOSBuild=$( sw_vers -buildVersion )
    notice "Currently installed macOS ${installedmacOSVersion} (${installedmacOSBuild})"

    # DDM-enforced macOS Version
    resolveDDMEnforcementFromInstallLog
    normalDDMResolverStatus="${ddmResolverStatus:-unknown}"
    normalDDMResolverSource="${ddmResolverSource:-none}"
    normalDDMResolverReason="${ddmResolverReason:-none}"
    local ddmUpdateCheckOutcome=""
    local missingDDMNextStep="If an update should be enforced, confirm this Mac is in scope of a DDM software-update declaration in your MDM, then search '${installLogPath}' for 'EnforcedInstallDate'."
    case "${normalDDMResolverStatus}" in
        resolved       ) ddmUpdateCheckOutcome="found DDM-enforced macOS ${ddmVersionString:-unknown}, declared deadline ${ddmEnforcedInstallDate:-unknown}" ;;
        missing        ) ddmUpdateCheckOutcome="no DDM-enforced macOS update found" ;;
        conflict       ) ddmUpdateCheckOutcome="DDM update state is unclear" ;;
        noMatch        ) ddmUpdateCheckOutcome="DDM-enforced macOS update does not match an available update" ;;
        invalidVersion ) ddmUpdateCheckOutcome="DDM-enforced macOS version is invalid" ;;
        *              ) ddmUpdateCheckOutcome="unrecognized result" ;;
    esac
    notice "DDM update check: ${ddmUpdateCheckOutcome} (status=${normalDDMResolverStatus}; source=${normalDDMResolverSource}; reason=${normalDDMResolverReason})"
    case "${normalDDMResolverStatus}" in
        resolved)
            if [[ -e "${dorFallbackDeclarationPlistPath}" || -L "${dorFallbackDeclarationPlistPath}" ]]; then
                # Confirmed DDM still wins; flag fallback data that would mislead if DDM resolution later fails
                local fallbackDeclarationEpoch=""
                local declaredDeadlineEpoch=""
                if ! readFallbackDeclaration; then
                    warning "DDM Emergency Fallback would be ignored if needed: ${fallbackDeclarationReason}"
                else
                    fallbackDeclarationEpoch="$(epochFromISO8601Timestamp "${fallbackDeclarationDeadline}")"
                    declaredDeadlineEpoch="$(epochFromISO8601Timestamp "${ddmEnforcedInstallDate}")"
                    local staleFallbackDetails=()
                    if ! { is-at-least "${fallbackDeclarationVersion}" "${ddmVersionString}" && is-at-least "${ddmVersionString}" "${fallbackDeclarationVersion}"; }; then
                        staleFallbackDetails+=( "version differs" )
                    fi
                    if [[ -n "${declaredDeadlineEpoch}" && -z "${fallbackDeclarationEpoch}" ]]; then
                        staleFallbackDetails+=( "deadline differs" )
                    elif [[ -n "${declaredDeadlineEpoch}" && "${fallbackDeclarationEpoch}" != "${declaredDeadlineEpoch}" ]]; then
                        # Spell out the gap; a lone trailing 'Z' is easy to miss when both timestamps print alike
                        local deadlineGapSeconds=$(( fallbackDeclarationEpoch - declaredDeadlineEpoch ))
                        local deadlineGapDirection="later"
                        (( deadlineGapSeconds < 0 )) && { deadlineGapDirection="earlier"; deadlineGapSeconds=$(( -deadlineGapSeconds )); }
                        local deadlineGapDays=$(( deadlineGapSeconds / 86400 ))
                        local deadlineGapHours=$(( deadlineGapSeconds % 86400 / 3600 ))
                        local deadlineGapMinutes=$(( deadlineGapSeconds % 3600 / 60 ))
                        local deadlineGap=""
                        (( deadlineGapDays > 0 )) && deadlineGap+="${deadlineGapDays}d "
                        (( deadlineGapHours > 0 )) && deadlineGap+="${deadlineGapHours}h "
                        (( deadlineGapMinutes > 0 )) && deadlineGap+="${deadlineGapMinutes}m "
                        deadlineGap="${deadlineGap% }"
                        [[ -z "${deadlineGap}" ]] && deadlineGap="${deadlineGapSeconds}s"
                        local deadlineGapDetail="deadline differs by ${deadlineGap}, fallback ${deadlineGapDirection}"
                        if [[ "${fallbackDeclarationDeadline}" =~ '(Z|[+-][0-9]{2}:?[0-9]{2})$' ]] \
                            && ! [[ "${ddmEnforcedInstallDate}" =~ '(Z|[+-][0-9]{2}:?[0-9]{2})$' ]]; then
                            if [[ "${fallbackDeclarationDeadline}" == *Z ]]; then
                                deadlineGapDetail+=": UTC 'Z' vs device-local"
                            else
                                deadlineGapDetail+=": fixed offset vs device-local"
                            fi
                        fi
                        staleFallbackDetails+=( "${deadlineGapDetail}" )
                    fi
                    if (( ${#staleFallbackDetails} > 0 )); then
                        warning "DDM Emergency Fallback is stale: macOS ${fallbackDeclarationVersion} by ${fallbackDeclarationDeadline} vs DDM-enforced macOS ${ddmVersionString} by ${ddmEnforcedInstallDate} (${(j:; :)staleFallbackDetails}); the DDM declaration takes precedence, but this fallback would be used if DDM resolution later fails."
                        notice "Next step: update Parameters 5 and 6 to match the DDM declaration (a Parameter 6 without a timezone is each Mac's local time, like EnforcedInstallDate), or leave both blank to remove the fallback."
                    else
                        notice "DDM-enforced update found in install.log takes precedence over configured DDM Emergency Fallback."
                    fi
                fi
            fi
            ;;
        missing|conflict|noMatch|invalidVersion)
            if [[ "${normalDDMResolverStatus}" == "conflict" && "${ddmResolverConflictSummary}" == ("Declaration persisted after"|"Available descriptor")* ]] && currentMacSatisfiesResolvedDeclaration; then
                # softwareupdated and the declaration agree this Mac is compliant; a fallback must not raise the target
                if [[ -e "${dorFallbackDeclarationPlistPath}" || -L "${dorFallbackDeclarationPlistPath}" ]]; then
                    notice "DDM Emergency Fallback not evaluated: macOS ${installedmacOSVersion} already meets DDM-enforced macOS ${ddmVersionString} (DDM status=${normalDDMResolverStatus})"
                fi
                versionComparisonResult="Unresolved DDM state (status=${normalDDMResolverStatus})"
                if [[ "${ddmResolverConflictSummary}" == "Available descriptor"* ]]; then
                    setNoReminderOutcome "notice" "macOS ${installedmacOSVersion} already meets DDM-enforced macOS ${ddmVersionString}; the different update softwareupdated offers (macOS ${${ddmResolverConflictSummary#Available descriptor }%% *}) is not enforced by DDM (status=${normalDDMResolverStatus})" "None; this Mac meets its DDM declaration. To enforce a newer macOS, update the DDM software-update declaration in your MDM."
                else
                    setNoReminderOutcome "notice" "macOS ${installedmacOSVersion} already meets DDM-enforced macOS ${ddmVersionString}; softwareupdated has nothing left to enforce (status=${normalDDMResolverStatus})" "None; this Mac is up to date. The leftover declaration in install.log should clear after a later softwareupdate scan."
                fi
                return
            fi
            if ! selectMDMFallbackRequirement "${normalDDMResolverStatus}"; then
                if [[ "${normalDDMResolverStatus}" == "missing" ]]; then
                    versionComparisonResult="No DDM update (status=missing)"
                    setNoReminderOutcome "notice" "this Mac has no DDM-enforced macOS update pending (${normalDDMResolverReason})" "${ddmResolverNextStep:-${missingDDMNextStep}}"
                else
                    versionComparisonResult="Unresolved DDM state (status=${normalDDMResolverStatus})"
                    setNoReminderOutcome "warning" "DDM update state is unclear, so no deadline can be trusted (${normalDDMResolverReason}; status=${normalDDMResolverStatus})" "${ddmResolverNextStep:-Review DDM software-update declarations for this Mac in your MDM.}"
                fi
                return
            fi
            ;;
        *)
            versionComparisonResult="Unresolved DDM state (status=${normalDDMResolverStatus})"
            warning "Unrecognized DDM update check status '${normalDDMResolverStatus}'; DDM Emergency Fallback is not eligible."
            setNoReminderOutcome "warning" "DDM update check returned an unrecognized status (status=${normalDDMResolverStatus}; reason=${normalDDMResolverReason})" "Collect ${scriptLog}, ${installLogPath}, and preferences; see Resources/README.md (Client-state diagnosis)."
            return
            ;;
    esac

    if [[ -n "${ddmVersionString}" ]] && currentMacSatisfiesResolvedDeclaration; then
        versionComparisonResult="Up-to-date"
        if [[ "${ddmResolverStatus}" == "fallback" ]]; then
            notice "DDM Emergency Fallback contribution: updateRequired=NO; reminderDisplayed=NO."
            setNoReminderOutcome "notice" "macOS ${installedmacOSVersion} already meets DDM Emergency Fallback macOS ${ddmVersionString}" "None; this Mac is up to date."
        else
            setNoReminderOutcome "notice" "macOS ${installedmacOSVersion} already meets DDM-enforced macOS ${ddmVersionString}" "None; this Mac is up to date."
        fi
        return
    fi

    ddmLogEntry="${ddmDeclarationRawLine}"
    if [[ "${ddmResolverStatus}" != "fallback" && -z "${ddmLogEntry}" ]]; then
        versionComparisonResult="No DDM update (no install.log entry)"
        setNoReminderOutcome "notice" "DDM-enforced macOS ${ddmVersionString:-update} has no matching install.log entry" "${missingDDMNextStep}"
        return
    fi

    # Parse enforced date and version
    if ! isValidDDMVersionString "${ddmVersionString}"; then
        warning "Invalid $(requirementLogLabel) OS version format. Log entry: ${ddmLogEntry}"
        warning "Invalid $(requirementLogLabel) OS version: ${ddmVersionString}"
        versionComparisonResult="Invalid DDM version"
        if [[ "${ddmResolverStatus}" == "fallback" ]]; then
            setNoReminderOutcome "warning" "DDM Emergency Fallback macOS version '${ddmVersionString}' is invalid" "Redeploy with a valid Parameter 5."
        else
            setNoReminderOutcome "warning" "DDM-enforced macOS version '${ddmVersionString}' is invalid" "Correct the target macOS version in your MDM's DDM software-update declaration."
        fi
        return
    fi

    # DDM-enforced Deadline
    ddmVersionStringDeadline="${ddmEnforcedInstallDate%%T*}"
    deadlineEpoch=$(epochFromISO8601Timestamp "${ddmEnforcedInstallDate}")
    if [[ -z "${deadlineEpoch}" ]] || ! [[ "${deadlineEpoch}" =~ ^[0-9]+$ ]]; then
        fatal "Unable to parse $(requirementLogLabel) deadline: ${ddmEnforcedInstallDate} (not a valid calendar date and time)"
    fi
    ddmEnforcedInstallDateEpoch="${deadlineEpoch}"
    ddmVersionStringDeadlineHumanReadable=$( formatDeadlineFromISO8601 "${ddmEnforcedInstallDate}" "${dateFormatDeadlineHumanReadable}" )
    ddmVersionStringDeadlineHumanReadable=${ddmVersionStringDeadlineHumanReadable// AM/ a.m.}
    ddmVersionStringDeadlineHumanReadable=${ddmVersionStringDeadlineHumanReadable// PM/ p.m.}

    # DDM-enforced Install Date
    if (( deadlineEpoch <= $(date +%s) )); then

        # Enforcement deadline passed
        if [[ "${ddmResolverStatus}" == "fallback" ]]; then
            warning "DDM Emergency Fallback deadline has passed; using its supplied timestamp directly without padded-date waiting."
            ddmEnforcedInstallDateHumanReadable="${ddmVersionStringDeadlineHumanReadable}"
            ddmEnforcedInstallDateEpoch="${deadlineEpoch}"
            info "Effective enforcement source: DDM Emergency Fallback EnforcedInstallDate"
        else
            notice "DDM enforcement deadline has passed; evaluating post-deadline enforcement …"

            if resolvePaddedEnforcementDateForCandidate; then
                ddmEnforcedInstallDateHumanReadable=$( formatDeadlineFromEpoch "${ddmResolvedPaddedEpoch}" "${dateFormatDeadlineHumanReadable}" )
                ddmEnforcedInstallDateEpoch="${ddmResolvedPaddedEpoch}"
                info "Effective enforcement source: setPastDuePaddedEnforcementDate"
            else
                ddmEnforcedInstallDateHumanReadable="${ddmVersionStringDeadlineHumanReadable}"
                ddmEnforcedInstallDateEpoch="${deadlineEpoch}"
                warning "Safe padded enforcement date unavailable; continuing with declared enforcement date ${ddmVersionStringDeadlineHumanReadable}"
                info "Effective enforcement source: EnforcedInstallDate"
            fi
        fi

    else

        # Deadline still in the future
        ddmEnforcedInstallDateHumanReadable="$ddmVersionStringDeadlineHumanReadable"
        ddmEnforcedInstallDateEpoch="${deadlineEpoch}"

    fi

    # Normalize AM/PM formatting
    ddmEnforcedInstallDateHumanReadable=${ddmEnforcedInstallDateHumanReadable// AM/ a.m.}
    ddmEnforcedInstallDateHumanReadable=${ddmEnforcedInstallDateHumanReadable// PM/ p.m.}
    ddmEnforcedInstallDateRelativeHumanReadable=$( formatRelativeDeadlineHumanReadable "${ddmEnforcedInstallDateEpoch}" "${ddmEnforcedInstallDateHumanReadable}" )
    if [[ -z "${ddmEnforcedInstallDateRelativeHumanReadable}" ]]; then
        ddmEnforcedInstallDateRelativeHumanReadable="${ddmEnforcedInstallDateHumanReadable}"
    fi
    if [[ "${ddmEnforcedInstallDateRelativeHumanReadable}" != "${ddmEnforcedInstallDateHumanReadable}" ]]; then
        notice "Relative deadline rendering applied: ${ddmEnforcedInstallDateRelativeHumanReadable}"
    fi

    ddmVersionStringDeadlineHumanReadable="${ddmEnforcedInstallDateRelativeHumanReadable:-${ddmEnforcedInstallDateHumanReadable}}"

    # Blurscreen logic and secondary button hiding (based on precise timestamp comparison)
    nowEpoch=$(date +%s)
    effectiveDeadlineEpoch="${ddmEnforcedInstallDateEpoch}"
    if [[ -z "${effectiveDeadlineEpoch}" || ! "${effectiveDeadlineEpoch}" =~ ^[0-9]+$ ]]; then
        effectiveDeadlineEpoch="${deadlineEpoch}"
    fi
    secondsUntilDeadline=$(( effectiveDeadlineEpoch - nowEpoch ))
    blurThresholdSeconds=$(( daysBeforeDeadlineBlurscreen * 86400 ))
    hideButton2ThresholdSeconds=$(( daysBeforeDeadlineHidingButton2 * 86400 ))
    ddmVersionStringDaysRemaining=$(( (secondsUntilDeadline + 43200) / 86400 )) # Round to nearest whole day
    ddmVersionStringDaysRemainingDisplay="$(computeSignedDaysRemainingDisplay "${effectiveDeadlineEpoch}" "${nowEpoch}")"
    [[ -z "${ddmVersionStringDaysRemainingDisplay}" ]] && ddmVersionStringDaysRemainingDisplay="${ddmVersionStringDaysRemaining}"
    if (( secondsUntilDeadline <= blurThresholdSeconds )); then
        blurscreen="--blurscreen"
    else
        blurscreen="--noblurscreen"
    fi
    setHideSecondaryButtonState "${secondsUntilDeadline}" "${hideButton2ThresholdSeconds}"

    # Version Comparison: Check if system meets DDM requirement
    if is-at-least "$ddmVersionString" "$installedmacOSVersion"; then

        versionComparisonResult="Up-to-date"
        info "$(requirementLogLabel) OS Version: $ddmVersionString"

    else

        versionComparisonResult="Update Required"
        if [[ "${ddmResolverStatus}" == "fallback" ]]; then
            notice "DDM Emergency Fallback contribution: updateRequired=YES; reminderDisplayed=PENDING."
        fi

        # Detect staged updates
        if [[ "${hideStagedInfo}" == "YES" ]]; then
            notice "Skipping check for staged macOS updates. (The variable 'hideStagedInfo' is set to '${hideStagedInfo}'.)"
        else
            notice "Checking for staged macOS updates …"
            detectStagedUpdate
        fi

        # Determine if an "Update" or an "Upgrade" is needed
        info "$(requirementLogLabel) OS Version: $ddmVersionString"
        info "$(requirementLogLabel) OS Version Deadline: $ddmVersionStringDeadlineHumanReadable"
        majorInstalled="${installedmacOSVersion%%.*}"
        majorDDM="${ddmVersionString%%.*}"
        if [[ "$majorInstalled" != "$majorDDM" ]]; then
            updateOrUpgradeMode="upgrade"
        else
            updateOrUpgradeMode="update"
        fi
    fi

}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Check User’s Display Sleep Assertions (thanks, @techtrekkie!)
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function checkUserDisplaySleepAssertions() {

    notice "Check ${loggedInUser}’s Display Sleep Assertions"

    local intervalSeconds=300  # Default: 300 seconds (i.e., 5 minutes)
    local intervalMinutes=$(( intervalSeconds / 60 ))
    local maxChecks=$(( meetingDelay * 60 / intervalSeconds ))
    local checkCount=0
    local userDisplaySleepAssertions="FALSE"

    if (( maxChecks <= 0 )); then
        info "Meeting delay is set to ${meetingDelay} minute(s); skipping Display Sleep Assertion retry loop."
        return 0
    fi

    # Plist-sourced meeting-app allowlist (space-delimited string → array)
    local -a acceptableApps=( ${(s: :)acceptableAssertionApplicationNames} )
    if [[ ${#acceptableApps} -gt 0 ]]; then
        info "Acceptable assertion application names (allowlist): ${acceptableAssertionApplicationNames}"
    fi

    while (( checkCount < maxChecks )); do
        local previousIFS="${IFS}"
        IFS=$'\n'

        local displayAssertionsArray
        displayAssertionsArray=( $(pmset -g assertions | awk '/NoDisplaySleepAssertion | PreventUserIdleDisplaySleep/ && match($0,/\(.+\)/) && ! /coreaudiod/ {gsub(/^\ +/,"",$0); print};') )

        # Layer 2: keep only assertions from allowlisted meeting/presentation apps
        if [[ ${#acceptableApps} -gt 0 ]]; then
            local -a filteredAssertions=()
            local hadAssertionsBeforeFiltering=false
            [[ ${#displayAssertionsArray} -gt 0 ]] && hadAssertionsBeforeFiltering=true
            
            for displayAssertion in "${displayAssertionsArray[@]}"; do
                local isAllowlisted=false
                for app in "${acceptableApps[@]}"; do
                    if echo "${displayAssertion}" | grep -qiF "${app}"; then
                        isAllowlisted=true
                        info "Assertion line matches allowlist entry '${app}'; deferring."
                        break
                    fi
                done
                [[ "${isAllowlisted}" == "true" ]] && filteredAssertions+=( "${displayAssertion}" )
            done
            
            # Troubleshooting tip when allowlist is populated but no assertions matched
            if [[ "${hadAssertionsBeforeFiltering}" == "true" ]] && [[ ${#filteredAssertions} -eq 0 ]] && [[ ${#displayAssertionsArray} -gt 0 ]]; then
                info "Assertions detected but none matched allowlist entries; proceeding. To verify exact app names, run: pmset -g assertions | grep -E 'NoDisplaySleepAssertion|PreventUserIdleDisplaySleep'"
            fi
            
            displayAssertionsArray=( "${filteredAssertions[@]}" )
        fi

        if [[ -n "${displayAssertionsArray[*]}" ]]; then
            userDisplaySleepAssertions="TRUE"
            ((checkCount++))
            for displayAssertion in "${displayAssertionsArray[@]}"; do
                info "Found the following Display Sleep Assertion(s): $(echo "${displayAssertion}" | awk -F ':' '{print $1;}')"
            done
            info "Check ${checkCount} of ${maxChecks}: Display Sleep Assertion still active; pausing reminder. (Will check again in ${intervalMinutes} minute(s).)"
            IFS="${previousIFS}"
            sleep "${intervalSeconds}"
        else
            userDisplaySleepAssertions="FALSE"
            info "${loggedInUser}’s Display Sleep Assertion has ended after $(( checkCount * intervalMinutes )) minute(s)."
            IFS="${previousIFS}"
            return 0  # No active Display Sleep Assertions found
        fi
    done

    if [[ "${userDisplaySleepAssertions}" == "TRUE" ]]; then
        info "Presentation delay limit (${meetingDelay} min) reached after ${maxChecks} checks. Proceeding with reminder."
        return 0  # Proceed after full delay
    fi

}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Check for Maintenance DarkWake
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function isSystemInDarkWake() {

    # DarkWake omits the Graphics capability; unrecognized output fails open so reminders still display
    systemCapabilities="$( /usr/bin/pmset -g systemstate 2>/dev/null | /usr/bin/awk -F 'are:' '/^Current System Capabilities are:/ { gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2; exit }' )"

    [[ " ${systemCapabilities} " == *" CPU "* && " ${systemCapabilities} " != *" Graphics "* ]]

}

# Force redisplays and timer restarts happen inside one run, after the pre-build DarkWake check
function deferForceRestartForDarkWake() {
    local forceRestartStep="${1:-redisplay}"

    setNextReminderScheduleInSeconds "60" "DarkWake deferral of Force restart dialog; retry on next heartbeat"
    notice "Force restart ${forceRestartStep} deferred: the Mac is in a Maintenance DarkWake (system capabilities: ${systemCapabilities}); no restart requested."
    quitScript "0"
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Update Required Variables
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function detectDarkMode() {
    local interfaceStyle
    local globalPreferencesPath="${loggedInUserHomeDirectory}/Library/Preferences/.GlobalPreferences.plist"
    
    if [[ -z "${loggedInUserHomeDirectory}" ]]; then
        globalPreferencesPath="/Users/${loggedInUser}/Library/Preferences/.GlobalPreferences.plist"
    fi
    
    interfaceStyle=$( defaults read "${globalPreferencesPath}" AppleInterfaceStyle 2>/dev/null )
    if [[ "${interfaceStyle}" == "Dark" ]]; then
        echo "Dark"
    else
        echo "Light"
    fi
}

function ensureDialogRuntimeDirectory() {
    [[ -n "${dialogRuntimeDirectory}" && -d "${dialogRuntimeDirectory}" ]] && return 0

    # swiftDialog renders as the console user, so the root-owned directory must stay traversable
    dialogRuntimeDirectory="$(/usr/bin/mktemp -d "/var/tmp/${organizationScriptName}.XXXXXX" 2>/dev/null)"
    if [[ -z "${dialogRuntimeDirectory}" || ! -d "${dialogRuntimeDirectory}" ]]; then
        dialogRuntimeDirectory=""
        fatal "Unable to create private dialog runtime directory in /var/tmp"
    fi

    if ! chmod 755 "${dialogRuntimeDirectory}" || ! : > "${dialogRuntimeDirectory}/dialog.log" || ! chown root:wheel "${dialogRuntimeDirectory}/dialog.log" || ! chmod 644 "${dialogRuntimeDirectory}/dialog.log"; then
        rm -rf "${dialogRuntimeDirectory}"
        fatal "Unable to prepare dialog runtime directory '${dialogRuntimeDirectory}'"
    fi

    info "Using private dialog runtime directory '${dialogRuntimeDirectory}'"
}

function isImageFile() {
    [[ -f "${1}" && "$( /usr/bin/file -b --mime-type "${1}" 2>/dev/null )" == image/* ]]
}

function waitForIconNetworkReachability() {
    local iconURL="${1}"
    local iconHost="${${iconURL#*://}%%[/:?]*}"
    local reachabilityWaitSeconds=5
    local elapsedSeconds=0

    [[ -n "${iconHost}" ]] || return 1

    # Wi-Fi may still be associating after wake; a short wait beats two full curl timeouts
    until [[ "$( /usr/sbin/scutil -r "${iconHost}" 2>/dev/null )" == Reachable* ]]; do
        if (( elapsedSeconds >= reachabilityWaitSeconds )); then
            return 1
        fi
        sleep 1
        elapsedSeconds=$(( elapsedSeconds + 1 ))
    done

    (( elapsedSeconds > 0 )) && info "Network became reachable for '${iconHost}' after ${elapsedSeconds} second(s)"
    return 0
}

function downloadBrandingIcon() {
    local iconURL="${1}"
    local destinationPath="${2}"

    /usr/bin/curl -o "${destinationPath}" "${iconURL}" --silent --show-error --fail --connect-timeout 4 --max-time 10 --retry 1 --retry-delay 1 2> "${destinationPath}.curl.log"
}

function brandingIconDownloadFailureDetail() {
    local destinationPath="${1}"
    local curlErrorText=""

    curlErrorText="$( /usr/bin/tail -n 1 "${destinationPath}.curl.log" 2>/dev/null )"
    if [[ -n "${curlErrorText}" ]]; then
        echo " (${curlErrorText})"
    elif [[ -s "${destinationPath}" ]]; then
        echo " (downloaded content is not an image)"
    fi
}

function storeBrandingIconInCache() {
    local sourcePath="${1}"
    local cachePath="${deploymentScriptDirectory}/dor-icon-${2}.png"
    local temporaryPath=""

    [[ "${isDemoModeRequested}" == "YES" ]] && return 0
    [[ -d "${deploymentScriptDirectory}" && ! -L "${deploymentScriptDirectory}" ]] || return 0

    temporaryPath="$( /usr/bin/mktemp "${cachePath}.tmp.XXXXXX" 2>/dev/null )"
    if [[ -z "${temporaryPath}" ]]; then
        warning "Unable to create temporary icon cache file beside '${cachePath}'"
        return 1
    fi

    if /bin/cp "${sourcePath}" "${temporaryPath}" && chown root:wheel "${temporaryPath}" && chmod 644 "${temporaryPath}" && /bin/mv -f "${temporaryPath}" "${cachePath}"; then
        info "Cached icon as '${cachePath}'"
    else
        rm -f "${temporaryPath}" 2>/dev/null
        warning "Unable to cache icon as '${cachePath}'"
        return 1
    fi
}

function restoreBrandingIconFromCache() {
    local cachePath="${deploymentScriptDirectory}/dor-icon-${1}.png"
    local destinationPath="${2}"

    # Trust only a root-owned regular file; swiftDialog reads the per-run copy as the console user
    [[ -f "${cachePath}" && ! -L "${cachePath}" ]] || return 1
    [[ "$( /usr/bin/stat -f %u "${cachePath}" 2>/dev/null )" == "0" ]] || return 1
    isImageFile "${cachePath}" || return 1

    /bin/cp "${cachePath}" "${destinationPath}" 2>/dev/null && chmod 644 "${destinationPath}" 2>/dev/null
}

function downloadBrandingAssets() {
    ensureDialogRuntimeDirectory

    # Detect dark mode and choose appropriate icon URL
    local appearanceMode=$(detectDarkMode)
    local overlayIconURL="${organizationOverlayiconURL}"
    local overlayCacheName="overlay-light"
    local overlayIsRemote="NO"
    local overlayDownloadPath="${dialogRuntimeDirectory}/overlayicon.png"
    local overlayDownloadPid=""
    local iconCacheName=""
    local iconDownloadPath="${dialogRuntimeDirectory}/icon.png"
    local iconDownloadPid=""
    local softwareUpdateAppPath="/System/Library/CoreServices/Software Update.app"

    if [[ "${appearanceMode}" == "Dark" && -n "${organizationOverlayiconURLdark}" ]]; then
        notice "Dark mode detected; using dark mode overlay icon"
        overlayIconURL="${organizationOverlayiconURLdark}"
        overlayCacheName="overlay-dark"
    else
        if [[ "${appearanceMode}" == "Dark" ]]; then
            notice "Dark mode detected but no dark mode icon URL configured; using standard overlay icon"
        else
            notice "Light mode detected; using standard overlay icon"
        fi
    fi

    # Resolve local overlay icons now; remote ones download alongside the macOS icon
    overlayicon=""
    if [[ -n "${overlayIconURL}" ]]; then
        notice "Processing overlay icon from '${overlayIconURL}'"

        # Check if it's a local file path (file or directory/bundle)
        if [[ -e "${overlayIconURL}" ]]; then
            info "Overlay icon is a local path; using directly"
            overlayicon="${overlayIconURL}"
            info "Successfully configured overlay icon"

        # Check if it's a file:// URI
        elif [[ "${overlayIconURL}" =~ ^file:// ]]; then
            info "Overlay icon is a file:// URI; converting to path"
            local filePath="${overlayIconURL#file://}"
            if [[ -e "${filePath}" ]]; then
                overlayicon="${filePath}"
                info "Successfully configured overlay icon from file:// URI"
            else
                error "Path not found: '${filePath}' (from URI '${overlayIconURL}'); showing the dialog without an overlay icon"
            fi

        # Assume it's a remote URL
        else
            overlayIsRemote="YES"
        fi
    fi

    # Download macOS icon based on version
    local majorDDM="${ddmVersionString%%.*}"
    case ${majorDDM} in
        14) macOSIconURL="https://ics.services.jamfcloud.com/icon/hash_eecee9688d1bc0426083d427d80c9ad48fa118b71d8d4962061d4de8d45747e7" ;;
        15) macOSIconURL="https://ics.services.jamfcloud.com/icon/hash_0968afcd54ff99edd98ec6d9a418a5ab0c851576b687756dc3004ec52bac704e" ;;
        26) macOSIconURL="https://ics.services.jamfcloud.com/icon/hash_7320c100c9ca155dc388e143dbc05620907e2d17d6bf74a8fb6d6278ece2c2b4" ;;
        27) macOSIconURL="https://usw2.ics.services.jamfcloud.com/icon/hash_4c0a23608740fba163bb2716f0d0b761f0ba57efd94b2de5e266fe7fca3b2c42" ;;
        *)  macOSIconURL="https://ics.services.jamfcloud.com/icon/hash_4555d9dc8fecb4e2678faffa8bdcf43cba110e81950e07a4ce3695ec2d5579ee" ;;
    esac
    iconCacheName="macos-default"
    [[ "${majorDDM}" =~ ^[0-9]+$ ]] && iconCacheName="macos-${majorDDM}"

    if waitForIconNetworkReachability "${macOSIconURL}"; then
        if [[ "${overlayIsRemote}" == "YES" ]]; then
            info "Overlay icon appears to be a remote URL; downloading with curl"
            downloadBrandingIcon "${overlayIconURL}" "${overlayDownloadPath}" &
            overlayDownloadPid=$!
        fi
        downloadBrandingIcon "${macOSIconURL}" "${iconDownloadPath}" &
        iconDownloadPid=$!
    else
        warning "Network is not reachable after 5 seconds; skipping icon downloads and using local fallbacks"
    fi

    if [[ "${overlayIsRemote}" == "YES" ]]; then
        if [[ -n "${overlayDownloadPid}" ]] && wait "${overlayDownloadPid}" && isImageFile "${overlayDownloadPath}"; then
            overlayicon="${overlayDownloadPath}"
            info "Successfully downloaded overlay icon"
            storeBrandingIconInCache "${overlayDownloadPath}" "${overlayCacheName}"
        else
            [[ -n "${overlayDownloadPid}" ]] && error "Failed to download overlay icon from '${overlayIconURL}'$( brandingIconDownloadFailureDetail "${overlayDownloadPath}" )"
            if restoreBrandingIconFromCache "${overlayCacheName}" "${overlayDownloadPath}"; then
                overlayicon="${overlayDownloadPath}"
                notice "Using cached overlay icon 'dor-icon-${overlayCacheName}.png'"
            else
                notice "No cached overlay icon available; showing the dialog without an overlay icon"
            fi
        fi
    fi

    if [[ -n "${iconDownloadPid}" ]] && wait "${iconDownloadPid}" && isImageFile "${iconDownloadPath}"; then
        icon="${iconDownloadPath}"
        info "Successfully downloaded macOS icon"
        storeBrandingIconInCache "${iconDownloadPath}" "${iconCacheName}"
    else
        [[ -n "${iconDownloadPid}" ]] && error "Failed to download icon from '${macOSIconURL}'$( brandingIconDownloadFailureDetail "${iconDownloadPath}" )"
        if restoreBrandingIconFromCache "${iconCacheName}" "${iconDownloadPath}"; then
            icon="${iconDownloadPath}"
            notice "Using cached macOS icon 'dor-icon-${iconCacheName}.png'"
        elif [[ -d "${softwareUpdateAppPath}" ]]; then
            icon="${softwareUpdateAppPath}"
            notice "No cached macOS icon available; using '${softwareUpdateAppPath}'"
        else
            icon="/System/Library/CoreServices/Finder.app"
            notice "No cached macOS icon or Software Update app available; using '${icon}'"
        fi
    fi

    # Swap icons if requested
    if [[ "${swapOverlayAndLogo}" == "YES" ]]; then
        if [[ -n "${overlayicon}" ]]; then
            local tmp="$icon"
            icon="$overlayicon"
            overlayicon="$tmp"
        else
            info "SwapOverlayAndLogo is enabled, but no overlay icon is available; keeping the macOS icon as the primary icon"
        fi
    fi
}

function computeDynamicWarnings() {
    # Excessive uptime warning
    local allowedUptimeMinutes=$(( daysOfExcessiveUptimeWarning * 1440 ))
    if (( upTimeMin < allowedUptimeMinutes )); then
        excessiveUptimeWarningMessage=""
    fi

    # When restart workflow is suppressed for low uptime, avoid contradictory restart-oriented uptime warnings.
    if [[ "${pastDeadlineRestartSuppressedForUptime}" == "YES" ]]; then
        excessiveUptimeWarningMessage=""
    fi
    
    # Disk Space Warning
    local diskSpaceWarningState=""
    if [[ "${diskSpaceWarningThresholdMode}" == "percentage" ]]; then
        if [[ "${freePercentage}" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
            local belowThreshold=$(echo "${freePercentage} < ${legacyMinimumDiskFreePercentage}" | bc)
            [[ "${belowThreshold}" -ne 1 ]] && diskSpaceWarningMessage=""
            diskSpaceWarningState="${diskSpaceWarningMessage:+shown}"
            info "Disk space: ${freeSpace} free (${freePercentage}%); deprecated MinimumDiskFreePercentage threshold ${legacyMinimumDiskFreePercentage}%; warning ${diskSpaceWarningState:-suppressed}"
        else
            warning "freePercentage '${freePercentage}' is not numeric; suppressing disk-space warning logic."
            diskSpaceWarningMessage=""
        fi
    elif [[ "${freeBytes}" == <-> && "${freeSpace}" != "Unknown" ]]; then
        (( freeBytes >= minimumDiskFreeGB * 1000000000 )) && diskSpaceWarningMessage=""
        diskSpaceWarningState="${diskSpaceWarningMessage:+shown}"
        info "Disk space: ${freeSpace} free; MinimumDiskFreeGB threshold ${minimumDiskFreeGB} GB; warning ${diskSpaceWarningState:-suppressed}"
    else
        warning "freeBytes '${freeBytes}' is not numeric; suppressing disk-space warning logic."
        diskSpaceWarningMessage=""
    fi

    # Low Battery Warning (positive evidence only; messaging never gates restart workflows)
    resolveBatteryPowerState
    local batteryWarningState="suppressed"
    local batteryChargeDisplay="not present"
    if [[ "${batteryPercentage}" == <-> ]]; then
        batteryChargeDisplay="${batteryPercentage}%"
    elif [[ "${batteryInternalPresent}" == "YES" ]]; then
        batteryChargeDisplay="unreadable"
    fi

    if (( minimumBatteryPercentage == 0 )); then
        batteryWarningMessage=""
        batteryWarningState="disabled"
    elif [[ "${batteryPowerSource}" == "Battery Power" && "${batteryPercentage}" == <-> ]] && (( batteryPercentage < minimumBatteryPercentage )); then
        batteryWarningState="shown"
    else
        batteryWarningMessage=""
    fi
    notice "Battery: power source ${batteryPowerSource:-unknown}; internal battery ${batteryChargeDisplay}; MinimumBatteryPercentage threshold ${minimumBatteryPercentage}%; warning ${batteryWarningState}"
}

function resolveBatteryPowerState() {
    local pmsetOutput=""
    local pmsetLine=""

    batteryPowerSource=""
    batteryPercentage=""
    batteryInternalPresent="NO"

    pmsetOutput=$( /usr/bin/pmset -g ps 2>/dev/null )

    # Read the charge only from the internal battery line; a UPS line can also report a percentage
    for pmsetLine in "${(@f)pmsetOutput}"; do
        if [[ "${pmsetLine}" =~ "^Now drawing from '([^']+)'" ]]; then
            batteryPowerSource="${match[1]}"
        elif [[ "${pmsetLine}" == *"-InternalBattery-"* ]]; then
            batteryInternalPresent="YES"
            if [[ "${pmsetLine}" =~ '[[:space:]]([0-9]{1,3})%;' ]] && (( match[1] <= 100 )); then
                batteryPercentage="${match[1]}"
            fi
        fi
    done

    if [[ "${batteryInternalPresent}" == "YES" && -z "${batteryPercentage}" ]]; then
        warning "Internal battery detected, but its charge could not be read from 'pmset -g ps'; suppressing low-battery warning."
    fi
}

function resolveDiskSpaceWarningThreshold() {
    local legacyPlistKey="MinimumDiskFreePercentage"
    local legacyValue=""
    local legacySource=""
    local candidatePlist=""

    diskSpaceWarningThresholdMode="gb"
    legacyMinimumDiskFreePercentage=""

    # Deprecated in 5.1.0: honored only when MinimumDiskFreeGB is not set; remove in 6.0.0
    for candidatePlist in "${managedPreferencesPlist}.plist" "${localPreferencesPlist}.plist"; do
        [[ -f "${candidatePlist}" ]] || continue
        if legacyValue=$(/usr/libexec/PlistBuddy -c "Print :${legacyPlistKey}" "${candidatePlist}" 2>/dev/null); then
            legacySource="${candidatePlist}"
            break
        fi
    done

    [[ -z "${legacySource}" ]] && return

    if [[ "${preferenceExplicitlySet["minimumDiskFreeGB"]}" == "true" ]]; then
        warning "${legacyPlistKey} in '${legacySource}' is deprecated and ignored because MinimumDiskFreeGB is set."
    elif [[ "${legacyValue}" =~ ^[0-9]+$ ]] && (( legacyValue <= 100 )); then
        diskSpaceWarningThresholdMode="percentage"
        legacyMinimumDiskFreePercentage="${legacyValue}"
        warning "${legacyPlistKey} (${legacyValue}%) in '${legacySource}' is deprecated; honoring it because MinimumDiskFreeGB is not set. Replace it with MinimumDiskFreeGB before 6.0.0."
    else
        warning "Ignoring invalid deprecated ${legacyPlistKey} value '${legacyValue}' in '${legacySource}'; using MinimumDiskFreeGB threshold ${minimumDiskFreeGB} GB."
    fi
}

function computeUpdateStagingMessage() {
    if [[ "${hideStagedInfo}" == "YES" ]]; then
        updateReadyMessage=""
        return
    fi
    
    case "${updateStagingStatus}" in
        "Fully staged")
            updateReadyMessage="${stagedUpdateMessage}"
            ;;
        "Partially staged")
            updateReadyMessage="${partiallyStagedUpdateMessage}"
            ;;
        "Pending download"|"Not detected")
            updateReadyMessage="${pendingDownloadMessage}"
            ;;
        *)
            updateReadyMessage=""
            ;;
    esac
}

function markdownColorSafeText() {
    local text="${1}"

    # A literal bracket would end swiftDialog's :color[…] span early
    text="${text//\[/(}"
    text="${text//\]/)}"
    print -r -- "${text}"
}

function computeDeadlineEnforcementMessage() {
    local markdownColorMinimumVersion="3.0.0.4928"
    local deadlineDisplay="${ddmEnforcedInstallDateRelativeHumanReadable:-${ddmEnforcedInstallDateHumanReadable}}"
    local baseDeadlineEnforcementMessage=""
    local deadlineTemplateVariable="deadlineEnforcementMessageAbsolute"

    deadlineDisplay="$(trimSurroundingWhitespace "${deadlineDisplay}")"
    if [[ "${deadlineDisplay}" != "${ddmEnforcedInstallDateHumanReadable}" ]]; then
        deadlineTemplateVariable="deadlineEnforcementMessageRelative"
    fi

    dialogVersion="$("${dialogBinary}" -v 2>/dev/null)"

    if [[ -n "${dialogVersion}" ]] && is-at-least "${markdownColorMinimumVersion}" "${dialogVersion}"; then
        dialogSupportsMarkdownColor="YES"
        deadlineDisplay="$(markdownColorSafeText "${deadlineDisplay}")"
    else
        dialogSupportsMarkdownColor="NO"
    fi

    baseDeadlineEnforcementMessage="${(P)deadlineTemplateVariable}"
    baseDeadlineEnforcementMessage=${baseDeadlineEnforcementMessage//\{deadlineDisplay\}/${deadlineDisplay}}
    baseDeadlineEnforcementMessage=${baseDeadlineEnforcementMessage//\$\{titleMessageUpdateOrUpgrade\}/${titleMessageUpdateOrUpgrade}}
    baseDeadlineEnforcementMessage=${baseDeadlineEnforcementMessage//\$\{titleMessageUpdateOrUpgradeLower\}/${titleMessageUpdateOrUpgrade:l}}
    baseDeadlineEnforcementMessage=${baseDeadlineEnforcementMessage//\{titleMessageUpdateOrUpgrade\}/${titleMessageUpdateOrUpgrade}}
    baseDeadlineEnforcementMessage=${baseDeadlineEnforcementMessage//\{titleMessageUpdateOrUpgradeLower\}/${titleMessageUpdateOrUpgrade:l}}

    if [[ "${dialogSupportsMarkdownColor}" == "YES" ]]; then
        deadlineEnforcementMessage=":red[${baseDeadlineEnforcementMessage}]"
        info "swiftDialog ${dialogVersion} supports markdown color; rendering enforcement sentence in red."
    else
        deadlineEnforcementMessage="${baseDeadlineEnforcementMessage}"
        info "swiftDialog ${dialogVersion:-Unknown} does not support markdown color; rendering enforcement sentence without color."
    fi
}

function computeInfoboxHighlights() {
    infoboxDeadlineDisplay="${ddmEnforcedInstallDateRelativeHumanReadable:-${ddmEnforcedInstallDateHumanReadable:-${ddmVersionStringDeadlineHumanReadable}}}"
    infoboxDaysRemainingDisplay="${ddmVersionStringDaysRemainingDisplay:-${ddmVersionStringDaysRemaining}}"
    infoboxLastRestartDisplay="${uptimeHumanReadable}"
    local infoboxDeadlineEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"

    infoboxDeadlineDisplay="$(trimSurroundingWhitespace "${infoboxDeadlineDisplay}")"

    if [[ "${dialogSupportsMarkdownColor}" != "YES" ]]; then
        return
    fi

    local isDeadlineHighlighted="NO"

    if [[ -n "${infoboxDeadlineEpoch}" && "${infoboxDeadlineEpoch}" =~ ^[0-9]+$ ]] && (( infoboxDeadlineEpoch <= $(date +%s) )); then
        isDeadlineHighlighted="YES"
    fi

    if [[ "${infoboxDaysRemainingDisplay}" =~ ^-?[0-9]+$ ]] && (( infoboxDaysRemainingDisplay <= 0 )); then
        infoboxDaysRemainingDisplay=":red[${infoboxDaysRemainingDisplay}]"
        isDeadlineHighlighted="YES"
    fi

    if [[ "${isDeadlineHighlighted}" == "YES" ]]; then
        infoboxDeadlineDisplay=":red[$(markdownColorSafeText "${infoboxDeadlineDisplay}")]"
    fi

    if [[ "${pastDeadlineRestartSuppressedForUptime}" != "YES" ]] && (( upTimeMin >= (daysOfExcessiveUptimeWarning * 1440) )); then
        infoboxLastRestartDisplay=":red[${infoboxLastRestartDisplay}]"
    fi
}

function evaluatePastDeadlineState() {
    local nowEpochValue=$(date +%s)
    local daysPastDdmDeadline=0
    local isPastDdmDeadline="NO"
    local isPastDeadlineRestartThresholdMet="NO"
    local isPastDeadlineUptimeThresholdMet="NO"
    local isPastDeadlineEligible="NO"
    local deadlineReferenceEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"

    pastDeadlineRestartSuppressedForUptime="NO"

    if [[ -n "${deadlineReferenceEpoch}" && "${deadlineReferenceEpoch}" =~ ^[0-9]+$ ]] && (( deadlineReferenceEpoch <= nowEpochValue )); then
        isPastDdmDeadline="YES"
        daysPastDdmDeadline=$(( (nowEpochValue - deadlineReferenceEpoch) / 86400 ))
    fi

    if (( daysPastDdmDeadline >= daysPastDeadlineRestartWorkflow )); then
        isPastDeadlineRestartThresholdMet="YES"
    fi

    if (( upTimeMin >= pastDeadlineRestartMinimumUptimeMinutes )); then
        isPastDeadlineUptimeThresholdMet="YES"
    fi

    if [[ "${versionComparisonResult}" == "Update Required" && "${isPastDdmDeadline}" == "YES" && "${isPastDeadlineRestartThresholdMet}" == "YES" && "${pastDeadlineRestartBehavior}" != "Off" && "${isPastDeadlineUptimeThresholdMet}" == "YES" ]]; then
        isPastDeadlineEligible="YES"
    fi

    if [[ "${isPastDeadlineEligible}" == "YES" ]]; then
        pastDeadlineRestartEffective="${pastDeadlineRestartBehavior}"
        notice "Past Deadline mode '${pastDeadlineRestartEffective}' enabled (${daysPastDdmDeadline} day(s) past $(requirementLogLabel) deadline; threshold ${daysPastDeadlineRestartWorkflow} day(s); uptime ${upTimeMin} minute(s), minimum ${pastDeadlineRestartMinimumUptimeMinutes} minute(s))."
    else
        pastDeadlineRestartEffective="Off"
        if [[ "${versionComparisonResult}" == "Update Required" && "${isPastDdmDeadline}" == "YES" && "${isPastDeadlineRestartThresholdMet}" == "YES" && "${pastDeadlineRestartBehavior}" != "Off" && "${isPastDeadlineUptimeThresholdMet}" != "YES" ]]; then
            pastDeadlineRestartSuppressedForUptime="YES"
            notice "Past Deadline mode '${pastDeadlineRestartBehavior}' suppressed: uptime ${upTimeMin} minute(s) is below minimum ${pastDeadlineRestartMinimumUptimeMinutes} minute(s); continuing update/upgrade workflow."
        fi
    fi
}

function evaluateAggressiveModeState() {
    local nowEpochValue=$(date +%s)
    local deadlineReferenceEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"
    local isPastEffectiveDeadline="NO"

    aggressiveModeActive="NO"
    aggressiveModeKillSwitchDetected="NO"
    aggressiveModeHoursPastDeadline="0"

    if [[ -n "${deadlineReferenceEpoch}" && "${deadlineReferenceEpoch}" =~ ^[0-9]+$ ]] && (( deadlineReferenceEpoch <= nowEpochValue )); then
        isPastEffectiveDeadline="YES"
        aggressiveModeHoursPastDeadline=$(( (nowEpochValue - deadlineReferenceEpoch) / 3600 ))
    fi

    if [[ "${versionComparisonResult}" != "Update Required" || "${isPastEffectiveDeadline}" != "YES" ]]; then
        return
    fi

    if (( aggressiveModeHoursPastDeadline < aggressiveModePastDeadlineHours )); then
        notice "Aggressive mode not yet active (${aggressiveModeHoursPastDeadline} hour(s) past effective deadline; threshold ${aggressiveModePastDeadlineHours} hour(s))."
        return
    fi

    if [[ -e "${aggressiveModeKillSwitchPath}" ]]; then
        aggressiveModeKillSwitchDetected="YES"
        notice "Aggressive mode kill switch detected; falling back to non-aggressive reminder cadence for support assistance."
        return
    fi

    aggressiveModeActive="YES"
    notice "Aggressive mode active (${aggressiveModeHoursPastDeadline} hour(s) past effective deadline; threshold ${aggressiveModePastDeadlineHours} hour(s); frequency ${aggressiveModeFrequencyMinutes} minute(s))."
}

function isPastDeadlineForceMode() {
    [[ "${pastDeadlineRestartEffective}" == "Force" ]]
}

function isAggressiveModeActive() {
    [[ "${aggressiveModeActive}" == "YES" ]]
}

function applyPastDeadlineDialogOverrides() {
    if [[ "${pastDeadlineRestartEffective}" == "Off" ]]; then
        return
    fi

    action="restartConfirm"
    button2text=""
    infobuttontext=""
    # helpmessage=""
    # helpimage=""
    hideSecondaryButton="YES"

    if isPastDeadlineForceMode; then
        softwareUpdateButtonText="${restartNowButtonText}"
        button1text="${restartNowButtonText}"
        title="${pastDeadlineForceTitle}"
        message="${pastDeadlineForceMessage}"
    else
        softwareUpdateButtonText="${restartNowButtonText}"
        button1text="${restartNowButtonText}"
        title="${pastDeadlinePromptTitle}"
        message="${pastDeadlinePromptMessage}"
    fi

    # Restart-focused dialog mode intentionally suppresses extra warning blocks;
    # batteryWarningMessage stays because a restart does not charge the battery.
    excessiveUptimeWarningMessage=""
    diskSpaceWarningMessage=""
    updateReadyMessage=""
    deadlineEnforcementMessage=""
}

function applyAggressiveModeDialogOverrides() {
    isAggressiveModeActive || return 0
    isPastDeadlineForceMode && return 0

    blurscreen="--blurscreen"

    if [[ "${pastDeadlineRestartEffective}" != "Off" ]]; then
        return 0
    fi

    title="${aggressiveModeTitle}"
    message="${aggressiveModeMessage}"
}

function applyPreDeadlineThresholdDialogOverrides() {
    isPreDeadlineThresholdReminderMode || return 0
    [[ "${pastDeadlineRestartEffective}" == "Off" ]] || return 0

    title="${preDeadlineThresholdTitle}"
    message="${preDeadlineThresholdMessage}"
    computePreDeadlineThresholdMinutesRemaining
    notice "Applying ${preDeadlineThresholdMinutes}-minute pre-deadline threshold dialog copy (${preDeadlineThresholdMinutesRemaining:-${preDeadlineThresholdMinutes}} minute(s) remaining)."
}

function executeRestartAction() {
    local restartMode="${1:-Restart Confirm}"

    case "${restartMode}" in
        "Restart")
            if ( sleep 1; /sbin/shutdown -r now ) &; then
                notice "Restart command '${restartMode}' sent as root."
                return 0
            fi
            warning "Failed to invoke restart command '${restartMode}' as root."
            return 1
            ;;
        "Restart Confirm"|*)
            ;;
    esac

    if launchctl asuser "${loggedInUserID}" /usr/bin/sudo -u "${loggedInUser}" /usr/bin/osascript -e 'tell app "loginwindow" to «event aevtrrst»'; then
        notice "Restart command '${restartMode}' sent for ${loggedInUser}."
        return 0
    fi

    warning "Failed to invoke restart command '${restartMode}' for ${loggedInUser}."
    return 1
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Display Reminder Dialog
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function displayReminderDialog() {
    local dialogAutoRefreshMarkerPath=""
    local dialogAutoRefreshMarkerValue=""
    local dialogAutoRefreshMonitorPid=""
    local dialogAutoRefreshThresholdMinutes=""
    local dialogAutoRefreshTriggered="NO"
    local dialogPid=""

    additionalDialogOptions=("$@")
    ensureDialogRuntimeDirectory

    if [[ "${ddmResolverStatus}" == "fallback" ]]; then
        warning "Showing reminder from DDM Emergency Fallback because DDM update check returned status=${normalDDMResolverStatus}."
        warning "DDM Emergency Fallback contribution: updateRequired=YES; reminderDisplayed=YES; target=${ddmVersionString}; deadline=${ddmEnforcedInstallDate}"
    fi

    notice "Display Reminder Dialog to ${loggedInUser} with additional options: ${additionalDialogOptions}"

    dialogArgs=(
        --title "${title}"
        --message "${message}"
        --icon "${icon}"
        --iconsize 250
        --infobox "${infobox}"
        --button1text "${button1text}"
        --messagefont "size=14"
        --quitkey "k"
        --width 800
        --height 650
        --commandfile "${dialogRuntimeDirectory}/dialog.log"
        "${blurscreen}"
        "${additionalDialogOptions[@]}"
    )

    [[ -n "${overlayicon}" ]] && dialogArgs+=(--overlayicon "${overlayicon}")
    [[ -n "${button2text}" ]] && dialogArgs+=(--button2text "${button2text}")
    [[ "${hideSecondaryButton}" == "DISABLED" ]] && dialogArgs+=(--button2disabled)
    [[ -n "${infobuttontext}" ]] && dialogArgs+=(--infobuttontext "${infobuttontext}")
    [[ -n "${helpmessage}" ]] && dialogArgs+=(--helpmessage "${helpmessage}")
    [[ -n "${helpimage}" ]] && dialogArgs+=(--helpimage "${helpimage}")

    dialogAutoRefreshMarkerPath="$(/usr/bin/mktemp "${dialogRuntimeDirectory}/threshold-refresh.XXXXXX" 2>/dev/null || true)"
    if [[ -z "${dialogAutoRefreshMarkerPath}" ]]; then
        fatal "Unable to create threshold refresh marker in '${dialogRuntimeDirectory}'"
    fi

    "${dialogBinary}" "${dialogArgs[@]}" &
    dialogPid=$!
    activeDialogPid="${dialogPid}"

    if shouldAutoRefreshOpenDialogAtPreDeadlineThreshold; then
        monitorOpenDialogForPreDeadlineThreshold "${dialogPid}" "${dialogAutoRefreshMarkerPath}" &
        dialogAutoRefreshMonitorPid=$!
        activeDialogMonitorPid="${dialogAutoRefreshMonitorPid}"
    fi

    wait "${dialogPid}"
    returncode=$?

    if [[ -n "${dialogAutoRefreshMonitorPid}" ]]; then
        kill "${dialogAutoRefreshMonitorPid}" >/dev/null 2>&1 || true
        wait "${dialogAutoRefreshMonitorPid}" >/dev/null 2>&1 || true
    fi
    activeDialogMonitorPid=""
    activeDialogPid=""

    if [[ -s "${dialogAutoRefreshMarkerPath}" ]]; then
        dialogAutoRefreshTriggered="YES"
        dialogAutoRefreshMarkerValue="$(cat "${dialogAutoRefreshMarkerPath}" 2>/dev/null || true)"
        dialogAutoRefreshThresholdMinutes="${dialogAutoRefreshMarkerValue%%|*}"
    fi
    rm -f "${dialogAutoRefreshMarkerPath}" 2>/dev/null || true

    # A dialog left open past the aggressive-mode start must not schedule from stale run-start state
    if ! isAggressiveModeActive && ! isPastDeadlineForceMode; then
        evaluateAggressiveModeState
    fi

    if [[ "${dialogAutoRefreshTriggered}" == "YES" ]]; then
        notice "swiftDialog was closed automatically because the ${dialogAutoRefreshThresholdMinutes:-next}-minute pre-deadline threshold became due."
        handlePreDeadlineThresholdDialogAutoRefresh "${dialogAutoRefreshThresholdMinutes}"
        quitScript "0"
    fi

    info "Return Code: ${returncode}"

    # Aggressive mode keeps exact redisplay scheduling until compliance, including
    # the Open Software Update path. Quiet-period exact reschedules remain limited
    # to dismissal-style return codes in non-aggressive update flows.
    if isAggressiveModeActive && ! isPastDeadlineForceMode && ! isPreDeadlineThresholdReminderMode; then
        case ${returncode} in
            0|2|4|10)
                setNextReminderScheduleInSeconds "$(( aggressiveModeFrequencyMinutes * 60 ))" "Scheduled aggressive-mode redisplay after return code ${returncode}"
                ;;
        esac
    elif (( ${quietPeriodSeconds:-0} > 0 )) && ! isPastDeadlineForceMode && ! isPreDeadlineThresholdReminderMode; then
        case ${returncode} in
            2|4|10)
                setNextReminderScheduleForQuietOrThreshold "$(( $(date +%s) + quietPeriodSeconds ))" "Scheduled quiet-period redisplay after return code ${returncode}"
                ;;
        esac
    fi

    # Only user-interaction return codes confirm the threshold reminder was seen
    case ${returncode} in
        0|2|3|4|10)
            completePreDeadlineThresholdReminderDelivery
            ;;
        *)
            if isPreDeadlineThresholdReminderMode; then
                notice "Pre-deadline threshold ${preDeadlineThresholdMinutes}-minute reminder not marked delivered; return code ${returncode} is not a user interaction."
                # Retry only before the deadline; code 9 (SIGKILL) is a persistent block, not a transient failure
                local thresholdDeadlineEpoch="${ddmEnforcedInstallDateEpoch:-${deadlineEpoch}}"
                if [[ "${returncode}" != "9" && "${thresholdDeadlineEpoch}" =~ ^[0-9]+$ ]] && (( $(date +%s) + 60 < thresholdDeadlineEpoch )); then
                    setNextReminderScheduleInSeconds "60" "Pre-deadline threshold ${preDeadlineThresholdMinutes}-minute reminder retry after return code ${returncode}"
                fi
            fi
            ;;
    esac

    if isPastDeadlineForceMode; then
        while true; do
            case ${returncode} in
                0)
                    notice "${loggedInUser} clicked ${button1text}"
                    if executeRestartAction "Restart"; then
                        quitScript "0"
                    fi
                    ;;
                4)
                    isSystemInDarkWake && deferForceRestartForDarkWake "timer expiry"
                    notice "User allowed timer to expire; forcing restart."
                    if executeRestartAction "Restart"; then
                        quitScript "0"
                    fi
                    ;;
                *)
                    warning "Force mode active; return code '${returncode}' does not permit dismissal. Re-displaying restart dialog."
                    ;;
            esac

            sleep "${pastDeadlineForceRedisplayDelaySeconds}"
            isSystemInDarkWake && deferForceRestartForDarkWake "redisplay"
            "${dialogBinary}" "${dialogArgs[@]}"
            returncode=$?
            info "Return Code: ${returncode}"
        done
    fi

    case ${returncode} in

    0)  ## Process exit code 0 scenario here
        notice "${loggedInUser} clicked ${button1text}"
        case "${action}" in
            "restartConfirm")
                if executeRestartAction "Restart Confirm"; then
                    quitScript "0"
                else
                    quitScript "1"
                fi
                ;;
            *"systempreferences"*)
                notice "Opening Software Update for ${loggedInUser} to install macOS ${ddmVersionString:-unknown} (deadline ${ddmEnforcedInstallDateHumanReadable:-${ddmEnforcedInstallDate:-unknown}}; source=${ddmResolverSource:-unknown}; status=${normalDDMResolverStatus:-unknown})"
                launchctl asuser "${loggedInUserID}" /usr/bin/sudo -u "${loggedInUser}" /usr/bin/open "${action}"
                notice "Checking if System Settings is open …"
                local settingsLaunchWaitCount=0
                until osascript -e 'application "System Settings" is running' >/dev/null 2>&1; do
                    if (( ++settingsLaunchWaitCount > 60 )); then
                        warning "System Settings did not report running within 30 seconds; continuing without waiting."
                        break
                    fi
                    info "Pending System Settings launch …"
                    sleep 0.5
                done
                info "Telling System Settings to make a guest appearance …"
                launchctl asuser "${loggedInUserID}" /usr/bin/sudo -u "${loggedInUser}" /bin/zsh --no-rcs -c '
                timeout=10
                while ((timeout > 0)); do
                    if osascript -e "application \"System Settings\" is running" >/dev/null 2>&1; then
                        if osascript -e "tell application \"System Settings\" to activate" >/dev/null 2>&1; then
                            exit 0
                        fi
                    fi
                    sleep 0.5
                    ((timeout--))
                done
                exit 1
                '
                ;;
            *)
                launchctl asuser "${loggedInUserID}" /usr/bin/sudo -u "${loggedInUser}" /usr/bin/open "${action}"
                ;;
        esac
        quitScript "0"
        ;;

        2)  ## Process exit code 2 scenario here
            notice "${loggedInUser} clicked ${button2text}"
            quitScript "0"
            ;;

        3)  ## Process exit code 3 scenario here
            notice "${loggedInUser} clicked ${infobuttontext}"
            info "Disabling blurscreen, hiding dialog and opening KB article: ${infobuttontext}"
            echo "blurscreen: disable" >> "${dialogRuntimeDirectory}/dialog.log"
            echo "hide:" >> "${dialogRuntimeDirectory}/dialog.log"
            launchctl asuser "${loggedInUserID}" /usr/bin/sudo -u "${loggedInUser}" /usr/bin/open "${infobuttonaction}"

            # Only re-display the reminder dialog when we are within the "hide secondary button" window (i.e., close to the deadline)
            case "${hideSecondaryButton}" in
                "YES"|"DISABLED")
                    info "Within ${daysBeforeDeadlineHidingButton2} day(s) of deadline; waiting 61 seconds before re-showing dialog …"
                    sleep 61
                    blurscreen="--noblurscreen"
                    displayReminderDialog --ontop --moveable
                    ;;
                *)
                    info "Deadline is more than ${daysBeforeDeadlineHidingButton2} day(s) away; not re-showing dialog after ${loggedInUser} clicked ${infobuttontext}."
                    ;;
            esac
            ;;

        4)  ## Process exit code 4 scenario here
            notice "User allowed timer to expire"
            quitScript "0"
            ;;

        9)  ## dialogcli relays a signal number when Dialog is killed; 9 is SIGKILL, not a preference problem
            warning "swiftDialog exited with code 9; Dialog was killed (SIGKILL) before ${loggedInUser} could respond, usually by a code-signature or endpoint-security block. Next step: run 'codesign --verify --deep --strict \"/Library/Application Support/Dialog/Dialog.app\"' and check security or allowlisting tools for blocked swiftDialog launches."
            quitScript "${returncode}"
            ;;

        10) ## Process exit code 10 scenario here
            notice "User quit the dialog with keyboard shortcut"
            quitScript "0"
            ;;

        15) ## Externally terminated dialog; do not classify as user interaction
            notice "swiftDialog exited externally with code 15; not recording user interaction."
            quitScript "${returncode}"
            ;;

        20) ## Process exit code 20 scenario here
            notice "User had Do Not Disturb enabled"
            quitScript "0"
            ;;

        *)  ## Catch all processing
            notice "Something else happened; Exit code: ${returncode}"
            quitScript "${returncode}"
            ;;

    esac

}

function displayReminderDialogForMode() {
    if isPastDeadlineForceMode; then
        displayReminderDialog --ontop --timer "${pastDeadlineForceTimerSeconds}"
    else
        displayReminderDialog --ontop
    fi
}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Quit Script (thanks, @bartreadon!)
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function cleanupDialogRuntimeArtifacts() {
    terminateOwnedDialogProcesses

    # Remove this run's private icons, command file, and markers
    if [[ "${dialogRuntimeDirectory}" == /var/tmp/${organizationScriptName}.* && -d "${dialogRuntimeDirectory}" ]]; then
        rm -rf "${dialogRuntimeDirectory}"
    fi
    dialogRuntimeDirectory=""
    removeDorPidFile
}

function quitScript() {

    quitOut "Exiting …"

    if shouldManageDaemonScheduling && [[ "${nextReminderScheduleMode}" == "immediate" ]]; then
        cleanupDialogRuntimeArtifacts
        applyScheduledExitAction
    else
        applyScheduledExitAction
        cleanupDialogRuntimeArtifacts
    fi

    quitOut "Ticking away the moments that make up a dull day …"

    exit "${1}"

}



####################################################################################################
#
# Pre-flight Checks
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Client-side Logging
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

if [[ ! -f "${scriptLog}" ]]; then
    touch "${scriptLog}"
    if [[ -f "${scriptLog}" ]]; then
        preFlight "Created specified scriptLog: ${scriptLog}"
    else
        fatal "Unable to create specified scriptLog '${scriptLog}'; exiting.\n\n(Is this script running as 'root' ?)"
    fi
else
    # preFlight "Specified scriptLog '${scriptLog}' exists; writing log entries to it"
    if [[ -f "${scriptLog}" ]]; then
        logSize=$(stat -f%z "${scriptLog}" 2>/dev/null || echo "0")
        maxLogSize=$((10 * 1024 * 1024))  # 10MB
        
        if (( logSize > maxLogSize )); then
            preFlight "Log file exceeds ${maxLogSize} bytes; rotating"
            mv "${scriptLog}" "${scriptLog}.${currentTime}.old"
            touch "${scriptLog}"
            preFlight "Log file rotated; previous log saved as ${scriptLog}.${currentTime}.old"
        fi
    fi
fi



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Logging Preamble
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

preFlight "\n\n###\n# $humanReadableScriptName (${scriptVersion})\n# http://snelson.us/ddm\n###\n"
preFlight "Initiating …"
[[ -n "${diskSpaceQueryWarning}" ]] && warning "${diskSpaceQueryWarning}"
[[ -n "${diskSpaceQueryError}" ]] && error "${diskSpaceQueryError}"



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Confirm script is running as root
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

if [[ $(id -u) -ne 0 ]]; then
    fatal "No reminder shown: this script must be run as root. Next step: run it from your MDM or with 'sudo zsh <script>'."
fi

initializeDorPidFile
trap 'handleRuntimeTermination TERM' TERM
trap 'handleRuntimeTermination INT' INT
trap 'handleRuntimeTermination HUP' HUP



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Validate Logged-in System Accounts
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

preFlight "Check for Logged-in System Accounts …"
currentLoggedInUser

maxWait=120  # 2 minutes
counter=0
until [[ -n "${loggedInUser}" && "${loggedInUser}" != "loginwindow" && "${loggedInUser}" != "_mbsetupuser" && "${loggedInUser}" != "root" ]]; do
    if [[ "${counter}" -ge "${maxWait}" ]]; then
        fatal "No reminder shown: no user logged in at the console after ${maxWait} seconds. Next step: None; the next scheduled run retries once a user logs in."
    fi
    sleep 1
    ((counter++))
    currentLoggedInUser
    preFlight "Logged-in User Counter: ${counter} (console user: ${loggedInUser:-none})"
done

loggedInUserFullname=$( id -F "${loggedInUser}" )
loggedInUserFirstname=$( echo "$loggedInUserFullname" | sed -E 's/^.*, // ; s/([^ ]*).*/\1/' | sed 's/\(.\{25\}\).*/\1…/' | awk '{print ( $0 == toupper($0) ? toupper(substr($0,1,1))substr(tolower($0),2) : toupper(substr($0,1,1))substr($0,2) )}' )
loggedInUserID=$( id -u "${loggedInUser}" )
loggedInUserHomeDirectory=$( dscl . read "/Users/${loggedInUser}" NFSHomeDirectory | awk -F ' ' '{print $2}' )
preFlight "Current Logged-in User: ${loggedInUser}, ${loggedInUserFirstname}, ${loggedInUserID}"



####################################################################################################
#
# Apply / Validate Preference Overrides
#
####################################################################################################

loadPreferenceOverrides

validatePreferenceLoad
resolveDialogLanguage
initializeLocalizedRuntimeFields



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Complete
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

preFlight "Complete"



####################################################################################################
#
# Program
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Installed OS vs. DDM-enforced OS Comparison
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

installedOSvsDDMenforcedOS
evaluatePastDeadlineState
evaluateAggressiveModeState
resolveDuePreDeadlineThresholdReminder || true
reconcileUpdateTonightSuppressionState



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# If Update Required, Display Dialog Window (respecting Display Reminder threshold)
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

if [[ "${versionComparisonResult}" == "Update Required" ]]; then

    # -------------------------------------------------------------------------
    # Post-boot or declaration-change re-evaluation: reschedule only, unless a reminder is due now
    # -------------------------------------------------------------------------

    if [[ "${reevaluationRun}" == "YES" ]]; then
        if isPastDeadlineForceMode || isAggressiveModeActive || isPreDeadlineThresholdReminderMode; then
            notice "${reevaluationLabel} re-evaluation: reminder due now; continuing normal reminder flow."
        elif setNextReminderScheduleForReevaluation; then
            logNoReminder "${(L)reevaluationLabel} re-evaluation found no reminder due" "None; the next reminder appears at the scheduled time."
            quitScript "0"
        else
            notice "${reevaluationLabel} re-evaluation: stored schedule is now due; continuing normal reminder flow."
        fi
    fi

    # -------------------------------------------------------------------------
    # Deadline window and periodic reminder logic (thanks for the suggestion, @kristian!)
    # -------------------------------------------------------------------------

    quietPeriodSeconds=$(( quietPeriodMinutes * 60 ))
    periodicReminderDays="${outsideDisplayWindowPeriodicReminderDays}"
    periodicReminderSeconds=$(( periodicReminderDays * 86400 ))

    # Look for the most recent user interaction by Return Code
    # Return Code 0: User clicked Button 1 (Open Software Update)
    # Return Code 2: User clicked Button 2 (Remind Me Later)
    # Return Code 3: User clicked Info Button
    # Return Code 4: User allowed timer to expire
    # Return Code 10: User quit dialog with keyboard shortcut
    # These are the events that indicate the user consciously dismissed / acknowledged the dialog

    lastInteractionLineWithNumber=$(grep -n -E '\[INFO\].*Return Code: (0|2|3|4|10)' "${scriptLog}" | tail -1)
    lastInteractionLineNumber=$(echo "${lastInteractionLineWithNumber}" | cut -d: -f1)
    lastInteractionLine=$(echo "${lastInteractionLineWithNumber}" | cut -d: -f2-)
    lastInteraction=$(echo "${lastInteractionLine}" | sed -E 's/^[^:]+: ([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}).*/\1/')

    # Ignore restart-mode interactions so a post-reboot update/upgrade reminder is not suppressed.
    if [[ -n "${lastInteraction}" && -n "${lastInteractionLineNumber}" ]]; then
        restartRelatedPattern="forcing restart|Restart command 'Restart( Confirm)?'|Failed to invoke restart command 'Restart( Confirm)?'"
        restartRelatedAtLastInteraction=$(awk -v startLine="${lastInteractionLineNumber}" -v restartPattern="${restartRelatedPattern}" '
            NR <= startLine { next }
            /\[INFO\].*Return Code: (0|2|3|4|10)/ { exit }
            $0 ~ restartPattern { print; exit }
        ' "${scriptLog}")
        if [[ -n "${restartRelatedAtLastInteraction}" ]]; then
            notice "Most recent interaction was restart-related; excluding it from quiet-period suppression."
            lastInteraction=""
        fi
    fi

    if isPreDeadlineThresholdReminderMode; then
        notice "Pre-deadline threshold reminder active; bypassing day-window and periodic reminder suppression."
    elif (( ddmVersionStringDaysRemaining > daysBeforeDeadlineDisplayReminder )); then
        # Outside the deadline window; check if we should display initial/periodic reminder

        # Scope this check to the current DDM declaration; quiet-period suppression keeps using lastInteraction
        lastDeclarationInteraction="${lastInteraction}"
        lastDeclarationInteractionIgnored="NO"
        lastDeclarationChangeDetected="$(readReminderStateKey "LastDeclarationChangeDetected")"
        if [[ -n "${lastDeclarationChangeDetected}" ]]; then
            lastDeclarationChangeEpoch="$(epochFromScheduleTimestamp "${lastDeclarationChangeDetected}")"
            if [[ ! "${lastDeclarationChangeEpoch}" =~ ^[0-9]+$ ]]; then
                warning "Invalid LastDeclarationChangeDetected '${lastDeclarationChangeDetected}'; using all reminder interaction history."
            elif (( lastDeclarationChangeEpoch > $(date +%s) )); then
                # A future change time would ignore every interaction and show an initial reminder at each baseline slot
                warning "LastDeclarationChangeDetected '${lastDeclarationChangeDetected}' is in the future; using all reminder interaction history."
            elif [[ -n "${lastDeclarationInteraction}" ]]; then
                lastDeclarationInteractionEpoch=$( date -j -f "%Y-%m-%d %H:%M:%S" "${lastDeclarationInteraction}" +"%s" 2>/dev/null )
                if [[ "${lastDeclarationInteractionEpoch}" =~ ^[0-9]+$ ]] && (( lastDeclarationInteractionEpoch < lastDeclarationChangeEpoch )); then
                    notice "Ignoring reminder interaction from ${lastDeclarationInteraction}, before the current DDM declaration was detected (${lastDeclarationChangeDetected}); displaying initial reminder dialog"
                    lastDeclarationInteraction=""
                    lastDeclarationInteractionIgnored="YES"
                fi
            fi
        fi

        if [[ -z "${lastDeclarationInteraction}" ]]; then
            # No interaction history for the current declaration; display the initial reminder dialog
            [[ "${lastDeclarationInteractionIgnored}" == "YES" ]] || notice "No reminder interaction history found; displaying initial reminder dialog"
        elif (( periodicReminderDays <= 0 )); then
            setNextReminderScheduleForPendingThresholdOrBaseline "Deadline outside display window and periodic reminders disabled"
            logNoReminder "deadline is ${ddmVersionStringDaysRemaining} days away, beyond DaysBeforeDeadlineDisplayReminder (${daysBeforeDeadlineDisplayReminder}), and OutsideDisplayWindowPeriodicReminderDays is 0" "None; reminders start ${daysBeforeDeadlineDisplayReminder} days before the deadline."
            quitScript "0"
        else
            # Validate the extracted timestamp matches expected format
            if [[ "${lastDeclarationInteraction}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then
                nowEpoch=$(date +%s)
                lastEpoch=$( date -j -f "%Y-%m-%d %H:%M:%S" "${lastDeclarationInteraction}" +"%s" 2>/dev/null )
                if [[ -n "${lastEpoch}" ]]; then
                    delta=$(( nowEpoch - lastEpoch ))
                    if (( delta >= periodicReminderSeconds )); then
                        # Last interaction was 28+ days ago; display periodic reminder
                        daysAgo=$(( delta / 86400 ))
                        notice "Last reminder interaction was ${daysAgo} day(s) ago; displaying periodic reminder dialog"
                    else
                        # Last interaction was within 28 days; skip
                        daysAgo=$(( delta / 86400 ))
                        setNextReminderScheduleForPendingThresholdOrBaseline "Deadline outside display window and periodic reminder not due"
                        logNoReminder "deadline is ${ddmVersionStringDaysRemaining} days away, beyond DaysBeforeDeadlineDisplayReminder (${daysBeforeDeadlineDisplayReminder}), and the last reminder was ${daysAgo} day(s) ago" "None; the next reminder appears after ${periodicReminderDays} day(s) (OutsideDisplayWindowPeriodicReminderDays) or ${daysBeforeDeadlineDisplayReminder} days before the deadline."
                        quitScript "0"
                    fi
                else
                    info "Could not parse last interaction timestamp; proceeding with display"
                fi
            else
                info "Last interaction timestamp format invalid; proceeding with display"
            fi
        fi
    else
        notice "Within ${daysBeforeDeadlineDisplayReminder}-day reminder window; proceeding …"
    fi

    # -------------------------------------------------------------------------
    # Update Tonight: suppress normal reminders through local midnight
    # -------------------------------------------------------------------------

    if detectUpdateTonightScheduled; then
        if isPastDeadlineForceMode; then
            notice "Past Deadline Force mode active; bypassing Update Tonight suppression."
        elif isAggressiveModeActive; then
            notice "Aggressive mode active; bypassing Update Tonight suppression."
        elif isPreDeadlineThresholdReminderMode; then
            notice "Pre-deadline threshold reminder active; bypassing Update Tonight suppression."
        elif evaluateUpdateTonightSuppression; then
            # Resume at the first baseline slot after midnight; expiration itself never forces a dialog
            updateTonightNextReminderEpoch="$(resolveNextBaselineReminderEpoch "$(( updateTonightNextMidnightEpoch - 1 ))")"
            if [[ -n "${updateTonightNextReminderEpoch}" ]]; then
                setNextReminderScheduleForQuietOrThreshold "${updateTonightNextReminderEpoch}" "Update Tonight suppression through local midnight; next baseline reminder"
            else
                warning "Unable to resolve first baseline reminder after local midnight; falling back to baseline scheduling."
                setNextReminderScheduleBaseline "Update Tonight suppression baseline fallback"
            fi
            logNoReminder "${loggedInUser} scheduled Update Tonight for macOS ${ddmVersionString}" "None; reminders resume after local midnight if the update has not installed."
            quitScript "0"
        else
            clearUpdateTonightSuppressionState "cleared; suppression is not eligible"
        fi
    else
        clearUpdateTonightSuppressionState "cleared; Update Tonight scheduling evidence is no longer current"
    fi

    # -------------------------------------------------------------------------
    # Short quiet period: skip dialog if user interacted very recently
    # -------------------------------------------------------------------------

    if isPastDeadlineForceMode; then
        notice "Past Deadline Force mode active; bypassing quiet-period suppression."
    elif isAggressiveModeActive; then
        notice "Aggressive mode active; bypassing quiet-period suppression."
    elif isPreDeadlineThresholdReminderMode; then
        notice "Pre-deadline threshold reminder active; bypassing quiet-period suppression."
    elif (( quietPeriodSeconds <= 0 )); then
        notice "QuietPeriodMinutes is 0; quiet-period suppression disabled."
    else
        if [[ -n "${lastInteraction}" ]]; then
            # Validate the extracted timestamp matches expected format
            if [[ "${lastInteraction}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then
                nowEpoch=$(date +%s)
                lastEpoch=$( date -j -f "%Y-%m-%d %H:%M:%S" "${lastInteraction}" +"%s" 2>/dev/null )
                if [[ -n "${lastEpoch}" ]]; then
                    delta=$(( nowEpoch - lastEpoch ))
                    if (( delta < quietPeriodSeconds )); then
                        minutesAgo=$(( delta / 60 ))
                        setNextReminderScheduleForQuietOrThreshold "$(( lastEpoch + quietPeriodSeconds ))" "Quiet period remains active from recent reminder interaction"
                        logNoReminder "${loggedInUser} responded to a reminder ${minutesAgo} minute(s) ago (QuietPeriodMinutes: ${quietPeriodMinutes})" "None; the next reminder appears after the quiet period."
                        quitScript "0"
                    fi
                fi
            fi
        fi
    fi



    # -------------------------------------------------------------------------
    # Confirm the currently logged-in user is “available” to be reminded
    # -------------------------------------------------------------------------

    if isPastDeadlineForceMode; then
        notice "Past Deadline Force mode active; bypassing meeting-delay checks."
    else
        if [[ "${ddmVersionStringDaysRemaining}" -gt 1 ]]; then
            if checkUserDisplaySleepAssertions; then
                notice "No active Display Sleep Assertions detected; proceeding …"
            else
                logNoReminder "${loggedInUser} is still presenting or in a meeting after ${meetingDelay} minute(s) (MeetingDelay)" "None; the next scheduled run tries again."
                quitScript "0"
            fi
        else
            info "Deadline is within 36 hours; ignoring ${loggedInUser}'s Display Sleep Assertions; proceeding …"
        fi
    fi


    # -------------------------------------------------------------------------
    # Random pause depending on launch context (hourly vs login)
    # -------------------------------------------------------------------------

    if [[ "${launchSource}" == "starter" ]]; then
        notice "Starter launch detected; skipping randomized pause to honor exact scheduled reminder time."
    else
        currentHour=$(( $(date +%H) ))
        currentMinute=$(( $(date +%M) ))

        if (( currentHour == 8 || currentHour == 16 )) && (( currentMinute == 0 )); then
            notice "Daily Trigger Pause: Random 0 to 20 minutes"
            sleepSeconds=$(( RANDOM % 1200 ))
        else
            notice "Login Trigger Pause: Random 30 to 90 seconds"
            sleepSeconds=$(( 30 + RANDOM % 61 ))
        fi

        if (( sleepSeconds >= 60 )); then
            (( pauseMinutes = sleepSeconds / 60 ))
            (( pauseSeconds = sleepSeconds % 60 ))
            if (( pauseSeconds == 0 )); then
                humanReadablePause="${pauseMinutes} minute(s)"
            else
                humanReadablePause="${pauseMinutes} minute(s), ${pauseSeconds} second(s)"
            fi
        else
            humanReadablePause="${sleepSeconds} second(s)"
        fi

        # Skip sleep pause for beta / RC builds
        if [[ "${scriptVersion}" =~ [a-zA-Z] ]]; then
            notice "Beta / RC build detected (${scriptVersion}); skipping pause"
        else
            info "Pausing for ${humanReadablePause} …"
            sleep "${sleepSeconds}"
        fi
    fi



    # -------------------------------------------------------------------------
    # Maintenance DarkWake: nobody can see the dialog; retry on the next heartbeat
    # -------------------------------------------------------------------------

    if isSystemInDarkWake; then
        setNextReminderScheduleInSeconds "60" "DarkWake deferral; retry on next heartbeat"
        logNoReminder "the Mac is in a Maintenance DarkWake (system capabilities: ${systemCapabilities})" "None; the first heartbeat after a full wake shows the reminder." "notice"
        quitScript "0"
    fi



    # -------------------------------------------------------------------------
    # Continue with normal processing
    # -------------------------------------------------------------------------

    if ! isPastDeadlineForceMode; then
        setNextReminderScheduleForPendingThresholdOrBaseline "Scheduled after reminder display"
    fi

    updateRequiredVariables
    displayReminderDialogForMode

else

    notice "Version Comparison Result: ${versionComparisonResult}"
    if [[ -n "${noReminderReason}" ]]; then
        logNoReminder "${noReminderReason}" "${noReminderNextStep}" "${noReminderLevel}"
    else
        logNoReminder "no macOS update required (${versionComparisonResult:-unknown})" "None." "notice"
    fi

fi



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Exit
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

quitScript "0"

ENDOFSCRIPT
) > "${dormTemporaryPath}"

    installRuntimeScriptAtomically "${dormTemporaryPath}" "${dormScriptPath}"

    logComment "${humanReadableScriptName} script created"

}

function escapeSedReplacement() {
    local replacementValue="${1}"

    replacementValue="${replacementValue//\\/\\\\}"
    replacementValue="${replacementValue//&/\\&}"
    replacementValue="${replacementValue//|/\\|}"

    print -r -- "${replacementValue}"
}

function createDorStarterScript() {

    local escapedScriptVersion="$(escapeSedReplacement "${scriptVersion}")"
    local escapedScriptLog="$(escapeSedReplacement "${scriptLog}")"
    local escapedMainScriptPath="$(escapeSedReplacement "${dormScriptPath}")"
    local escapedStatePlistPath="$(escapeSedReplacement "${dorStatePlistPath}")"
    local escapedPidFilePath="$(escapeSedReplacement "${dorPidFilePath}")"
    local dorStarterTemporaryPath=""

    notice "Create 'dor-starter' script: ${dorStarterPath}"

    dorStarterTemporaryPath="$(/usr/bin/mktemp "${dorStarterPath}.tmp.XXXXXX" 2>/dev/null)"
    if [[ -z "${dorStarterTemporaryPath}" || ! -f "${dorStarterTemporaryPath}" ]]; then
        fatal "Unable to create temporary starter beside '${dorStarterPath}'."
    fi

(
cat <<'ENDOFSTARTER'
#!/bin/zsh --no-rcs

export PATH=/usr/bin:/bin:/usr/sbin:/sbin

scriptVersion="__SCRIPT_VERSION__"
scriptLog="__SCRIPT_LOG__"
mainScriptPath="__MAIN_SCRIPT_PATH__"
statePlistPath="__STATE_PLIST_PATH__"
pidFilePath="__PID_FILE_PATH__"
plistBuddyPath="/usr/libexec/PlistBuddy"
ddmStatePersistencePlistPath="/var/db/softwareupdate/SoftwareUpdateDDMStatePersistence.plist"

function updateScriptLog() {
    echo "dor (${scriptVersion}): $( date +%Y-%m-%d\ %H:%M:%S ) - ${1}" >> "${scriptLog}"
}

function notice()  { updateScriptLog "[NOTICE]          ${1}"; }
function warning() { updateScriptLog "[WARNING]         ${1}"; }
function error()   { updateScriptLog "[ERROR]           ${1}"; }

function requirePlistBuddy() {
    if [[ ! -x "${plistBuddyPath}" ]]; then
        error "Missing required PlistBuddy binary: ${plistBuddyPath}; scheduler state cannot be trusted."
        exit 1
    fi
}

function createEmptyStatePlist() {
    local createStatus=""

    cat > "${statePlistPath}" <<'ENDOFPLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
</dict>
</plist>
ENDOFPLIST
    createStatus="${?}"

    if (( createStatus != 0 )); then
        error "Unable to create scheduler state plist '${statePlistPath}'."
        return 1
    fi

    chown root:wheel "${statePlistPath}" 2>/dev/null || true
    chmod 644 "${statePlistPath}" 2>/dev/null || true

    if ! "${plistBuddyPath}" -c "Print" "${statePlistPath}" >/dev/null 2>&1; then
        error "Created scheduler state plist '${statePlistPath}' is not readable."
        return 1
    fi
}

function ensureStatePlist() {
    local invalidStatePlistPath=""

    mkdir -p "${statePlistPath:h}"
    chown root:wheel "${statePlistPath:h}" 2>/dev/null || true
    chmod 755 "${statePlistPath:h}" 2>/dev/null || true

    if [[ ! -f "${statePlistPath}" ]]; then
        createEmptyStatePlist || return 1
    elif ! "${plistBuddyPath}" -c "Print" "${statePlistPath}" >/dev/null 2>&1; then
        invalidStatePlistPath="${statePlistPath}.invalid.$(date '+%Y%m%d%H%M%S')"
        warning "Unreadable scheduler state plist '${statePlistPath}'; recreating empty state."
        if mv "${statePlistPath}" "${invalidStatePlistPath}" 2>/dev/null; then
            warning "Moved unreadable scheduler state plist to '${invalidStatePlistPath}'."
        else
            warning "Unable to quarantine unreadable scheduler state plist '${statePlistPath}'; replacing in place."
        fi
        createEmptyStatePlist || return 1
    fi

    chown root:wheel "${statePlistPath}" 2>/dev/null || true
    chmod 644 "${statePlistPath}" 2>/dev/null || true

    "${plistBuddyPath}" -c "Print" "${statePlistPath}" >/dev/null 2>&1
}

function writeStateValue() {
    local key="${1}"
    local value="${2}"
    local storedValue=""

    ensureStatePlist || return 1

    if "${plistBuddyPath}" -c "Print :${key}" "${statePlistPath}" >/dev/null 2>&1; then
        if ! "${plistBuddyPath}" -c "Set :${key} ${value}" "${statePlistPath}" >/dev/null 2>&1; then
            error "Unable to set scheduler state key '${key}' in '${statePlistPath}'."
            return 1
        fi
    else
        if ! "${plistBuddyPath}" -c "Add :${key} string ${value}" "${statePlistPath}" >/dev/null 2>&1; then
            error "Unable to add scheduler state key '${key}' in '${statePlistPath}'."
            return 1
        fi
    fi

    # PlistBuddy exits 0 even when it cannot save the plist (for example, a uchg flag); confirm the stored value
    if ! storedValue="$( "${plistBuddyPath}" -c "Print :${key}" "${statePlistPath}" 2>/dev/null )" || [[ "${storedValue}" != "${value}" ]]; then
        error "Unable to save scheduler state key '${key}' in '${statePlistPath}'."
        return 1
    fi
}

function readStateValue() {
    local key="${1}"
    local stateValue=""

    ensureStatePlist || return 1

    # PlistBuddy prints "File Doesn't Exist, Will Create: …" on stdout when the plist vanishes; keep output only from a successful read
    if stateValue="$( "${plistBuddyPath}" -c "Print :${key}" "${statePlistPath}" 2>/dev/null )"; then
        print -r -- "${stateValue}"
    fi
}

function epochFromScheduleTimestamp() {
    local scheduleTimestamp="${1}"
    local scheduleEpoch=""

    scheduleEpoch=$(date -j -f "%Y-%m-%d:%H:%M:%S" "${scheduleTimestamp}" "+%s" 2>/dev/null)
    echo "${scheduleEpoch}"
}

function consoleUserReady() {
    # Same source as the main script's currentLoggedInUser; /dev/console ownership changes seconds earlier during login
    consoleUser="$( echo "show State:/Users/ConsoleUser" | scutil 2>/dev/null | awk '/Name :/ { print $3; exit }' )"
    [[ -n "${consoleUser}" && "${consoleUser}" != "loginwindow" && "${consoleUser}" != "_mbsetupuser" && "${consoleUser}" != "root" ]]
}

function currentDeclarationFingerprint() {
    local persistenceOutput=""
    local persistenceLine=""
    local trimmedLine=""
    local dictionaryDepth=0
    local insideDeclarations="NO"
    local targetOSVersion=""
    local targetLocalDateTime=""
    local -a declarationSignatures=()

    declarationFingerprint=""

    # Same signature as the main script's loadDDMStatePersistenceSignatures: TargetOSVersion|<TargetLocalDateTime digits>
    [[ -r "${ddmStatePersistencePlistPath}" ]] || return 1
    persistenceOutput="$( "${plistBuddyPath}" -c "Print :SUCorePersistedStatePolicyFields" "${ddmStatePersistencePlistPath}" 2>/dev/null )" || return 1

    for persistenceLine in "${(@f)persistenceOutput}"; do
        trimmedLine="${persistenceLine#"${persistenceLine%%[![:space:]]*}"}"

        case "${trimmedLine}" in
            *"Dict {"|*"Array {")
                dictionaryDepth=$(( dictionaryDepth + 1 ))
                if (( dictionaryDepth == 2 )); then
                    insideDeclarations="NO"
                    [[ "${trimmedLine}" == "Declarations = Dict {" ]] && insideDeclarations="YES"
                elif (( dictionaryDepth == 3 )); then
                    targetOSVersion=""
                    targetLocalDateTime=""
                fi
                ;;
            "}")
                if [[ "${insideDeclarations}" == "YES" ]] && (( dictionaryDepth == 3 )) && [[ -n "${targetOSVersion}" && -n "${targetLocalDateTime}" ]]; then
                    declarationSignatures+=( "${targetOSVersion}|${targetLocalDateTime//[^0-9]/}" )
                fi
                (( dictionaryDepth == 2 )) && insideDeclarations="NO"
                dictionaryDepth=$(( dictionaryDepth - 1 ))
                ;;
            "TargetOSVersion = "*)
                [[ "${insideDeclarations}" == "YES" ]] && (( dictionaryDepth == 3 )) && targetOSVersion="${trimmedLine#TargetOSVersion = }"
                ;;
            "TargetLocalDateTime = "*)
                [[ "${insideDeclarations}" == "YES" ]] && (( dictionaryDepth == 3 )) && targetLocalDateTime="${trimmedLine#TargetLocalDateTime = }"
                ;;
        esac
    done

    # Zero active declarations is a real state (hash of empty input), distinct from an unreadable plist
    declarationFingerprint="$( md5 -q -s "${(j:;:)${(ou)declarationSignatures[@]}}" 2>/dev/null )"
    [[ "${declarationFingerprint}" =~ ^[0-9a-f]{32}$ ]]
}

function declarationFingerprintChanged() {
    local storedDeclarationFingerprint=""

    # A missing stored fingerprint is seeded by the next launch, not treated as a change
    [[ "${declarationFingerprintReady}" == "YES" ]] || return 1
    storedDeclarationFingerprint="$(readStateValue "LastDeclarationFingerprint")"
    [[ -n "${storedDeclarationFingerprint}" && "${storedDeclarationFingerprint}" != "${declarationFingerprint}" ]]
}

function declarationChangeDetected() {
    declarationFingerprintChanged || return 1
    consoleUserReady
}

function pidFileNamesActiveMainScript() {
    local pidFileEpoch=""
    local recordedPid=""
    local processCommand=""

    stalePidReason=""

    # A PID file from before this boot can name an unrelated process that reused the PID
    if [[ "${bootEpoch}" =~ ^[0-9]+$ ]]; then
        pidFileEpoch="$(stat -f %m "${pidFilePath}" 2>/dev/null)"
        if [[ ! "${pidFileEpoch}" =~ ^[0-9]+$ ]]; then
            stalePidReason="modification time unreadable"
            return 1
        elif (( pidFileEpoch < bootEpoch )); then
            stalePidReason="written before the current boot"
            return 1
        fi
    fi

    recordedPid="$(head -n 1 "${pidFilePath}" 2>/dev/null | tr -d '[:space:]')"
    if [[ ! "${recordedPid}" =~ ^[0-9]+$ ]] || (( recordedPid <= 1 )); then
        stalePidReason="no valid PID"
        return 1
    fi

    processCommand="$(ps -p "${recordedPid}" -o command= 2>/dev/null || true)"
    if [[ -z "${processCommand}" ]]; then
        stalePidReason="PID ${recordedPid} is not running"
        return 1
    elif [[ "${processCommand}" != *"${mainScriptPath}"* ]]; then
        stalePidReason="PID ${recordedPid} is not '${mainScriptPath}'"
        return 1
    fi
}

function systemInDarkWake() {
    # DarkWake omits the Graphics capability; unrecognized output fails open so the main script still launches
    systemCapabilities="$( /usr/bin/pmset -g systemstate 2>/dev/null | /usr/bin/awk -F 'are:' '/^Current System Capabilities are:/ { gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2; exit }' )"

    [[ " ${systemCapabilities} " == *" CPU "* && " ${systemCapabilities} " != *" Graphics "* ]]
}

if [[ ! -x "${mainScriptPath}" ]]; then
    error "Missing deployed main script: ${mainScriptPath}"
    exit 1
fi

requirePlistBuddy

bootEpoch="$( sysctl kern.boottime 2>/dev/null | awk -F'[ |,]' '{print $5}' )"

if [[ -f "${pidFilePath}" ]]; then
    if pidFileNamesActiveMainScript; then
        exit 0
    fi

    warning "Removing stale PID file '${pidFilePath}' (${stalePidReason})."
    rm -f "${pidFilePath}" 2>/dev/null || true
fi

nextScheduledReminder="$(readStateValue "NextScheduledReminder")"
stateReadStatus="${?}"
if (( stateReadStatus != 0 )); then
    error "Unable to read scheduler state; not launching main script."
    exit 1
fi

if [[ "${nextScheduledReminder:l}" == "false" ]]; then
    exit 0
fi

launchReason="scheduled"
postBootReevaluationReady="NO"
[[ "${bootEpoch}" =~ ^[0-9]+$ ]] && consoleUserReady && postBootReevaluationReady="YES"
postBootConsoleUserMarker="${bootEpoch}:${consoleUser}"
postBootConsoleUserConfirmationPending="NO"

# An unreadable or unrecognized persistence plist leaves the stored fingerprint untouched
declarationFingerprintReady="NO"
currentDeclarationFingerprint && declarationFingerprintReady="YES"

if [[ -n "${nextScheduledReminder}" ]]; then
    nextScheduledReminderEpoch="$(epochFromScheduleTimestamp "${nextScheduledReminder}")"
    if [[ -n "${nextScheduledReminderEpoch}" ]]; then
        nowEpoch="$(date +%s)"
        if (( nextScheduledReminderEpoch > nowEpoch )); then
            # macOS may re-pad a past-due deadline at login; re-evaluate once per boot after a user logs in
            if [[ "${postBootReevaluationReady}" == "YES" && "$(readStateValue "LastBootReevaluation")" != "${bootEpoch}" ]]; then
                # Require the same console user on two heartbeats so login (and managed preferences) can settle
                if [[ "$(readStateValue "PostBootConsoleUserSeen")" == "${postBootConsoleUserMarker}" ]]; then
                    launchReason="postBoot"
                else
                    postBootConsoleUserConfirmationPending="YES"
                fi
            # A new or changed DDM declaration may set a deadline before the stored schedule
            elif declarationChangeDetected; then
                launchReason="declarationChange"
            else
                exit 0
            fi
        fi
    else
        warning "Invalid NextScheduledReminder '${nextScheduledReminder}'; launching main script now."
    fi
fi

# Leave scheduler state untouched so the due reminder (and any post-boot re-evaluation) runs after a full wake
if systemInDarkWake; then
    notice "DarkWake detected (system capabilities: ${systemCapabilities}); deferring reminder launch to the next heartbeat."
    exit 0
fi

if [[ "${postBootConsoleUserConfirmationPending}" == "YES" ]]; then
    if ! writeStateValue "PostBootConsoleUserSeen" "${postBootConsoleUserMarker}"; then
        error "Unable to update post-boot console-user state; not launching main script."
        exit 1
    fi
    notice "Console user '${consoleUser}' detected after boot; deferring post-boot re-evaluation one heartbeat so login can settle."
    exit 0
fi

if [[ "${postBootReevaluationReady}" == "YES" ]] && ! writeStateValue "LastBootReevaluation" "${bootEpoch}"; then
    error "Unable to update post-boot re-evaluation state; not launching main script."
    exit 1
fi

# Record the change time on every launch path so the main script can scope outside-window interaction history to the current declarations
declarationFingerprintWriteReady="${declarationFingerprintReady}"
if declarationFingerprintChanged; then
    declarationChangeTimestamp="$(date '+%Y-%m-%d:%H:%M:%S')"
    if ! writeStateValue "LastDeclarationChangeDetected" "${declarationChangeTimestamp}"; then
        # Leave the stored fingerprint stale so the next heartbeat retries the change time
        if [[ "${launchReason}" == "declarationChange" ]]; then
            error "Unable to record DDM declaration change time; not launching main script."
            exit 1
        fi
        warning "Unable to record DDM declaration change time; launching main script anyway."
        declarationFingerprintWriteReady="NO"
    elif [[ "${launchReason}" != "declarationChange" ]]; then
        notice "DDM declaration change recorded at ${declarationChangeTimestamp} (LastDeclarationChangeDetected)."
    fi
fi

# A declaration-change launch that cannot record its fingerprint would relaunch on every heartbeat
if [[ "${declarationFingerprintWriteReady}" == "YES" ]] && ! writeStateValue "LastDeclarationFingerprint" "${declarationFingerprint}"; then
    if [[ "${launchReason}" == "declarationChange" ]]; then
        error "Unable to update DDM declaration fingerprint state; not launching main script."
        exit 1
    fi
    warning "Unable to update DDM declaration fingerprint state; launching main script anyway."
fi

if ! writeStateValue "DaemonLastTriggered" "$(date '+%Y-%m-%d:%H:%M:%S')"; then
    error "Unable to update scheduler trigger state; not launching main script."
    exit 1
fi

if [[ "${launchReason}" == "postBoot" ]]; then
    notice "Starter launch after boot; re-evaluating deadline (NextScheduledReminder: ${nextScheduledReminder})."
elif [[ "${launchReason}" == "declarationChange" ]]; then
    notice "DDM declaration change detected; re-evaluating deadline (NextScheduledReminder: ${nextScheduledReminder})."
else
    notice "Heartbeat launch triggered '${mainScriptPath}'."
fi
DOR_LAUNCH_SOURCE="starter" DOR_LAUNCH_REASON="${launchReason}" "${mainScriptPath}" &
disown

exit 0
ENDOFSTARTER
) | sed \
    -e "s|__SCRIPT_VERSION__|${escapedScriptVersion}|g" \
    -e "s|__SCRIPT_LOG__|${escapedScriptLog}|g" \
    -e "s|__MAIN_SCRIPT_PATH__|${escapedMainScriptPath}|g" \
    -e "s|__STATE_PLIST_PATH__|${escapedStatePlistPath}|g" \
    -e "s|__PID_FILE_PATH__|${escapedPidFilePath}|g" \
    > "${dorStarterTemporaryPath}"

    installRuntimeScriptAtomically "${dorStarterTemporaryPath}" "${dorStarterPath}"

    logComment "dor-starter script created"

}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
#
# CREATE LAUNCHDAEMON
#
#   The following function creates the LaunchDaemon which executes the lightweight heartbeat
#   starter script. The starter checks runtime scheduling state and only launches the main
#   reminder script when a reminder is due.
#
#   NOTE: Leave a full return at the end of the content before the "ENDOFLAUNCHDAEMON" line.
#
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function createLaunchDaemon() {

    local bootstrapOutput=""
    local kickstartOutput=""
    local launchDaemonPermissions=""
    local launchDaemonTemporaryPath=""
    local plistValidationOutput=""
    local quarantineRemovalOutput=""

    notice "Create LaunchDaemon"

    logComment "Ensuring previous '${launchDaemonLabel}' definition is unloaded …"
    launchctl bootout system "${launchDaemonPath}" >/dev/null 2>&1 || true

    launchDaemonTemporaryPath="$(/usr/bin/mktemp "${launchDaemonPath}.tmp.XXXXXX" 2>/dev/null)"
    if [[ -z "${launchDaemonTemporaryPath}" || ! -f "${launchDaemonTemporaryPath}" ]]; then
        fatal "Unable to create temporary LaunchDaemon plist beside '${launchDaemonPath}'."
    fi

    logComment "Creating temporary LaunchDaemon plist '${launchDaemonTemporaryPath}' …"

    if ! cat > "${launchDaemonTemporaryPath}" <<ENDOFLAUNCHDAEMON
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${launchDaemonLabel}</string>
    <key>UserName</key>
    <string>root</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/zsh</string>
        <string>${dorStarterPath}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>AbandonProcessGroup</key>
    <true/>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <key>StartInterval</key>
    <integer>60</integer>
    <key>StandardErrorPath</key>
    <string>${scriptLog}</string>
    <key>StandardOutPath</key>
    <string>${scriptLog}</string>
</dict>
</plist>

ENDOFLAUNCHDAEMON
    then
        rm -f "${launchDaemonTemporaryPath}" 2>/dev/null || true
        fatal "Unable to write temporary LaunchDaemon plist '${launchDaemonTemporaryPath}'."
    fi

    if ! plistValidationOutput="$(/usr/bin/plutil -lint "${launchDaemonTemporaryPath}" 2>&1)"; then
        plistValidationOutput="${plistValidationOutput//$'\n'/; }"
        rm -f "${launchDaemonTemporaryPath}" 2>/dev/null || true
        fatal "LaunchDaemon plist validation failed: ${plistValidationOutput:-no plutil output}"
    fi
    logComment "${plistValidationOutput}"

    logComment "Setting permissions for temporary LaunchDaemon plist …"
    if ! chown root:wheel "${launchDaemonTemporaryPath}"; then
        rm -f "${launchDaemonTemporaryPath}" 2>/dev/null || true
        fatal "Unable to set root:wheel ownership on '${launchDaemonTemporaryPath}'."
    fi
    if ! chmod 644 "${launchDaemonTemporaryPath}"; then
        rm -f "${launchDaemonTemporaryPath}" 2>/dev/null || true
        fatal "Unable to set mode 0644 on '${launchDaemonTemporaryPath}'."
    fi

    launchDaemonPermissions="$(/usr/bin/stat -f '%Su:%Sg %Lp' "${launchDaemonTemporaryPath}" 2>/dev/null)"
    if [[ "${launchDaemonPermissions}" != "root:wheel 644" ]]; then
        rm -f "${launchDaemonTemporaryPath}" 2>/dev/null || true
        fatal "Unexpected LaunchDaemon ownership or mode '${launchDaemonPermissions:-unknown}'; expected 'root:wheel 644'."
    fi

    logComment "Atomically replacing '${launchDaemonPath}' …"
    if ! mv -f "${launchDaemonTemporaryPath}" "${launchDaemonPath}"; then
        rm -f "${launchDaemonTemporaryPath}" 2>/dev/null || true
        fatal "Unable to atomically replace LaunchDaemon plist '${launchDaemonPath}'."
    fi
    launchDaemonTemporaryPath=""

    if /usr/bin/xattr -p com.apple.quarantine "${launchDaemonPath}" >/dev/null 2>&1; then
        notice "Removing com.apple.quarantine from validated installer-generated LaunchDaemon plist"
        if ! quarantineRemovalOutput="$(/usr/bin/xattr -d com.apple.quarantine "${launchDaemonPath}" 2>&1)"; then
            quarantineRemovalOutput="${quarantineRemovalOutput//$'\n'/; }"
            fatal "Unable to remove com.apple.quarantine from '${launchDaemonPath}': ${quarantineRemovalOutput:-no xattr output}"
        fi
        if /usr/bin/xattr -p com.apple.quarantine "${launchDaemonPath}" >/dev/null 2>&1; then
            fatal "LaunchDaemon plist '${launchDaemonPath}' still carries com.apple.quarantine after targeted removal."
        fi
    else
        logComment "LaunchDaemon plist does not carry com.apple.quarantine"
    fi

    logComment "Loading '${launchDaemonLabel}' …"
    if ! bootstrapOutput="$(launchctl bootstrap system "${launchDaemonPath}" 2>&1)"; then
        bootstrapOutput="${bootstrapOutput//$'\n'/; }"
        fatal "launchctl bootstrap failed for '${launchDaemonLabel}': ${bootstrapOutput:-no launchctl output}"
    fi
    if [[ -n "${bootstrapOutput}" ]]; then
        bootstrapOutput="${bootstrapOutput//$'\n'/; }"
        logComment "launchctl bootstrap: ${bootstrapOutput}"
    fi

    if ! kickstartOutput="$(launchctl kickstart -k "system/${launchDaemonLabel}" 2>&1)"; then
        kickstartOutput="${kickstartOutput//$'\n'/; }"
        if launchctl print "system/${launchDaemonLabel}" >/dev/null 2>&1; then
            warning "launchctl kickstart failed, but '${launchDaemonLabel}' remains loaded: ${kickstartOutput:-no launchctl output}"
        else
            fatal "launchctl kickstart failed and '${launchDaemonLabel}' is not loaded: ${kickstartOutput:-no launchctl output}"
        fi
    fi

}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# LaunchDaemon Status
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function launchDaemonStatus() {

    local launchDaemonStatusOutput=""

    notice "LaunchDaemon Status"

    if launchDaemonStatusOutput="$(launchctl print "system/${launchDaemonLabel}" 2>&1)"; then
        logComment "${launchDaemonLabel} is loaded"
        return 0
    fi

    launchDaemonStatusOutput="${launchDaemonStatusOutput//$'\n'/; }"
    logComment "${launchDaemonLabel} is NOT loaded: ${launchDaemonStatusOutput:-no launchctl output}"
    return 1

}



####################################################################################################
#
# Pre-flight Checks
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Client-side Logging
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

if [[ ! -f "${scriptLog}" ]]; then
    touch "${scriptLog}"
    if [[ -f "${scriptLog}" ]]; then
        preFlight "Created specified scriptLog: ${scriptLog}"
    else
        fatal "Unable to create specified scriptLog '${scriptLog}'; exiting.\n\n(Is this script running as 'root' ?)"
    fi
else
    # preFlight "Specified scriptLog '${scriptLog}' exists; writing log entries to it"
    if [[ -f "${scriptLog}" ]]; then
        logSize=$(stat -f%z "${scriptLog}" 2>/dev/null || echo "0")
        maxLogSize=$((10 * 1024 * 1024))  # 10MB
        
        if (( logSize > maxLogSize )); then
            currentTime=$(date '+%Y-%m-%d-%H%M%S')
            preFlight "Log file exceeds ${maxLogSize} bytes; rotating"
            mv "${scriptLog}" "${scriptLog}.${currentTime}.old"
            touch "${scriptLog}"
            preFlight "Log file rotated; previous log saved as ${scriptLog}.${currentTime}.old"
        fi
    fi
fi



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Logging Preamble
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

preFlight "\n\n###\n# $humanReadableScriptName (${scriptVersion})\n# http://snelson.us/ddm\n#\n# Reset Configuration: ${resetConfiguration}\n###\n"
preFlight "Initiating …"



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Confirm script is running as root
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

if [[ $(id -u) -ne 0 ]]; then
    fatal "This script must be run as root; exiting."
fi



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Validate / install swiftDialog (Thanks big bunches, @acodega!)
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

function dialogInstall() {
    # Get the URL of the latest PKG From the Dialog GitHub repo
    dialogURL=$(curl -L --silent --fail --connect-timeout 10 --max-time 30 \
        "https://api.github.com/repos/swiftDialog/swiftDialog/releases/latest" \
        | awk -F '"' "/browser_download_url/ && /pkg\"/ { print \$4; exit }")
    
    # Validate URL was retrieved
    if [[ -z "${dialogURL}" ]]; then
        fatal "Failed to retrieve swiftDialog download URL from GitHub API"
    fi
    
    # Validate URL format
    if [[ ! "${dialogURL}" =~ ^https://github\.com/ ]]; then
        fatal "Invalid swiftDialog URL format: ${dialogURL}"
    fi

    # Expected Team ID of the downloaded PKG
    expectedDialogTeamID="PWA5E9TQ59"

    preFlight "Installing swiftDialog from ${dialogURL}..."

    # Create temporary working directory
    workDirectory=$( basename "$0" )
    tempDirectory=$( mktemp -d "/private/tmp/$workDirectory.XXXXXX" )

    # Download the installer package with timeouts
    if ! curl --location --silent --fail --connect-timeout 10 --max-time 60 \
             "$dialogURL" -o "$tempDirectory/Dialog.pkg"; then
        rm -Rf "$tempDirectory"
        fatal "Failed to download swiftDialog package"
    fi

    # Verify the download
    teamID=$(spctl -a -vv -t install "$tempDirectory/Dialog.pkg" 2>&1 | awk '/origin=/ {print $NF }' | tr -d '()')

    # Install the package if Team ID validates
    if [[ "$expectedDialogTeamID" == "$teamID" ]]; then

        if ! installer -pkg "$tempDirectory/Dialog.pkg" -target /; then
            rm -Rf "$tempDirectory"
            fatal "swiftDialog installer failed for ${dialogURL}"
        fi
        sleep 2

        # A failed upgrade can leave the previous binary in place; confirm the minimum version landed
        dialogVersion=$( "${dialogBinary}" --version 2>/dev/null )
        if [[ ! -x "${dialogBinary}" || -z "${dialogVersion}" ]] || ! is-at-least "${swiftDialogMinimumRequiredVersion}" "${dialogVersion}"; then
            rm -Rf "$tempDirectory"
            fatal "swiftDialog version '${dialogVersion:-unknown}' after install; swiftDialog ${swiftDialogMinimumRequiredVersion} or newer is required."
        fi
        preFlight "swiftDialog version ${dialogVersion} installed; proceeding..."

    else

        rm -Rf "$tempDirectory"

        # Display a so-called "simple" dialog in the console user's session if Team ID fails to validate
        consoleUser=$( stat -f%Su /dev/console 2>/dev/null )
        if [[ -n "${consoleUser}" && "${consoleUser}" != "root" && "${consoleUser}" != "loginwindow" && "${consoleUser}" != "_mbsetupuser" ]]; then
            launchctl asuser "$( id -u "${consoleUser}" )" /usr/bin/sudo -u "${consoleUser}" /usr/bin/osascript -e 'display dialog "Please advise your Support Representative of the following error:\r\r• Dialog Team ID verification failed\r\r" with title "DDM OS Reminder Error" buttons {"Close"} with icon caution giving up after 120' >/dev/null 2>&1
        fi
        fatal "swiftDialog Team ID verification failed; expected '${expectedDialogTeamID}', received '${teamID:-none}'."

    fi

    # Remove the temporary working directory when done
    rm -Rf "$tempDirectory"

}



function dialogCheck() {

    # Check for Dialog and install if not found
    if [[ ! -x "${dialogBinary}" ]]; then

        preFlight "swiftDialog not found; installing …"
        dialogInstall
        if [[ ! -x "${dialogBinary}" ]]; then
            fatal "swiftDialog still not found; are downloads from GitHub blocked on this Mac?"
        fi

    else

        dialogVersion=$( "${dialogBinary}" --version 2>/dev/null )
        if [[ -z "${dialogVersion}" ]] || ! is-at-least "${swiftDialogMinimumRequiredVersion}" "${dialogVersion}"; then
            
            preFlight "swiftDialog version '${dialogVersion:-unknown}' found but swiftDialog ${swiftDialogMinimumRequiredVersion} or newer is required; updating …"
            dialogInstall
            if [[ ! -x "${dialogBinary}" ]]; then
                fatal "Unable to update swiftDialog; are downloads from GitHub blocked on this Mac?"
            fi

        else

            preFlight "swiftDialog version ${dialogVersion} found; proceeding …"

        fi
    
    fi

}



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Pre-flight Check: Complete
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

preFlight "Complete!"



####################################################################################################
#
# Program
#
####################################################################################################

# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Validate / install swiftDialog
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

if [[ "${resetConfiguration}" != "Uninstall" ]]; then
    dialogCheck
fi



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Reset Configuration
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

resetConfiguration "${resetConfiguration}"



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# MDM Fallback Requirement Validation / Persistence
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

applyFallbackDeclarationParameters



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Script Validation / Creation
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

notice "Refreshing Script"

if [[ -f "${dormScriptPath}" ]]; then
    logComment "Replacing existing ${humanReadableScriptName} script '${dormScriptPath}'"
fi

createDDMOSReminderScript

notice "Refreshing Starter"

if [[ -f "${dorStarterPath}" ]]; then
    logComment "Replacing existing dor-starter script '${dorStarterPath}'"
fi

createDorStarterScript



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# LaunchDaemon Validation / Creation
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

notice "Refreshing LaunchDaemon"

if [[ -f "${launchDaemonPath}" ]]; then
    logComment "Replacing existing LaunchDaemon '${launchDaemonPath}'"
fi

createLaunchDaemon



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Status Checks
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

notice "Status Checks"

logComment "I/O pause …"
sleep 1.3

if ! launchDaemonStatus; then
    fatal "LaunchDaemon verification failed for '${launchDaemonLabel}'; deployment did not complete."
fi



# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #
# Exit
# # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # # #

quitOut "Completed ${reverseDomainNameNotation}.${organizationScriptName} LaunchDaemon"
quitOut "Monitor the client-side log via:"
quitOut "tail -f ${scriptLog}"

exit 0
