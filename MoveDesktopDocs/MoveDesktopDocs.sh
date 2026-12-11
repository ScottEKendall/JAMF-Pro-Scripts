#!/bin/zsh
#
# MoveDesktopDocs.sh
#
# Author: Scott Kendall
# Written: 02/02/2026
# Last Updated: 12/11/2026
#
# Script Purpose:
# Recover Desktop and Documents data from existing or
# orphaned macOS user home directories to /Users/Shared.
#
# Recovery includes file-content verification, macOS
# metadata validation, destination security checks,
# and controlled source cleanup.
#
# Version History:
#
# 1.0 - Initial release.
#
# 1.1 - Updated SwiftDialog window layout for macOS Tahoe
#       and SwiftDialog 3.0.
#
# 1.2 - Updated Jamf policy execution to use -event.
#       Optimized common functions and corrected defaults
#       configuration variable handling.
#
# 2.0 - Updated minimum SwiftDialog requirement to 3.1.0.
#       Added configurable banner subtitle, text color,
#       and padding through managed defaults.
#
# 3.0 - Major recovery and data-protection update.
#
#       Recovery Workflow:
#       - Redesigned Desktop and Documents recovery.
#       - Added source selection and confirmation dialogs.
#       - Added disk-space preflight validation.
#       - Added support for partially available source folders.
#       - Added detailed recovery progress and completion reporting.
#
#       Account Validation:
#       - Added existing-account classification.
#       - Added orphaned home-directory detection and validation.
#       - Added UID ownership and account-conflict checks.
#       - Added console, recorded-login, and GUI-session detection.
#       - Added source-account inactivity classification.
#
#       Data Integrity:
#       - Added bidirectional checksum verification.
#       - Added macOS metadata verification.
#       - Added ACL and extended-attribute comparisons.
#       - Added source filesystem identity validation.
#       - Added manifest-driven source cleanup.
#
#       Destination Security:
#       - Added root-owned recovery destinations.
#       - Added ownership, permissions, ACL, and flag validation.
#       - Added device/inode identity tracking.
#       - Added destination folder-structure verification.
#
#       Safety and Reliability:
#       - Added explicit source-deletion confirmation.
#       - Added activity-based deletion restrictions.
#       - Added fail-closed validation and error handling.
#       - Added detailed failure-stage reporting.
#       - Added partial-failure and cleanup-status reporting.
#
#       Source Cleanup Policy:
#       - Existing accounts require inactivity validation
#         before source deletion.
#       - Orphaned-directory originals are preserved.
#       - Source deletion requires successful recovery
#         verification and administrator authorization.
#
######################################################################################################
#
# Global "Common" variables
#
######################################################################################################
#set -x 
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

FREE_DISK_SPACE=$(($( /usr/sbin/diskutil info / | /usr/bin/grep "Free Space" | /usr/bin/awk '{print $6}' | /usr/bin/cut -c 2- ) / 1024 / 1024 / 1024 ))
MACOS_NAME=$(sw_vers -productName)
MACOS_VERSION=$(sw_vers -productVersion)
MAC_RAM=$(($(sysctl -n hw.memsize) / 1024**3))" GB"
MAC_CPU=$(sysctl -n machdep.cpu.brand_string)

ICON_FILES="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

SCRIPT_NAME="MoveDesktopDocs"
SCRIPT_VERSION="3.0"
# Selected source account information
SOURCE_USER=""
USER_DIR=""
USER_UID=""

# Destination for recovered data
DEST_DIR="/Users/Shared"

# Swift Dialog version requirements

SW_DIALOG="/usr/local/bin/dialog"
MIN_SD_REQUIRED_VERSION="3.1.0"
HOUR=$(date +%H)
case $HOUR in
    0[0-9]|1[0-1]) GREET="morning" ;;
    1[2-7])        GREET="afternoon" ;;
    *)             GREET="evening" ;;
esac
SD_DIALOG_GREETING="Good $GREET"

###################################################
#
# App Specific variables (Feel free to change these)
# Please see my wiki page for more information on how to use these variables and what they do.
# https://github.com/ScottEKendall/JAMF-Pro-Scripts/wiki/Defaults-Configuration-File-Details-&-Examples
#
###################################################

# See if there is a "defaults" file...if so, read in the contents
DEFAULTS_DIR="/Library/Managed Preferences/com.gianteaglescript.defaults.plist"
echo "Setting Default values"
SUPPORT_DIR=$(defaults read "$DEFAULTS_DIR" SupportFiles 2>/dev/null) || SUPPORT_DIR="/Library/Application Support/GiantEagle"
SD_BANNER_IMAGE=$(defaults read "$DEFAULTS_DIR" BannerImage 2>/dev/null) || SD_BANNER_IMAGE="GE_SD_BannerImage.png"
BANNER_TEXT_PADDING=$(defaults read "$DEFAULTS_DIR" BannerPadding 2>/dev/null) || BANNER_TEXT_PADDING=10
BANNER_SUBTITLE=$(defaults read "$DEFAULTS_DIR" BannerSubtitle 2>/dev/null) || BANNER_SUBTITLE=""
BANNER_TEXT_COLOR=$(defaults read "$DEFAULTS_DIR" TitleFontColor 2>/dev/null) || BANNER_TEXT_COLOR="white"

SUPPORT_DIR="${SUPPORT_DIR%/}"

if [[ "${SD_BANNER_IMAGE#/SupportFiles/}" != "$SD_BANNER_IMAGE" ]]; then
    SD_BANNER_IMAGE="${SUPPORT_DIR}/${SD_BANNER_IMAGE#/}"
elif [[ "${SD_BANNER_IMAGE:0:1}" != "/" ]]; then
    SD_BANNER_IMAGE="${SUPPORT_DIR}/${SD_BANNER_IMAGE}"
fi

# Log files location

LOG_FILE="${SUPPORT_DIR}/logs/${SCRIPT_NAME}.log"

# Display items (banner / icon)

SD_WINDOW_TITLE="Move Desktop & Documents"
SD_ICON_FILE="SF=folder.fill,color=accent"
OVERLAY_ICON="SF=arrow.up.and.down.and.arrow.left.and.right"

SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
DIALOG_INSTALL_POLICY="install_SwiftDialog"
JQ_FILE_INSTALL_POLICY="install_jq"

######################################################################
#
# ADMINISTRATOR CONFIGURATION
#
# Administrators may customize settings in this section.
# Do not modify internal application state variables below.
#
######################################################################

# --------------------------------------------------
# Disk Space Preflight
# --------------------------------------------------

# Additional percentage above the estimated source size.
# Allowed range: 0-100.

DISK_SPACE_BUFFER_PERCENT=25

# Minimum free space to retain after recovery (GB).
# Allowed range: 1-100.

DISK_SPACE_MIN_FREE_GB=10

# --------------------------------------------------
# Protected User Accounts
# --------------------------------------------------

# Account short names excluded from source selection
# and permanent source deletion.
#
# Add administrative or service accounts as needed.
#
# IMPORTANT:
# Removing an account from this list removes its
# explicit protected-account restriction.
#
# This list does not automatically include every
# member of the local administrator group.
#
# Account names are case-sensitive.

PROTECTED_ACCOUNTS=(
    "root"
    "localmgr"
    "admin"
)


######################################################################
#
# INTERNAL APPLICATION STATE
#
# DO NOT MODIFY
#
# The following variables are initialized at startup
# and updated automatically during recovery.
#
######################################################################

# --------------------------------------------------
# Recovery Control
# --------------------------------------------------

# Source deletion is disabled until explicitly
# authorized by the recovery workflow.

DELETE_SOURCE_FILES=false

# Indicates that all eligible source folders
# completed copying and verification.

RECOVERY_BOTH_VERIFIED=false

# --------------------------------------------------
# Recovery Results
# --------------------------------------------------

RECOVERY_RESULT="PARTIAL_FAILURE"
DESKTOP_RECOVERY_STATUS="Not Processed"
DOCUMENTS_RECOVERY_STATUS="Not Processed"
SOURCE_CLEANUP_STATUS="Not Started"

# --------------------------------------------------
# Recovery Failure Tracking
# --------------------------------------------------

RECOVERY_FAILURE_STAGE="NONE"
RECOVERY_FAILURE_REASON=""
RECOVERY_FAILURE_DETAILS=""

# --------------------------------------------------
# GUI Session Status
# --------------------------------------------------

GUI_SESSION_STATUS="UNKNOWN"
GUI_SESSION_REASON="Not Checked"

# --------------------------------------------------
# Source Account Classification
# --------------------------------------------------

SOURCE_ACCOUNT_TYPE="UNKNOWN"
SOURCE_ACCOUNT_REASON="Not Checked"
SOURCE_ACCOUNT_UID=""
SOURCE_ACCOUNT_GID=""
SOURCE_ACCOUNT_EXISTS=false
SOURCE_ACCOUNT_UID_REUSED=false
SOURCE_ACCOUNT_HOME_CONFLICT=false

# --------------------------------------------------
# Orphaned Directory Validation
# --------------------------------------------------

ORPHAN_VALIDATION_STATUS="NOT_CHECKED"
ORPHAN_VALIDATION_REASON="Not Checked"
ORPHAN_OWNER_UID=""
ORPHAN_OWNER_GID=""
ORPHAN_OBJECT_COUNT=0
ORPHAN_OWNERSHIP_MISMATCHES=0

# Orphaned directories are recovery-only.
# Permanent source deletion is prohibited.

ORPHAN_CLEANUP_ELIGIBLE=false

# --------------------------------------------------
# Destination Identity Tracking
# --------------------------------------------------

DESTINATION_IDENTITY=""
DESTINATION_IDENTITY_PATH=""
DESTINATION_IDENTITY_CAPTURED=false

##################################################
#
# Passed in variables
# 
#################################################

JAMF_LOGGED_IN_USER=${3:-"$LOGGED_IN_USER"}    # Passed in by JAMF automatically
SD_FIRST_NAME="${(C)${JAMF_LOGGED_IN_USER%%.*}}"

####################################################################################################
#
# Functions
#
####################################################################################################

function admin_user ()
{
    (( EUID == 0 ))
}

function check_for_sudo ()
{
    if ! admin_user; then
        print -u2 -r -- "ERROR: This script must be run as root."
        return 1
    fi

    return 0
}

function create_log_directory ()
{
    # Ensure that the log directory and the log files exist. If they
    # do not then create them and set the permissions.
    #
    # RETURN: None

	# If the log directory doesn't exist - create it and set the permissions (using zsh parameter expansion to get directory)
    local LOG_DIR="${LOG_FILE%/*}"

    if [[ ! -d "$LOG_DIR" ]]; then
        mkdir -p "$LOG_DIR" || {print -u2 "ERROR: Unable to create log directory: ${LOG_DIR}"; return 1; }
    fi
    chmod 755 "$LOG_DIR" || {print -u2 "ERROR: Unable to set permissions on: ${LOG_DIR}"; return 1; }
    # If the log file does not exist - create it and set the permissions
    if [[ ! -f "$LOG_FILE" ]]; then
        touch "$LOG_FILE" || {print -u2 "ERROR: Unable to create log file: ${LOG_FILE}"; return 1;}
    fi

    chmod 640 "$LOG_FILE" || {print -u2 "ERROR: Unable to secure log file: ${LOG_FILE}"; return 1;}
    return 0
}

function logMe () 
{
    # Basic two pronged logging function that will log like this:
    #
    # 20231204 12:00:00: Some message here
    #
    # This function logs both to STDOUT/STDERR and a file
    # The log file is set by the $LOG_FILE variable.
    # if the user is an admin, it will write to the logfile, otherwise it will just echo to the screen
    #
    # RETURN: None
    if admin_user; then
        echo "$(/bin/date '+%Y-%m-%d %H:%M:%S'): ${1}" | /usr/bin/tee -a "${LOG_FILE}" >&2
    else
        echo "$(/bin/date '+%Y-%m-%d %H:%M:%S'): ${1}"
    fi
}

function check_swift_dialog_install ()
{
    local SD_VERSION

    logMe "Ensuring that SwiftDialog is installed..."

    if [[ ! -x "$SW_DIALOG" ]]; then
        logMe "SwiftDialog is missing. Attempting installation."

        if ! install_swift_dialog || [[ ! -x "$SW_DIALOG" ]]; then
            logMe "ERROR: SwiftDialog installation failed." >&2
            return 1
        fi
    fi

    if ! SD_VERSION=$("$SW_DIALOG" --version 2>/dev/null); then
        logMe "ERROR: Unable to determine SwiftDialog version." >&2
        return 1
    fi

    if [[ -z "$SD_VERSION" ]]; then
        logMe "ERROR: SwiftDialog returned an empty version." >&2
        return 1
    fi

    if ! is-at-least "$MIN_SD_REQUIRED_VERSION" "$SD_VERSION"; then
        logMe "SwiftDialog ${SD_VERSION} is outdated. Attempting update."

        if ! install_swift_dialog; then
            logMe "ERROR: SwiftDialog update failed." >&2
            return 1
        fi

        if ! SD_VERSION=$("$SW_DIALOG" --version 2>/dev/null); then
            logMe "ERROR: Unable to read SwiftDialog version after update." >&2
            return 1
        fi

        if ! is-at-least "$MIN_SD_REQUIRED_VERSION" "$SD_VERSION"; then
            logMe "ERROR: SwiftDialog remains below the required version." >&2
            return 1
        fi
    fi

    logMe "SwiftDialog version ${SD_VERSION} is available."
    return 0
}

function install_swift_dialog ()
{
    local jamf_exit=0

    if [[ ! -x /usr/local/bin/jamf ]]; then
        logMe "ERROR: Jamf binary not found. Cannot install SwiftDialog."
        return 1
    fi

    /usr/local/bin/jamf policy -event "$DIALOG_INSTALL_POLICY"
    jamf_exit=$?

    if (( jamf_exit != 0 )); then
        logMe "ERROR: Jamf policy failed while installing SwiftDialog. Exit code: ${jamf_exit}"
        return 1
    fi

    if [[ ! -x "$SW_DIALOG" ]]; then
        logMe "ERROR: SwiftDialog remains unavailable after the installation attempt."
        return 1
    fi

    return 0
}

function check_support_files ()
{
    if [[ -f "$SD_BANNER_IMAGE" ]]; then
        logMe "Banner image found: ${SD_BANNER_IMAGE}"
    else
        logMe "Banner image not found: ${SD_BANNER_IMAGE}"

        if [[ -x /usr/local/bin/jamf ]]; then
            logMe "Running support-file installation policy."

            if ! /usr/local/bin/jamf policy -event "$SUPPORT_FILE_INSTALL_POLICY"; then
                logMe "WARNING: Support-file installation policy failed."
            fi
        else
            logMe "WARNING: The local Jamf binary is unavailable. The support-file installation policy cannot be run."
        fi

        if [[ -f "$SD_BANNER_IMAGE" ]]; then
            logMe "Banner image successfully installed: ${SD_BANNER_IMAGE}"
        else
            logMe "WARNING: Banner image remains unavailable: ${SD_BANNER_IMAGE}"
        fi
    fi

    if ! command -v jq >/dev/null 2>&1; then
        logMe "jq is not installed."

        if [[ ! -x /usr/local/bin/jamf ]]; then
            logMe "ERROR: The local Jamf binary is unavailable, so jq cannot be installed."
            return 1
        fi

        logMe "Running jq installation policy."

        if ! /usr/local/bin/jamf policy -event "$JQ_FILE_INSTALL_POLICY"; then
            logMe "ERROR: jq installation policy failed."
            return 1
        fi
    fi

    if ! command -v jq >/dev/null 2>&1; then
        logMe "ERROR: jq remains unavailable after installation."
        return 1
    fi

    return 0
}

function create_infobox_message()
{
	################################
	#
	# Swift Dialog InfoBox message construct
	#
	################################

	SD_INFO_BOX_MSG="## System Info ##<br>"
	SD_INFO_BOX_MSG+="${MAC_CPU}<br>"
	SD_INFO_BOX_MSG+="{computername}<br>"
	SD_INFO_BOX_MSG+="${MAC_RAM} RAM<br>"
	SD_INFO_BOX_MSG+="${FREE_DISK_SPACE}GB Available<br>"
	SD_INFO_BOX_MSG+="{osname} {osversion}<br>"
}

function cleanup_and_exit ()
{
    local exit_code="${1:-0}"
    trap - INT TERM HUP
    exit "$exit_code"
}

# --------------------------------------------------
# Exit and Signal Handling
# --------------------------------------------------

trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

####################################################################################################
#
# Appliication funtions
#
####################################################################################################

function check_gui_session ()
{
    # PURPOSE:
    # Classify the selected user's GUI launchd domain.
    #
    # CLASSIFICATIONS:
    # ACTIVE       = GUI login positively detected.
    # NOT_DETECTED = GUI domain not identified.
    # UNKNOWN      = Inspection failed or inconclusive.
    #
    # RETURN:
    # 0 = ACTIVE
    # 1 = NOT_DETECTED
    # 2 = UNKNOWN
    #
    # SECURITY:
    # - Read-only inspection.
    # - Does not modify launchd services.
    # - Does not authorize source deletion.
    # - Treats unexpected results as UNKNOWN.

    emulate -L zsh
    local source_uid="${1:-}"
    local gui_output=""
    local gui_status=0

    GUI_SESSION_STATUS="UNKNOWN"
    GUI_SESSION_REASON="GUI inspection not completed"

    # --------------------------------------------------
    # Validate UID
    # --------------------------------------------------

    if [[ "$source_uid" != <-> ]]; then
        GUI_SESSION_REASON="Invalid source UID"
        logMe "ERROR: ${GUI_SESSION_REASON}"
        return 2
    fi

    # --------------------------------------------------
    # Inspect GUI launchd domain
    # --------------------------------------------------

    gui_output=$(/bin/launchctl print "gui/${source_uid}" 2>&1)
    gui_status=$?

    # --------------------------------------------------
    # Active GUI session
    # --------------------------------------------------

    if (( gui_status == 0 )); then

        # Require positive GUI login evidence.

        if [[ "$gui_output" == *"gui/${source_uid} = {"* &&
              "$gui_output" == *"properties = gui | gui login"* ]]; then

            GUI_SESSION_STATUS="ACTIVE"
            GUI_SESSION_REASON="GUI login domain positively detected"
            logMe "GUI session status: ${GUI_SESSION_STATUS}"
            logMe "GUI session reason: ${GUI_SESSION_REASON}"
            return 0

        fi

        GUI_SESSION_REASON="GUI domain returned unexpected properties"
        logMe "WARNING: ${GUI_SESSION_REASON}"
        return 2
    fi

    # --------------------------------------------------
    # GUI domain not detected
    # --------------------------------------------------

    if (( gui_status == 125 )) &&
       [[ "$gui_output" == *"Domain does not support specified action"* ]]; then

        GUI_SESSION_STATUS="NOT_DETECTED"
        GUI_SESSION_REASON="GUI domain not detected; absence not proven"

        logMe "GUI session status: ${GUI_SESSION_STATUS}"
        logMe "GUI session reason: ${GUI_SESSION_REASON}"

        return 1
    fi

    # --------------------------------------------------
    # Unknown inspection result
    # --------------------------------------------------

    GUI_SESSION_STATUS="UNKNOWN"
    GUI_SESSION_REASON="Unexpected launchctl result: ${gui_status}"

    logMe "WARNING: GUI session status: ${GUI_SESSION_STATUS}"
    logMe "WARNING: ${GUI_SESSION_REASON}"

    return 2
}

function check_source_user_inactive ()
{
    # PURPOSE:
    # Classify source-account activity before deletion.
    #
    # CLASSIFICATIONS:
    # ACTIVE_SESSION
    # INACTIVE
    # UNKNOWN
    #
    # RETURN:
    # 0 = INACTIVE
    # 1 = All other classifications
    #
    # SECURITY:
    # - Requires root privileges.
    # - Validates source username and UID.
    # - Detects recorded interactive sessions.
    # - Inspects the GUI launchd domain.
    # - Fails closed on errors or uncertainty.
    # - Never modifies processes or filesystem data.

    emulate -L zsh
    setopt local_options pipe_fail

    local source_user="${SOURCE_USER:-}"
    local source_uid="${USER_UID:-}"

    local resolved_uid=""
    local console_output=""
    local console_user=""
    local who_output=""
    local session_line
    local session_user

    # --------------------------------------------------
    # Initialize classification
    # --------------------------------------------------

    SOURCE_ACCOUNT_ACTIVITY="UNKNOWN"
    SOURCE_ACCOUNT_ACTIVITY_REASON="Activity inspection incomplete"

    logMe "Checking source account activity: ${source_user}"

    # --------------------------------------------------
    # Validate privileges
    # --------------------------------------------------

    if (( EUID != 0 )); then
        SOURCE_ACCOUNT_ACTIVITY_REASON="Root privileges required"
        logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
        return 1
    fi

    # --------------------------------------------------
    # Validate selected source
    # --------------------------------------------------

    if [[ -z "$source_user" ||
          "$source_user" == "." ||
          "$source_user" == ".." ||
          "$source_user" == */* ]]; then

        SOURCE_ACCOUNT_ACTIVITY_REASON="Invalid source username"
        logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
        return 1
    fi

    # --------------------------------------------------
    # Resolve and validate UID
    # --------------------------------------------------

    resolved_uid=$(/usr/bin/id -u "$source_user" 2>/dev/null) || {
        SOURCE_ACCOUNT_ACTIVITY_REASON="Unable to resolve source UID"
        logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
        return 1
    }

    if [[ "$resolved_uid" != <-> || "$source_uid" != "$resolved_uid" ]]; then
        SOURCE_ACCOUNT_ACTIVITY_REASON="Source UID validation failed"
        logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
        return 1
    fi

    # --------------------------------------------------
    # Inspect console session
    # --------------------------------------------------

    console_output=$(/usr/sbin/scutil <<< "show State:/Users/ConsoleUser") || {
        SOURCE_ACCOUNT_ACTIVITY_REASON="Console inspection failed"
        logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
        return 1
    }

    console_user=$(print -r -- "$console_output" | /usr/bin/awk '/Name :/ { print $3; exit }') || {
        SOURCE_ACCOUNT_ACTIVITY_REASON="Console parsing failed"
        logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
        return 1
    }

    if [[ -z "$console_user" ]]; then
        SOURCE_ACCOUNT_ACTIVITY_REASON="Console user unavailable"
        logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
        return 1
    fi

    if [[ "$console_user" == "$source_user" ]]; then

        SOURCE_ACCOUNT_ACTIVITY="ACTIVE_SESSION"
        SOURCE_ACCOUNT_ACTIVITY_REASON="Source account owns console session"
        logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
        logMe "Account activity classification: ${SOURCE_ACCOUNT_ACTIVITY}"
        return 1

    fi

    # --------------------------------------------------
    # Inspect recorded login sessions
    # --------------------------------------------------

    who_output=$(/usr/bin/who) || {
        SOURCE_ACCOUNT_ACTIVITY_REASON="Login-session inspection failed"
        logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
        return 1
    }

    while IFS= read -r session_line; do

        [[ -z "$session_line" ]] && continue
        session_user="${session_line%%[[:space:]]*}"
        if [[ "$session_user" == "$source_user" ]]; then
            SOURCE_ACCOUNT_ACTIVITY="ACTIVE_SESSION"
            SOURCE_ACCOUNT_ACTIVITY_REASON="Recorded login session detected"

            logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
            logMe "Account activity classification: ${SOURCE_ACCOUNT_ACTIVITY}"
            return 1

        fi

    done <<< "$who_output"

    # --------------------------------------------------
    # Inspect GUI session using dedicated helper
    # --------------------------------------------------

    local gui_check_status=2

    check_gui_session "$source_uid"
    gui_check_status=$?
    case "$gui_check_status" in

        0)
            # Active GUI login positively detected.

            SOURCE_ACCOUNT_ACTIVITY="ACTIVE_SESSION"
            SOURCE_ACCOUNT_ACTIVITY_REASON="Active GUI login session detected"
            logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
            logMe "Account activity classification: ${SOURCE_ACCOUNT_ACTIVITY}"
            return 1
            ;;

        1)
            # GUI domain not detected.
            # This does not establish account inactivity.

            logMe "INFO: No GUI login domain positively identified."
            ;;

        2|*)
            # GUI inspection failed or was inconclusive.

            SOURCE_ACCOUNT_ACTIVITY="UNKNOWN"
            SOURCE_ACCOUNT_ACTIVITY_REASON="GUI session inspection inconclusive"
            logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
            logMe "Account activity classification: ${SOURCE_ACCOUNT_ACTIVITY}"
            return 1
            ;;

    esac

    # --------------------------------------------------
    # Final Activity Classification
    # --------------------------------------------------

    # All required inspections have completed.
    #
    # No source console session was identified.
    # No recorded login session was identified.
    # No active GUI launchd domain was identified.
    #
    # This establishes operational inactivity at the
    # time of inspection, not a permanent account lock.

    if [[ "$gui_check_status" == 1 &&
        "$GUI_SESSION_STATUS" == "NOT_DETECTED" &&
        -n "$console_user" &&
        "$console_user" != "$source_user" ]]; then

        SOURCE_ACCOUNT_ACTIVITY="INACTIVE"
        SOURCE_ACCOUNT_ACTIVITY_REASON="No interactive login sessions detected"

        logMe "SUCCESS: Source account classified as inactive."
        logMe "Account activity classification: ${SOURCE_ACCOUNT_ACTIVITY}"
        logMe "Activity reason: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"

        return 0

    fi

    # --------------------------------------------------
    # Fail Closed
    # --------------------------------------------------

    SOURCE_ACCOUNT_ACTIVITY="UNKNOWN"
    SOURCE_ACCOUNT_ACTIVITY_REASON="Account inactivity could not be established"

    logMe "ERROR: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
    logMe "Account activity classification: ${SOURCE_ACCOUNT_ACTIVITY}"

    return 1
}

function display_failure_message ()
{
    # PURPOSE:
    # Display a specific recovery failure message.
    #
    # SECURITY:
    # - Does not modify filesystem contents.
    # - Does not change recovery results.
    # - Does not authorize deletion.
    #
    # RETURN:
    # 0 = Dialog dismissed normally.
    # 1 = Dialog unavailable or failed.

    emulate -L zsh

    local failure_stage="${RECOVERY_FAILURE_STAGE:-UNKNOWN}"
    local failure_reason="${RECOVERY_FAILURE_REASON:-Recovery could not continue.}"
    local failure_details="${RECOVERY_FAILURE_DETAILS:-}"
    local failure_message=""
    local dialog_status=1
    local -a MainDialogBody

    # --------------------------------------------------
    # Build failure message
    # --------------------------------------------------

    failure_message="**Recovery Cannot Continue**"
    failure_message+="<br><br>"
    failure_message+="**Reason:** ${failure_reason}"
    if [[ -n "$failure_details" ]]; then
        failure_message+="<br><br>"
        failure_message+="${failure_details}"
    fi

    # --------------------------------------------------
    # Describe source preservation accurately
    # --------------------------------------------------

    failure_message+="<br><br>"

    case "$failure_stage" in

        SOURCE_DELETION)

            failure_message+="**Manual review is required.**"
            failure_message+="<br>"
            failure_message+="Do not repeat source cleanup until the remaining files have been inspected."
            ;;

        *)

            failure_message+="No original files were deleted by this operation."
            ;;

    esac

    # --------------------------------------------------
    # Configure SwiftDialog
    # --------------------------------------------------

    MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --messagefont name=Arial,size=17
        --message "$failure_message"
        --icon "${SD_ICON_FILE}"
        --overlayicon warning
        --iconsize 128
        --button1text "Close"
        --ontop
        --moveable
    )

    # --------------------------------------------------
    # Display failure
    # --------------------------------------------------

    logMe "ERROR: Recovery failure stage: ${failure_stage}"
    logMe "ERROR: Recovery failure reason: ${failure_reason}"

    if [[ -n "$failure_details" ]]; then
        logMe "INFO: ${failure_details}"
    fi

    "${SW_DIALOG}" "${MainDialogBody[@]}" >/dev/null 2>&1
    dialog_status=$?
    if (( dialog_status != 0 )); then
        logMe "WARNING: Unable to display recovery failure dialog."
        logMe "WARNING: SwiftDialog exit status: ${dialog_status}"
        return 1
    fi
    return 0
}

function select_source_user ()
{
    # PURPOSE:
    # Display a SwiftDialog dropdown containing eligible
    # user home directories under /Users.
    #
    # Supports orphaned home directories whose accounts
    # no longer exist in Directory Services.
    #
    # RETURN:
    # 0 = Valid source directory selected
    # 1 = Cancelled, invalid selection, or dialog failure

    local -a user_dirs
    local -a user_names
    local -a dropdown_options
    local -a MainDialogBody

    local directory
    local username
    local selected_user
    local selected_dir
    local dialog_output
    local dialog_status
    local dropdown_values
    local line
    local found_user=false

    SOURCE_USER=""
    USER_DIR=""
    USER_UID=""

    logMe "Discovering available user home directories."

    # --------------------------------------------------
    # Discover eligible home directories
    # --------------------------------------------------

    for directory in /Users/*(N/); do
        [[ -L "$directory" ]] && continue
        username="${directory:t}"
        case "$username" in
            Shared|Guest|Deleted\ Users|.localized)
                continue
                ;;
        esac

        # --------------------------------------------------
        # Exclude protected accounts
        # --------------------------------------------------

        if (( ${PROTECTED_ACCOUNTS[(Ie)$username]} > 0 )); then
            logMe "INFO: Excluding protected account: ${username}"
            continue
        fi

        # Require Desktop or Documents to exist.

        if [[ -d "${directory}/Desktop" && ! -L "${directory}/Desktop" ]] ||
           [[ -d "${directory}/Documents" && ! -L "${directory}/Documents" ]]; then
            user_dirs+=("$directory")
            user_names+=("$username")
        fi
    done

    if (( ${#user_names[@]} == 0 )); then
        logMe "ERROR: No eligible user directories found."
        return 1
    fi

    logMe "Discovered ${#user_names[@]} eligible user directories."

    # --------------------------------------------------
    # Construct dropdown values
    # --------------------------------------------------

    # A placeholder prevents the first real user
    # from being selected automatically.

    dropdown_options=("Select a User")
    for username in "${user_names[@]}"; do

        # SwiftDialog dropdown values are comma-separated.
        # Reject names that would break the list format.

        if [[ "$username" == *,* || "$username" == *$'\n'* || "$username" == *$'\r'* ]]; then
            logMe "WARNING: Skipping unsupported directory name."
            continue
        fi
        dropdown_options+=("$username")
    done

    if (( ${#dropdown_options[@]} < 2 )); then
        logMe "ERROR: No valid dropdown entries available."
        return 1
    fi

    dropdown_values="${(j:,:)dropdown_options}"

    # --------------------------------------------------
    # Build SwiftDialog window
    # --------------------------------------------------

    MainDialogBody=(
        --message "Select the former user's home directory whose Desktop and Documents files you want to recover.<br><br>The selected files will be copied into **/Users/Shared**.<br><br>Original files will be preserved unless you explicitly authorize their removal after successful recovery and verification."
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --ontop
        --icon "${SD_ICON_FILE}"
        --overlayicon "${OVERLAY_ICON}"
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --infobox "${SD_INFO_BOX_MSG}"
        --selecttitle "Source User Directory"
        --selectvalues "$dropdown_values"
        --selectdefault "Select a User"
        --selectrequired
        --width 820
        --height 520
        --ignorednd
        --moveable
        --button1text "Continue"
        --button2text "Cancel"
    )

    # --------------------------------------------------
    # Display selection window
    # --------------------------------------------------

    logMe "Displaying source user selection dialog."

    dialog_output=$("${SW_DIALOG}" "${MainDialogBody[@]}" 2>/dev/null )
    dialog_status=$?

    # Only an explicit Continue is accepted.

    if (( dialog_status != 0 )); then
        logMe "INFO: User selection cancelled or dialog failed. Status: ${dialog_status}"
        return 1
    fi

    # --------------------------------------------------
    # Parse SwiftDialog selection
    # --------------------------------------------------

    selected_user=""

    logMe "Parsing SwiftDialog selection."

    while IFS= read -r line; do
        if [[ "$line" =~ '^"SelectedOption"[[:space:]]*:[[:space:]]*"([^"]*)"$' ]]; then
            selected_user="${match[1]}"
            break
        fi

    done <<< "$dialog_output"

    # Reject missing or placeholder selections.

    if [[ -z "$selected_user" ||
        "$selected_user" == "Select a User" ]]; then
        logMe "ERROR: No valid source user selected."
        return 1
    fi

    logMe "SwiftDialog selected user: ${selected_user}"

    # --------------------------------------------------
    # Reject protected account selections
    # --------------------------------------------------

    if (( ${PROTECTED_ACCOUNTS[(Ie)$selected_user]} > 0 )); then

        logMe "ERROR: Protected account selection rejected."
        logMe "ERROR: Account: ${selected_user}"
        return 1
    fi

    # --------------------------------------------------
    # Validate selection against discovered users
    # --------------------------------------------------

    found_user=false

    for username in "${user_names[@]}"; do
        if [[ "$selected_user" == "$username" ]]; then
            found_user=true
            break
        fi
    done

    if [[ "$found_user" != true ]]; then
        logMe "ERROR: Selected user was not in the discovered list."
        return 1
    fi

    # --------------------------------------------------
    # Assign source variables
    # --------------------------------------------------

    selected_dir="/Users/${selected_user}"

    if [[ ! -d "$selected_dir" || -L "$selected_dir" ]]; then
        logMe "ERROR: Selected home directory is invalid."
        return 1
    fi

    if [[ "${selected_dir:A}" != "/Users/${selected_user}" ]]; then
        logMe "ERROR: Source path validation failed."
        return 1
    fi

    SOURCE_USER="$selected_user"
    USER_DIR="$selected_dir"

    # Account may no longer exist.

    USER_UID=$(/usr/bin/id -u "$SOURCE_USER" 2>/dev/null)

    logMe "Selected source user: ${SOURCE_USER}"
    logMe "Selected home directory: ${USER_DIR}"

    if [[ -n "$USER_UID" ]]; then
        logMe "Directory Services UID: ${USER_UID}"
    else
        logMe "INFO: Selected directory belongs to a removed account."
    fi

    return 0
}

function classify_source_account ()
{
    # PURPOSE:
    # Classify the selected source home directory.
    #
    # CLASSIFICATIONS:
    # EXISTING_ACCOUNT
    # ORPHANED_DIRECTORY
    # AMBIGUOUS
    # UNKNOWN
    #
    # SECURITY:
    # - Read-only inspection.
    # - Requires root privileges.
    # - Validates the selected home directory.
    # - Rejects symbolic-link source directories.
    # - Checks local Directory Services records.
    # - Checks numeric ownership.
    # - Detects current UID assignments.
    # - Detects conflicting home-directory assignments.
    # - Never authorizes deletion.
    #
    # RETURN:
    # 0 = Classification completed without a detected conflict.
    # 1 = Ambiguous identity or inspection failure.
    #
    # NOTE:
    # A return value of 0 does NOT authorize source deletion.

    emulate -L zsh
    setopt local_options pipe_fail

    local source_user="${SOURCE_USER:-}"
    local source_home="${USER_DIR:-}"
    local owner_uid=""
    local owner_gid=""
    local account_list=""
    local account_record=""
    local account_uid=""
    local account_home=""
    local account_name=""
    local -a account_names
    local -a uid_claimants
    local -a home_claimants

    # --------------------------------------------------
    # Initialize classification
    # --------------------------------------------------

    SOURCE_ACCOUNT_TYPE="UNKNOWN"
    SOURCE_ACCOUNT_REASON="Account inspection incomplete"
    SOURCE_ACCOUNT_UID=""
    SOURCE_ACCOUNT_GID=""
    SOURCE_ACCOUNT_EXISTS=false
    SOURCE_ACCOUNT_UID_REUSED=false
    SOURCE_ACCOUNT_HOME_CONFLICT=false

    logMe "Classifying source account: ${source_user}"

    # --------------------------------------------------
    # Validate source directory
    # --------------------------------------------------

    if [[ ! -d "$source_home" || -L "$source_home" || ! -d "/Users" || -L "/Users" ]]; then
        SOURCE_ACCOUNT_REASON="Invalid or unsafe source directory"
        logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
        return 1

    fi

    # --------------------------------------------------
    # Inspect numeric ownership
    # --------------------------------------------------

    owner_uid=$(/usr/bin/stat -f "%u" "$source_home" 2>/dev/null) || {
        SOURCE_ACCOUNT_REASON="Unable to inspect source UID"
        logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
        return 1

    }

    owner_gid=$(/usr/bin/stat -f "%g" "$source_home" 2>/dev/null) || {
        SOURCE_ACCOUNT_REASON="Unable to inspect source GID"
        logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
        return 1

    }

    if [[ "$owner_uid" != <-> || "$owner_gid" != <-> ]]; then
        SOURCE_ACCOUNT_REASON="Invalid numeric ownership"
        logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
        return 1

    fi

    SOURCE_ACCOUNT_UID="$owner_uid"
    SOURCE_ACCOUNT_GID="$owner_gid"

    logMe "Source directory UID: ${owner_uid}"
    logMe "Source directory GID: ${owner_gid}"

    # Root-owned home directories require separate review.

    if (( owner_uid == 0 )); then

        SOURCE_ACCOUNT_TYPE="AMBIGUOUS"
        SOURCE_ACCOUNT_REASON="Source home directory is owned by root"
        logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
        return 1

    fi

    # --------------------------------------------------
    # Enumerate local Directory Services accounts
    # --------------------------------------------------

    account_list=$(/usr/bin/dscl . -list /Users 2>/dev/null) || {
        SOURCE_ACCOUNT_REASON="Unable to enumerate local accounts"
        logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
        return 1

    }

    account_names=("${(@f)account_list}")

    # --------------------------------------------------
    # Inspect every local account record
    # --------------------------------------------------

    for account_name in "${account_names[@]}"; do

        [[ -z "$account_name" ]] && continue

        account_record=$(/usr/bin/dscl . -read "/Users/${account_name}" UniqueID NFSHomeDirectory 2>/dev/null) || {
            SOURCE_ACCOUNT_REASON="Unable to inspect local account: ${account_name}"
            logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
            return 1

        }

        account_uid=""
        account_home=""

        # Extract numeric UID.

        account_uid=$(print -r -- "$account_record" | /usr/bin/awk '
            /^UniqueID:/ {
                print $2
                exit
            }
        '
        )

        # Extract the home-directory value.

        account_home=$(print -r -- "$account_record" | /usr/bin/awk '
            /^NFSHomeDirectory:/ {
                sub(/^NFSHomeDirectory:[[:space:]]*/, "")
                print
                exit
            }
        '
        )
        # --------------------------------------------------
        # Validate Directory Services account record
        # --------------------------------------------------

        # macOS may represent system account UIDs as signed
        # integers. For example, nobody has UniqueID -2.

        if [[ ! "$account_uid" =~ '^-?[0-9]+$' ]]; then
            SOURCE_ACCOUNT_REASON="Invalid UID for account: ${account_name}"
            logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
            return 1

        fi

        # Some system accounts may not have a conventional
        # home-directory attribute.

        if [[ -z "$account_home" ]]; then
            if [[ "$account_name" == "$source_user" ]]; then
                SOURCE_ACCOUNT_TYPE="AMBIGUOUS"
                SOURCE_ACCOUNT_REASON="Selected account has no declared home directory"
                logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
                return 1

            fi
            logMe "INFO: Account has no declared home directory: ${account_name}"

        fi

        # Record selected username if it exists.

        if [[ "$account_name" == "$source_user" ]]; then
            SOURCE_ACCOUNT_EXISTS=true

            # Validate selected account UID.

            if [[ "$account_uid" != "$owner_uid" ]]; then
                SOURCE_ACCOUNT_TYPE="AMBIGUOUS"
                SOURCE_ACCOUNT_REASON="Selected account UID differs from directory ownership"
                logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
                return 1

            fi

            # Validate declared home directory.

            if [[ "$account_home" != "$source_home" ]]; then
                SOURCE_ACCOUNT_TYPE="AMBIGUOUS"
                SOURCE_ACCOUNT_REASON="Selected account declares a different home directory"
                logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
                return 1

            fi

        fi

        # Record every account currently claiming the UID.

        [[ "$account_uid" == "$owner_uid" ]] && uid_claimants+=("$account_name")

        # Record every account claiming the selected path.

        [[ "$account_home" == "$source_home" ]] && home_claimants+=("$account_name")

    done

    # --------------------------------------------------
    # Check for conflicting UID assignments
    # --------------------------------------------------

    for account_name in "${uid_claimants[@]}"; do

        if [[ "$account_name" != "$source_user" ]]; then

            SOURCE_ACCOUNT_UID_REUSED=true
            SOURCE_ACCOUNT_TYPE="AMBIGUOUS"
            SOURCE_ACCOUNT_REASON="Another local account claims the source UID: ${account_name}"
            logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
            return 1
        fi
    done

    # --------------------------------------------------
    # Check for conflicting home-directory assignments
    # --------------------------------------------------

    for account_name in "${home_claimants[@]}"; do

        if [[ "$account_name" != "$source_user" ]]; then

            SOURCE_ACCOUNT_HOME_CONFLICT=true
            SOURCE_ACCOUNT_TYPE="AMBIGUOUS"
            SOURCE_ACCOUNT_REASON="Another local account claims the source home directory: ${account_name}"
            logMe "ERROR: ${SOURCE_ACCOUNT_REASON}"
            return 1
        fi

    done

    # --------------------------------------------------
    # Classify existing account
    # --------------------------------------------------

    if [[ "$SOURCE_ACCOUNT_EXISTS" == true ]]; then

        SOURCE_ACCOUNT_TYPE="EXISTING_ACCOUNT"
        SOURCE_ACCOUNT_REASON="Local account and home-directory identity are consistent"
        logMe "SUCCESS: Existing source account identified."
        logMe "Account classification: ${SOURCE_ACCOUNT_TYPE}"
        logMe "Classification reason: ${SOURCE_ACCOUNT_REASON}"
        return 0

    fi

    # --------------------------------------------------
    # Classify orphaned directory candidate
    # --------------------------------------------------

    SOURCE_ACCOUNT_TYPE="ORPHANED_DIRECTORY"
    SOURCE_ACCOUNT_REASON="No matching local account, UID assignment, or home-directory claim found"

    logMe "INFO: Orphaned home-directory candidate identified."
    logMe "Account classification: ${SOURCE_ACCOUNT_TYPE}"
    logMe "Classification reason: ${SOURCE_ACCOUNT_REASON}"
    logMe "WARNING: Historical ownership has not been established."
    logMe "WARNING: Source deletion remains prohibited."
    return 0
}

function validate_orphaned_directory ()
{
    # PURPOSE:
    # Perform read-only structural and ownership validation
    # of an orphaned home-directory candidate.
    #
    # RETURN:
    # 0 = VALIDATED_CANDIDATE
    # 1 = AMBIGUOUS or NOT_APPLICABLE
    # 2 = UNKNOWN / inspection failure
    #
    # SECURITY:
    # - Requires root privileges.
    # - Requires ORPHANED_DIRECTORY classification.
    # - Validates the selected home-directory path.
    # - Rejects symbolic links.
    # - Validates numeric ownership.
    # - Detects mixed ownership.
    # - Rejects unsupported filesystem objects.
    # - Requires at least one available source folder.
    # - Does not modify filesystem contents.
    # - Never authorizes deletion.

    emulate -L zsh
    setopt local_options pipe_fail

    # --------------------------------------------------
    # Source Validation Variables
    # --------------------------------------------------

    local source_user="${SOURCE_USER:-}"
    local source_home="${USER_DIR:-}"
    local owner_uid=""
    local owner_gid=""
    local folder_name=""
    local source_folder=""

    # --------------------------------------------------
    # Inventory Variables
    # --------------------------------------------------

    local inventory_file=""
    local source_item=""
    local item_metadata=""
    local item_uid=""
    local item_gid=""
    local item_type=""
    local stat_status=0
    local folder_count=0
    local folder_mismatches=0
    local folder_unsupported=0
    local inspection_failed=false
    local -a metadata_fields
    local object_count=0
    local mismatch_count=0
    local unsupported_count=0
    local available_folders=0

    # --------------------------------------------------
    # Initialize validation state
    # --------------------------------------------------

    ORPHAN_VALIDATION_STATUS="UNKNOWN"
    ORPHAN_VALIDATION_REASON="Validation incomplete"
    ORPHAN_OWNER_UID=""
    ORPHAN_OWNER_GID=""
    ORPHAN_OBJECT_COUNT=0
    ORPHAN_OWNERSHIP_MISMATCHES=0
    ORPHAN_CLEANUP_ELIGIBLE=false

    logMe "Starting orphaned directory validation."
    logMe "Selected source: ${source_home}"

    # --------------------------------------------------
    # Require orphaned-directory classification
    # --------------------------------------------------

    if [[ "${SOURCE_ACCOUNT_TYPE:-UNKNOWN}" != "ORPHANED_DIRECTORY" ]]; then

        ORPHAN_VALIDATION_STATUS="NOT_APPLICABLE"
        ORPHAN_VALIDATION_REASON="Source is not classified as an orphaned directory"
        logMe "INFO: ${ORPHAN_VALIDATION_REASON}"
        return 1

    fi

    # --------------------------------------------------
    # Validate source directory structure
    # --------------------------------------------------

    if [[ ! -d "/Users" || -L "/Users" || ! -d "$source_home" || -L "$source_home" ]]; then
        ORPHAN_VALIDATION_REASON="Missing or unsafe source directory"
        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 2

    fi

    # --------------------------------------------------
    # Inspect home-directory ownership
    # --------------------------------------------------

    owner_uid=$(/usr/bin/stat -f "%u" "$source_home" 2>/dev/null) || {
        ORPHAN_VALIDATION_REASON="Unable to inspect source UID"
        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 2
    }

    owner_gid=$(/usr/bin/stat -f "%g" "$source_home" 2>/dev/null) || {
        ORPHAN_VALIDATION_REASON="Unable to inspect source GID"
        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 2

    }

    if [[ "$owner_uid" != <-> || "$owner_gid" != <-> ]]; then
        ORPHAN_VALIDATION_REASON="Invalid numeric ownership"
        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 2

    fi

    ORPHAN_OWNER_UID="$owner_uid"
    ORPHAN_OWNER_GID="$owner_gid"

    logMe "Orphaned directory UID: ${owner_uid}"
    logMe "Orphaned directory GID: ${owner_gid}"

    # --------------------------------------------------
    # Reject root-owned source directories
    # --------------------------------------------------

    if (( owner_uid == 0 )); then

        ORPHAN_VALIDATION_STATUS="AMBIGUOUS"
        ORPHAN_VALIDATION_REASON="Source directory is owned by root"
        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 1

    fi

    # --------------------------------------------------
    # Confirm ownership matches classification
    # --------------------------------------------------

    if [[ -z "${SOURCE_ACCOUNT_UID:-}" || "$owner_uid" != "$SOURCE_ACCOUNT_UID" ]]; then
        ORPHAN_VALIDATION_STATUS="AMBIGUOUS"
        ORPHAN_VALIDATION_REASON="Source UID changed after account classification"
        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 1

    fi

    if [[ -z "${SOURCE_ACCOUNT_GID:-}" || "$owner_gid" != "$SOURCE_ACCOUNT_GID" ]]; then
        ORPHAN_VALIDATION_STATUS="AMBIGUOUS"
        ORPHAN_VALIDATION_REASON="Source GID changed after account classification"
        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 1

    fi

    # --------------------------------------------------
    # Recheck current UID assignment
    # --------------------------------------------------

    # A currently assigned UID conflicts with the
    # orphaned-directory classification.
    #
    # An unresolved UID is not proof of historical
    # ownership or complete account absence.

    if /usr/bin/id -nu "$owner_uid" >/dev/null 2>&1; then

        ORPHAN_VALIDATION_STATUS="AMBIGUOUS"
        ORPHAN_VALIDATION_REASON="Source UID currently resolves to an account"
        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 1

    fi

    # --------------------------------------------------
    # Inspect Desktop and Documents
    # --------------------------------------------------

    for folder_name in Desktop Documents; do

        source_folder="${source_home}/${folder_name}"

        # Reject symbolic-link source folders.

        if [[ -L "$source_folder" ]]; then

            ORPHAN_VALIDATION_STATUS="AMBIGUOUS"
            ORPHAN_VALIDATION_REASON="Symbolic-link source folder: ${folder_name}"

            logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
            return 1

        fi

        # Missing folders are allowed individually.

        if [[ ! -e "$source_folder" ]]; then
            logMe "INFO: ${folder_name} directory is missing."
            continue

        fi

        # Reject unexpected source-folder types.

        if [[ ! -d "$source_folder" ]]; then

            ORPHAN_VALIDATION_STATUS="AMBIGUOUS"
            ORPHAN_VALIDATION_REASON="Unexpected source-folder type: ${folder_name}"
            logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
            return 1

        fi

        (( available_folders++ ))

        logMe "Inspecting orphaned ${folder_name} directory."

        # --------------------------------------------------
        # Inventory and ownership validation
        # --------------------------------------------------

        folder_count=0
        folder_mismatches=0
        folder_unsupported=0

        inspection_failed=false
        inventory_file=""

        logMe "Building read-only inventory for ${folder_name}."

        # --------------------------------------------------
        # Create protected temporary inventory
        # --------------------------------------------------

        inventory_file=$(/usr/bin/mktemp "/private/var/tmp/MoveDesktopDocs.orphan.XXXXXXXX")

        if (( $? != 0 )) ||
        [[ -z "$inventory_file" || ! -f "$inventory_file" ]]; then

            ORPHAN_VALIDATION_STATUS="UNKNOWN"
            ORPHAN_VALIDATION_REASON="Unable to create inventory for ${folder_name}"
            logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
            return 2
        fi

        if ! /bin/chmod 600 "$inventory_file"; then

            ORPHAN_VALIDATION_STATUS="UNKNOWN"
            ORPHAN_VALIDATION_REASON="Unable to secure inventory for ${folder_name}"

            logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"

            /bin/rm -f "$inventory_file"
            return 2
        fi

        # --------------------------------------------------
        # Build NUL-delimited filesystem inventory
        # --------------------------------------------------

        # macOS find uses physical traversal by default.
        # Symbolic links are inventoried but not followed.

        if ! /usr/bin/find "$source_folder" -print0 > "$inventory_file"; then

            ORPHAN_VALIDATION_STATUS="UNKNOWN"
            ORPHAN_VALIDATION_REASON="Filesystem inventory failed: ${folder_name}"
            logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
            /bin/rm -f "$inventory_file"
            return 2
        fi

        # --------------------------------------------------
        # Inspect every filesystem object
        # --------------------------------------------------

        while IFS= read -r -d '' source_item; do

            # --------------------------------------------------
            # Confirm object still exists
            # --------------------------------------------------

            if [[ ! -e "$source_item" && ! -L "$source_item" ]]; then

                logMe "ERROR: Source object disappeared during inspection."
                logMe "ITEM: ${source_item}"

                inspection_failed=true
                break
            fi

            # --------------------------------------------------
            # Reject symbolic links
            # --------------------------------------------------

            if [[ -L "$source_item" ]]; then
                (( folder_count++ ))
                (( folder_unsupported++ ))
                logMe "WARNING: Symbolic link detected."
                logMe "ITEM: ${source_item}"

                continue
            fi

            # --------------------------------------------------
            # Inspect filesystem metadata
            # --------------------------------------------------

            item_metadata=$(/usr/bin/stat -f "%u:%g:%HT" "$source_item" 2>/dev/null)
            stat_status=$?

            if (( stat_status != 0 )) || [[ -z "$item_metadata" ]]; then
                logMe "ERROR: Unable to inspect source object."
                logMe "ITEM: ${source_item}"
                logMe "STAT STATUS: ${stat_status}"
                inspection_failed=true
                break
            fi

            # --------------------------------------------------
            # Parse metadata
            # --------------------------------------------------

            metadata_fields=("${(@s/:/)item_metadata}")

            if (( ${#metadata_fields[@]} != 3 )); then
                logMe "ERROR: Unexpected filesystem metadata format."
                logMe "ITEM: ${source_item}"
                inspection_failed=true
                break
            fi

            item_uid="${metadata_fields[1]}"
            item_gid="${metadata_fields[2]}"
            item_type="${metadata_fields[3]}"

            # --------------------------------------------------
            # Validate numeric ownership
            # --------------------------------------------------

            if [[ "$item_uid" != <-> || "$item_gid" != <-> ]]; then
                logMe "ERROR: Invalid numeric filesystem ownership."
                logMe "ITEM: ${source_item}"
                inspection_failed=true
                break
            fi

            # --------------------------------------------------
            # Count examined object
            # --------------------------------------------------

            (( folder_count++ ))

            # --------------------------------------------------
            # Compare ownership
            # --------------------------------------------------

            if [[ "$item_uid" != "$owner_uid" || "$item_gid" != "$owner_gid" ]]; then
                (( folder_mismatches++ ))
                logMe "WARNING: Ownership mismatch detected."
                logMe "ITEM: ${source_item}"
                logMe "EXPECTED: ${owner_uid}:${owner_gid}"
                logMe "ACTUAL: ${item_uid}:${item_gid}"

            fi

            # --------------------------------------------------
            # Validate filesystem object type
            # --------------------------------------------------

            case "$item_type" in

                "Regular File"|"Directory")
                    ;;

                *)
                    (( folder_unsupported++ ))

                    logMe "WARNING: Unsupported filesystem object."
                    logMe "ITEM: ${source_item}"
                    logMe "TYPE: ${item_type}"
                    ;;

            esac

        done < "$inventory_file"

        # --------------------------------------------------
        # Remove temporary inventory
        # --------------------------------------------------

        if ! /bin/rm -f "$inventory_file"; then

            ORPHAN_VALIDATION_STATUS="UNKNOWN"
            ORPHAN_VALIDATION_REASON="Unable to remove temporary inventory"
            logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
            return 2
        fi

        inventory_file=""

        # --------------------------------------------------
        # Handle inspection failure
        # --------------------------------------------------

        if [[ "$inspection_failed" == true ]]; then

            ORPHAN_VALIDATION_STATUS="UNKNOWN"
            ORPHAN_VALIDATION_REASON="Incomplete filesystem inspection: ${folder_name}"

            logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
            return 2
        fi

        # --------------------------------------------------
        # Update aggregate counters
        # --------------------------------------------------

        (( object_count += folder_count ))
        (( mismatch_count += folder_mismatches ))
        (( unsupported_count += folder_unsupported ))

        logMe "${folder_name} objects examined: ${folder_count}"
        logMe "${folder_name} ownership mismatches: ${folder_mismatches}"
        logMe "${folder_name} unsupported objects: ${folder_unsupported}"
    done

    # --------------------------------------------------
    # Record inventory results
    # --------------------------------------------------

    ORPHAN_OBJECT_COUNT="$object_count"
    ORPHAN_OWNERSHIP_MISMATCHES="$mismatch_count"

    logMe "Total objects examined: ${object_count}"
    logMe "Total ownership mismatches: ${mismatch_count}"
    logMe "Total unsupported objects: ${unsupported_count}"

    # --------------------------------------------------
    # Require at least one available folder
    # --------------------------------------------------

    if (( available_folders == 0 )); then

        ORPHAN_VALIDATION_STATUS="UNKNOWN"
        ORPHAN_VALIDATION_REASON="No Desktop or Documents directories available"

        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 2

    fi

    # --------------------------------------------------
    # Reject ownership mismatches
    # --------------------------------------------------

    if (( mismatch_count != 0 )); then

        ORPHAN_VALIDATION_STATUS="AMBIGUOUS"
        ORPHAN_VALIDATION_REASON="Mixed ownership detected in source folders"

        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 1

    fi

    # --------------------------------------------------
    # Reject unsupported filesystem objects
    # --------------------------------------------------

    if (( unsupported_count != 0 )); then

        ORPHAN_VALIDATION_STATUS="AMBIGUOUS"
        ORPHAN_VALIDATION_REASON="Unsupported filesystem objects detected"

        logMe "ERROR: ${ORPHAN_VALIDATION_REASON}"
        return 1

    fi

    # --------------------------------------------------
    # Final validation result
    # --------------------------------------------------

    ORPHAN_VALIDATION_STATUS="VALIDATED_CANDIDATE"
    ORPHAN_VALIDATION_REASON="Preliminary structural and ownership checks passed"
    ORPHAN_CLEANUP_ELIGIBLE=false

    logMe "SUCCESS: Orphaned directory candidate validated."
    logMe "Validation status: ${ORPHAN_VALIDATION_STATUS}"
    logMe "Validation reason: ${ORPHAN_VALIDATION_REASON}"
    logMe "WARNING: Historical ownership has not been established."
    logMe "WARNING: Source deletion remains prohibited."

    return 0
}

function check_source_folder_contents ()
{
    # PURPOSE:
    # Determine whether the selected user's Desktop and
    # Documents directories contain recoverable data.
    #
    # SECURITY:
    # - Read-only filesystem inspection.
    # - Requires root privileges.
    # - Validates the selected home directory.
    # - Rejects symbolic-link source directories.
    # - Detects hidden files and nested directories.
    # - Fails closed on inventory errors.
    # - Does not modify source or destination data.
    #
    # RETURN:
    # 0 = At least one folder contains recoverable data.
    # 1 = No recoverable data or validation failure.
    #
    # OUTPUT VARIABLES:
    # DESKTOP_HAS_CONTENTS
    # DOCUMENTS_HAS_CONTENTS
    # DESKTOP_RECOVERY_STATUS
    # DOCUMENTS_RECOVERY_STATUS

    emulate -L zsh
    setopt local_options pipe_fail

    local source_home="${USER_DIR%/}"
    local folder_name
    local source_folder
    local inventory_file=""
    local item
    local item_count
    local eligible_count=0

    DESKTOP_HAS_CONTENTS=false
    DOCUMENTS_HAS_CONTENTS=false

    DESKTOP_RECOVERY_STATUS="Not Processed"
    DOCUMENTS_RECOVERY_STATUS="Not Processed"

    logMe "Checking selected source folders for recoverable data."

    # --------------------------------------------------
    # Validate selected user
    # --------------------------------------------------

    if [[ -z "${SOURCE_USER:-}" || "$SOURCE_USER" == "." || "$SOURCE_USER" == ".." || "$SOURCE_USER" == */* ||
          "$source_home" != "/Users/${SOURCE_USER}" || ! -d "$source_home" || -L "$source_home" ]]; then
        logMe "ERROR: Invalid selected source directory."
        return 1
    fi

    # --------------------------------------------------
    # Inspect Desktop and Documents
    # --------------------------------------------------

    for folder_name in Desktop Documents; do

        source_folder="${source_home}/${folder_name}"
        item_count=0

        # Reject symbolic-link source folders.

        if [[ -L "$source_folder" ]]; then
            logMe "ERROR: Source folder is a symbolic link: ${source_folder}"
            return 1
        fi

        # Handle missing folders.

        if [[ ! -e "$source_folder" ]]; then
            logMe "INFO: ${folder_name} directory does not exist."
            if [[ "$folder_name" == "Desktop" ]]; then
                DESKTOP_RECOVERY_STATUS="Not Available"
            else
                DOCUMENTS_RECOVERY_STATUS="Not Available"
            fi
            continue
        fi

        # Reject unexpected filesystem objects.

        if [[ ! -d "$source_folder" ]]; then
            logMe "ERROR: Source folder is not a directory: ${source_folder}"
            return 1
        fi

        # --------------------------------------------------
        # Create temporary inventory
        # --------------------------------------------------

        inventory_file=$(/usr/bin/mktemp "/private/var/tmp/MoveDesktopDocs.contents.XXXXXXXX") || {
            logMe "ERROR: Unable to create source inventory."
            return 1
        }

        if ! /bin/chmod 600 "$inventory_file"; then
            logMe "ERROR: Unable to secure source inventory."
            /bin/rm -f "$inventory_file"
            return 1
        fi

        # --------------------------------------------------
        # Inventory source contents
        # --------------------------------------------------

        if ! /usr/bin/find "$source_folder" -mindepth 1 -print0 > "$inventory_file"; then
            logMe "ERROR: Unable to inventory ${folder_name}."
            /bin/rm -f "$inventory_file"
            return 1
        fi

        # --------------------------------------------------
        # Count filesystem objects
        # --------------------------------------------------

        while IFS= read -r -d '' item; do
            (( item_count++ ))
            # Reject symbolic links and unsupported objects.
            # The current deletion routine does not support
            # these safely.

            if [[ -L "$item" ]]; then

                logMe "ERROR: Symbolic link found in ${folder_name}."
                logMe "ITEM: ${item}"
                /bin/rm -f "$inventory_file"
                return 1
            fi

            if [[ ! -f "$item" && ! -d "$item" ]]; then
                logMe "ERROR: Unsupported filesystem object."
                logMe "ITEM: ${item}"
                /bin/rm -f "$inventory_file"
                return 1
            fi

        done < "$inventory_file"

        # --------------------------------------------------
        # Remove temporary inventory
        # --------------------------------------------------

        if ! /bin/rm -f "$inventory_file"; then
            logMe "ERROR: Unable to remove source inventory."
            return 1
        fi

        inventory_file=""

        # --------------------------------------------------
        # Record folder status
        # --------------------------------------------------

        if (( item_count == 0 )); then

            logMe "INFO: ${folder_name} is empty."

            if [[ "$folder_name" == "Desktop" ]]; then
                DESKTOP_RECOVERY_STATUS="Empty - Nothing to Recover"
            else
                DOCUMENTS_RECOVERY_STATUS="Empty - Nothing to Recover"
            fi

        else

            logMe "INFO: ${folder_name} contains ${item_count} filesystem objects."
            (( eligible_count++ ))
            if [[ "$folder_name" == "Desktop" ]]; then
                DESKTOP_HAS_CONTENTS=true
                DESKTOP_RECOVERY_STATUS="Ready for Recovery"
            else
                DOCUMENTS_HAS_CONTENTS=true
                DOCUMENTS_RECOVERY_STATUS="Ready for Recovery"
            fi

        fi

    done

    # --------------------------------------------------
    # Final result
    # --------------------------------------------------

    if (( eligible_count == 0 )); then

        logMe "INFO: No recoverable Desktop or Documents contents found."
        logMe "INFO: Recovery will not proceed."
        return 1
    fi

    logMe "SUCCESS: Source content preflight passed."
    logMe "INFO: Eligible source folders: ${eligible_count}"
    return 0
}

function confirm_recovery ()
{
    # PURPOSE:
    # Display a SwiftDialog confirmation screen before
    # beginning Desktop and Documents recovery.
    #
    # SECURITY:
    # - Requires explicit administrator confirmation.
    # - Displays the selected source and destination.
    # - Does not modify any filesystem objects.
    # - Treats Cancel, Escape, and dialog errors as failure.
    #
    # RETURN:
    # 0 = Administrator confirmed recovery.
    # 1 = Cancelled or validation failed.

    emulate -L zsh

    local source_home="${USER_DIR%/}"
    local dest_root="${DEST_DIR%/}"
    local dest_folder="${dest_root}/${SOURCE_USER}"
    local desktop_status="Not Available"
    local documents_status="Not Available"
    local confirmation_message
    local dialog_status
    local -a MainDialogBody

    if [[ "$source_home" != "/Users/${SOURCE_USER}" || ! -d "$source_home" || -L "$source_home" ]]; then
        logMe "ERROR: Invalid source directory for confirmation."
        return 1
    fi

    if [[ "$dest_root" != "/Users/Shared" || ! -d "$dest_root" || -L "$dest_root" ]]; then
        logMe "ERROR: Invalid destination root."
        return 1
    fi


    # --------------------------------------------------
    # Determine recoverable source folders
    # --------------------------------------------------

    if [[ "${DESKTOP_HAS_CONTENTS:-false}" == true ]]; then
        desktop_status="Available"
    else
        desktop_status="Not Available / Empty"
    fi

    if [[ "${DOCUMENTS_HAS_CONTENTS:-false}" == true ]]; then
        documents_status="Available"
    else
        documents_status="Not Available / Empty"
    fi

    # At least one folder must contain recoverable data.

    if [[ "${DESKTOP_HAS_CONTENTS:-false}" != true && "${DOCUMENTS_HAS_CONTENTS:-false}" != true ]]; then
        logMe "ERROR: No eligible folders available for recovery."
        return 1
    fi


    # --------------------------------------------------
    # Construct confirmation message
    # --------------------------------------------------

    local cleanup_message

    # --------------------------------------------------
    # Describe cleanup behavior based on account type
    # --------------------------------------------------

    if [[ "${SOURCE_ACCOUNT_TYPE:-UNKNOWN}" == "ORPHANED_DIRECTORY" ]]; then
        cleanup_message="**This directory belongs to a removed account. Original files will be preserved after recovery and verification. Permanent deletion is not available.**"
    else
        cleanup_message="**After successful recovery and verification, you will be asked whether to permanently remove the original files.**"
    fi
    confirmation_message="### Confirm Data Recovery<br><br>Review the recovery details before continuing.<br><br>"
    confirmation_message+="**Selected User:** ${SOURCE_USER}<br><br>**Source:** ${source_home}<br><br>"
    confirmation_message+="**Destination:** ${dest_folder}<br><br>"
    confirmation_message+="**Folders to Recover**<br>- Desktop: **${desktop_status}**<br>- Documents: **${documents_status}**<br><br>"
    confirmation_message+="**Recovery Process**<br>"
    confirmation_message+="- Copy available Desktop and Documents files.<br>"
    confirmation_message+="- Verify file contents and macOS metadata.<br>"
    confirmation_message+="- Validate source cleanup eligibility.<br><br>"
    confirmation_message+="${cleanup_message}<br>Select **Begin Recovery** to continue or **Cancel** to exit."

    # --------------------------------------------------
    # Configure SwiftDialog
    # --------------------------------------------------

    MainDialogBody=(
        --message "$confirmation_message"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --ontop
        --icon "${SD_ICON_FILE}"
        --overlayicon "${OVERLAY_ICON}"
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "Confirm Data Recovery"
        --infobox "${SD_INFO_BOX_MSG}"
        --width 820
        --height 720
        --ignorednd
        --moveable
        --button1text "Begin Recovery"
        --button2text "Cancel"
    )

    # --------------------------------------------------
    # Display confirmation screen
    # --------------------------------------------------

    logMe "Displaying recovery confirmation dialog."
    logMe "Selected user: ${SOURCE_USER}"
    logMe "Source: ${source_home}"
    logMe "Destination: ${dest_folder}"

    "${SW_DIALOG}" "${MainDialogBody[@]}" >/dev/null 2>&1

    dialog_status=$?

    # --------------------------------------------------
    # Validate administrator response
    # --------------------------------------------------

    if (( dialog_status != 0 )); then

        logMe "INFO: Recovery cancelled or confirmation dialog failed."
        logMe "INFO: SwiftDialog exit status: ${dialog_status}"
        logMe "INFO: No recovery operations were started."
        return 1
    fi

    logMe "Administrator confirmed recovery."
    logMe "Proceeding to disk-space preflight."
    return 0
}

function confirm_source_deletion ()
{
    # PURPOSE:
    # Require explicit administrator authorization before
    # permanently deleting verified source files.
    #
    # RETURN:
    # 0 = Administrator explicitly approved deletion.
    # 1 = Cancelled, rejected, or dialog failure.
    #
    # SECURITY:
    # - Requires completed recovery verification.
    # - Requires source deletion to be enabled.
    # - Treats all nonzero dialog statuses as cancellation.
    # - Performs no filesystem modifications.

    emulate -L zsh

    local dialog_status=1
    local confirmation_message
    local -a MainDialogBody

    # --------------------------------------------------
    # Validate deletion authorization
    # --------------------------------------------------

    if [[ "${DELETE_SOURCE_FILES:-false}" != true ]]; then
        logMe "ERROR: Source deletion is disabled."
        return 1
    fi

    # --------------------------------------------------
    # Construct confirmation message
    # --------------------------------------------------

    confirmation_message="### Final Recovery Confirmation<br><br>"
    confirmation_message+="**Selected User:** ${SOURCE_USER}<br>"
    confirmation_message+="**Original Location:** ${USER_DIR}<br>"
    confirmation_message+="**Recovered Location:** ${DEST_DIR}/${SOURCE_USER}<br><br>"
    confirmation_message+="**WARNING: Permanent File Deletion**<br><br>"
    confirmation_message+="Continuing will permanently delete the original contents of all successfully recovered folders.<br><br>"
    confirmation_message+="The Desktop and Documents directories themselves will remain.<br><br>"
    confirmation_message+="**This operation cannot be undone through MoveDesktopDocs.**<br><br>"
    confirmation_message+="Select **Delete Originals** to proceed or **Keep Originals** to cancel."

    # --------------------------------------------------
    # Configure SwiftDialog
    # --------------------------------------------------

    MainDialogBody=(
        --message "$confirmation_message"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --ontop
        --icon "${SD_ICON_FILE}"
        --overlayicon "SF=exclamationmark.triangle.fill,color=red"
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "Final Recovery Confirmation"
        --infobox "${SD_INFO_BOX_MSG}"
        --width 820
        --height 650
        --ignorednd
        --moveable
        --button1text "Delete Originals"
        --button2text "Keep Originals"
    )

    # --------------------------------------------------
    # Display confirmation
    # --------------------------------------------------

    logMe "Displaying final source deletion confirmation."
    logMe "Source: ${USER_DIR}"
    logMe "Destination: ${DEST_DIR}/${SOURCE_USER}"

    "${SW_DIALOG}" "${MainDialogBody[@]}" >/dev/null 2>&1
    dialog_status=$?

    # Only explicit confirmation is accepted.

    if (( dialog_status != 0 )); then

        logMe "INFO: Source deletion was not authorized."
        logMe "INFO: SwiftDialog exit status: ${dialog_status}"
        logMe "INFO: Original files remain untouched."
        return 1
    fi

    logMe "WARNING: Administrator explicitly authorized source deletion."
    return 0
}

function check_disk_space ()
{
    # PURPOSE:
    # Verify sufficient destination disk space exists
    # before recovering Desktop and Documents.
    #
    # SECURITY:
    # - Read-only filesystem inspection.
    # - Validates source and destination paths.
    # - Calculates combined source requirements.
    # - Includes configurable safety margin.
    # - Preserves minimum free-space reserve.
    # - Fails closed on errors.
    #
    # RETURN:
    # 0 = Sufficient estimated disk space available.
    # 1 = Insufficient space or validation failure.

    emulate -L zsh
    setopt local_options pipe_fail

    local source_home="${USER_DIR%/}"
    local dest_root="${DEST_DIR%/}"
    local desktop_folder="${source_home}/Desktop"
    local documents_folder="${source_home}/Documents"
    local desktop_kb=0
    local documents_kb=0
    local total_source_kb=0
    local available_kb=0
    local required_kb=0
    local buffer_kb=0
    local reserve_kb=0
    local buffer_percent
    local reserve_gb
    local size_output
    local df_output
    local source_display
    local available_display
    local required_display
    local buffer_display
    local reserve_display

    local -a source_folders

    logMe "Starting disk-space preflight check."

    # --------------------------------------------------
    # Validate configuration
    # --------------------------------------------------

    buffer_percent="${DISK_SPACE_BUFFER_PERCENT:-25}"
    reserve_gb="${DISK_SPACE_MIN_FREE_GB:-1}"

    if [[ "$buffer_percent" != <-> || "$reserve_gb" != <-> ]]; then
        logMe "ERROR: Invalid disk-space configuration."
        return 1
    fi

    if (( buffer_percent < 0 || buffer_percent > 100 )); then
        logMe "ERROR: Disk-space buffer must be between 0 and 100 percent."
        return 1
    fi

    if (( reserve_gb < 1 || reserve_gb > 100 )); then
        logMe "ERROR: Free-space reserve must be between 1 and 100 GB."
        return 1
    fi

    # --------------------------------------------------
    # Validate source directory
    # --------------------------------------------------

    if [[ "$source_home" != /Users/* || "$source_home" == "/Users" || ! -d "$source_home" || -L "$source_home" ]]; then
        logMe "ERROR: Invalid source home directory."
        return 1
    fi

    if [[ "${source_home:h}" != "/Users" ]]; then
        logMe "ERROR: Source must be directly beneath /Users."
        return 1
    fi

    # --------------------------------------------------
    # Validate destination filesystem
    # --------------------------------------------------

    if [[ "$dest_root" != "/Users/Shared" || ! -d "$dest_root" || -L "$dest_root" ]]; then
        logMe "ERROR: Invalid destination root."
        return 1
    fi

    # --------------------------------------------------
    # Discover source folders
    # --------------------------------------------------

    source_folders=()

    if [[ -L "$desktop_folder" ]]; then
        logMe "ERROR: Desktop is a symbolic link."
        return 1
    fi

    if [[ -d "$desktop_folder" ]]; then
        source_folders+=("$desktop_folder")
    elif [[ -e "$desktop_folder" ]]; then
        logMe "ERROR: Desktop exists but is not a directory."
        return 1
    fi

    if [[ -L "$documents_folder" ]]; then
        logMe "ERROR: Documents is a symbolic link."
        return 1
    fi

    if [[ -d "$documents_folder" ]]; then
        source_folders+=("$documents_folder")
    elif [[ -e "$documents_folder" ]]; then
        logMe "ERROR: Documents exists but is not a directory."
        return 1
    fi

    if (( ${#source_folders[@]} == 0 )); then
        logMe "ERROR: No eligible source folders found."
        return 1
    fi

    # --------------------------------------------------
    # Calculate Desktop size
    # --------------------------------------------------

    if [[ -d "$desktop_folder" ]]; then

        size_output=$(/usr/bin/du -sk "$desktop_folder" 2>/dev/null)
        if (( $? != 0 )); then
            logMe "ERROR: Unable to calculate Desktop size."
            return 1
        fi

        desktop_kb="${size_output%%[[:space:]]*}"

        if [[ "$desktop_kb" != <-> ]]; then
            logMe "ERROR: Invalid Desktop size returned."
            return 1
        fi

        logMe "Desktop size: ${desktop_kb} KB"

    fi

    # --------------------------------------------------
    # Calculate Documents size
    # --------------------------------------------------

    if [[ -d "$documents_folder" ]]; then

        size_output=$(/usr/bin/du -sk "$documents_folder" 2>/dev/null)
        if (( $? != 0 )); then
            logMe "ERROR: Unable to calculate Documents size."
            return 1
        fi

        documents_kb="${size_output%%[[:space:]]*}"

        if [[ "$documents_kb" != <-> ]]; then
            logMe "ERROR: Invalid Documents size returned."
            return 1
        fi

        logMe "Documents size: ${documents_kb} KB"

    fi

    # --------------------------------------------------
    # Validate combined source size
    # --------------------------------------------------

    (( total_source_kb = desktop_kb + documents_kb ))

    if (( total_source_kb < 0 )); then
        logMe "ERROR: Invalid combined source size."
        return 1
    fi

    if (( total_source_kb == 0 )); then
        logMe "INFO: Source directories report zero allocated KB."
        logMe "INFO: Continuing with configured free-space reserve."
    fi

    # --------------------------------------------------
    # Determine available destination space
    # --------------------------------------------------

    # df -Pk provides 1024-byte block counts.
    # Field 4 contains available blocks.

    df_output=$(/bin/df -Pk "$dest_root" 2>/dev/null )
    if (( $? != 0 )); then
        logMe "ERROR: Unable to determine available disk space."
        return 1
    fi

    available_kb=$(print -r -- "$df_output" | /usr/bin/awk 'END { print $4 }')

    if [[ "$available_kb" != <-> ]]; then
        logMe "ERROR: Invalid available disk-space value."
        return 1
    fi

    # --------------------------------------------------
    # Calculate required storage
    # --------------------------------------------------

    # Round the percentage buffer upward.

    (( buffer_kb = (total_source_kb * buffer_percent + 99) / 100 ))

    # Convert configured GiB reserve to KiB.

    (( reserve_kb = reserve_gb * 1024 * 1024 ))

    # Total required available capacity.

    (( required_kb = total_source_kb + buffer_kb + reserve_kb ))

    # --------------------------------------------------
    # Format values for logging
    # --------------------------------------------------

    source_display=$(/usr/bin/awk -v kb="$total_source_kb" 'BEGIN { printf "%.2f GB", kb / 1048576 }')
    available_display=$(/usr/bin/awk -v kb="$available_kb" 'BEGIN { printf "%.2f GB", kb / 1048576 }')
    required_display=$(/usr/bin/awk -v kb="$required_kb" 'BEGIN { printf "%.2f GB", kb / 1048576 }')
    buffer_display=$(/usr/bin/awk -v kb="$buffer_kb" 'BEGIN { printf "%.2f GB", kb / 1048576 }')
    reserve_display=$(/usr/bin/awk -v kb="$reserve_kb" 'BEGIN { printf "%.2f GB", kb / 1048576 }')

    # --------------------------------------------------
    # Log preflight results
    # --------------------------------------------------

    logMe "Disk-space preflight results:"
    logMe "Source data: ${source_display}"
    logMe "Safety buffer: ${buffer_display} (${buffer_percent}%)"
    logMe "Minimum free-space reserve: ${reserve_display}"
    logMe "Total required space: ${required_display}"
    logMe "Available destination space: ${available_display}"

    # --------------------------------------------------
    # Verify sufficient available capacity
    # --------------------------------------------------

    if (( available_kb < required_kb )); then

        logMe "ERROR: Insufficient disk space for recovery."
        logMe "ERROR: Required: ${required_display}"
        logMe "ERROR: Available: ${available_display}"
        logMe "INFO: Recovery will not proceed."
        return 1
    fi

    logMe "SUCCESS: Disk-space preflight passed."
    logMe "INFO: Sufficient estimated capacity is available."
    return 0
}

function create_dest_folder ()
{
    # PURPOSE:
    # Create a destination for recovered user data.
    #
    # SECURITY:
    # - Root ownership
    # - No recursive permission changes
    # - Reject symbolic links
    # - Reject unexpected existing objects
    # - Fail closed on errors

    local dest_root="${DEST_DIR%/}"
    local dest_folder="${dest_root}/${SOURCE_USER}"

    # if [[ -z "$SOURCE_USER" ||
    #       "$SOURCE_USER" == "." ||
    #       "$SOURCE_USER" == ".." ||
    #       "$SOURCE_USER" == */* ]]; then
    #     logMe "ERROR: Invalid source user."
    #     return 1
    # fi

    if [[ "$dest_root" != "/Users/Shared" || ! -d "$dest_root" || -L "$dest_root" ]]; then
        logMe "ERROR: Invalid destination root."
        return 1
    fi

    if [[ -L "$dest_folder" ]]; then
        logMe "ERROR: Destination is a symbolic link."
        return 1
    fi

    if [[ -e "$dest_folder" && ! -d "$dest_folder" ]]; then
        logMe "ERROR: Destination is not a directory."
        return 1
    fi

    if [[ ! -d "$dest_folder" ]]; then

        if ! /bin/mkdir -m 700 "$dest_folder"; then
            logMe "ERROR: Unable to create destination."
            return 1
        fi

    else

        # Do not take ownership of an existing directory
        # without inspecting its contents and permissions.

        logMe "ERROR: Destination already exists."
        logMe "Refusing to modify existing recovered data."
        return 1

    fi

    if ! /usr/sbin/chown root:wheel "$dest_folder"; then
        logMe "ERROR: Unable to assign ownership."
        return 1
    fi

    if ! /bin/chmod 700 "$dest_folder"; then
        logMe "ERROR: Unable to set permissions."
        return 1
    fi

    current_owner=$(/usr/bin/stat -f "%Su" "$dest_folder") || return 1
    current_mode=$(/usr/bin/stat -f "%Lp" "$dest_folder") || return 1

    if [[ "$current_owner" != "root" || "$current_mode" != "700" ]]; then
        logMe "ERROR: Destination verification failed."
        return 1
    fi

    logMe "Destination successfully created: ${dest_folder}"

    return 0
}

function validate_recovery_destination ()
{
    # PURPOSE:
    # Validate the security of the top-level recovery
    # destination created by MoveDesktopDocs.
    #
    # SECURITY:
    # - Requires root privileges.
    # - Validates the selected username.
    # - Restricts destination to /Users/Shared.
    # - Rejects symbolic-link path components.
    # - Requires root:wheel ownership.
    # - Requires POSIX permissions 700.
    # - Rejects ACL entries.
    # - Rejects unexpected filesystem flags.
    # - Performs no filesystem modifications.
    # - Fails closed on inspection errors.
    #
    # RETURN:
    # 0 = Destination security validation passed.
    # 1 = Security mismatch or inspection failure.
    #
    # NOTE:
    # This validates only the recovery root.
    # It does not verify recovered file contents.

    emulate -L zsh
    setopt local_options pipe_fail

    # --------------------------------------------------
    # Destination Identity Variables
    # --------------------------------------------------

    local validation_mode="${1:-verify}"
    local current_identity=""
    local identity_status=0
    local source_user="${SOURCE_USER:-}"
    local dest_root="${DEST_DIR:-}"
    local dest_folder=""
    local dest_uid=""
    local dest_gid=""
    local dest_mode=""
    local dest_type=""
    local dest_flags=""
    local stat_output=""
    local ls_output=""
    local permissions_field=""
    local stat_status=0
    local ls_status=0
    local -a stat_fields
    # --------------------------------------------------
    # Destination Structure Validation Variables
    # --------------------------------------------------

    local expected_desktop=false
    local expected_documents=false
    local desktop_path=""
    local documents_path=""
    local destination_item=""
    local destination_name=""
    local expected_count=0
    local actual_count=0
    local -a destination_items

    # --------------------------------------------------
    # Validate Destination Inspection Mode
    # --------------------------------------------------

    case "$validation_mode" in

        capture|verify|verify_contents)
            ;;

        *)
            logMe "ERROR: Invalid destination validation mode."
            return 1
            ;;

    esac


    logMe "Starting recovery destination security validation."

    # --------------------------------------------------
    # Validate destination root
    # --------------------------------------------------

    dest_root="${dest_root%/}"

    if [[ "$dest_root" != "/Users/Shared" ]]; then
        logMe "ERROR: Unexpected destination root."
        return 1
    fi

    dest_folder="${dest_root}/${source_user}"

    # --------------------------------------------------
    # Validate directory structure
    # --------------------------------------------------

    local path_component

    for path_component in "/Users" "$dest_root" "$dest_folder"; do

        if [[ -L "$path_component" ]]; then
            logMe "ERROR: Symbolic-link destination component."
            logMe "PATH: ${path_component}"
            return 1
        fi

        if [[ ! -d "$path_component" ]]; then
            logMe "ERROR: Missing or invalid destination directory."
            logMe "PATH: ${path_component}"
            return 1
        fi

    done

    # --------------------------------------------------
    # Inspect recovery root metadata
    # --------------------------------------------------

    stat_output=$(/usr/bin/stat -f "%u:%g:%Lp:%HT:%Sf" "$dest_folder" 2>/dev/null) || {
        logMe "ERROR: Unable to inspect recovery destination."
        return 1
    }

    if (( stat_status != 0 )) || [[ -z "$stat_output" ]]; then
        logMe "ERROR: Unable to inspect recovery destination."
        return 1

    fi
    stat_fields=("${(@s/:/)stat_output}")

    if (( ${#stat_fields[@]} != 5 )); then
        logMe "ERROR: Unexpected destination metadata format."
        return 1

    fi

    dest_uid="${stat_fields[1]}"
    dest_gid="${stat_fields[2]}"
    dest_mode="${stat_fields[3]}"
    dest_type="${stat_fields[4]}"
    dest_flags="${stat_fields[5]}"

    # --------------------------------------------------
    # Validate numeric metadata
    # --------------------------------------------------

    if [[ "$dest_uid" != <-> || "$dest_gid" != <-> || "$dest_mode" != <-> ]]; then
        logMe "ERROR: Invalid destination metadata."
        return 1

    fi

    # --------------------------------------------------
    # Validate directory type
    # --------------------------------------------------

    if [[ "$dest_type" != "Directory" ]]; then
        logMe "ERROR: Recovery destination is not a directory."
        return 1
    fi

    # --------------------------------------------------
    # Validate ownership
    # --------------------------------------------------

    if [[ "$dest_uid" != "0" || "$dest_gid" != "0" ]]; then
        logMe "ERROR: Incorrect recovery destination ownership."
        logMe "EXPECTED: 0:0"
        logMe "ACTUAL: ${dest_uid}:${dest_gid}"
        return 1

    fi

    # --------------------------------------------------
    # Validate POSIX permissions
    # --------------------------------------------------

    if [[ "$dest_mode" != "700" ]]; then
        logMe "ERROR: Incorrect recovery destination permissions."
        logMe "EXPECTED: 700"
        logMe "ACTUAL: ${dest_mode}"
        return 1

    fi

    # --------------------------------------------------
    # Validate filesystem flags
    # --------------------------------------------------

    # Our tested recovery root reports FLAGS=-.
    # Any other value requires review.

    if [[ "$dest_flags" != "-" ]]; then
        logMe "ERROR: Unexpected destination filesystem flags."
        logMe "FLAGS: ${dest_flags}"
        return 1

    fi

    # --------------------------------------------------
    # Inspect destination ACLs
    # --------------------------------------------------

    ls_output=$(/bin/ls -ldeO "$dest_folder" 2>/dev/null) || {
        logMe "ERROR: Unable to inspect destination ACLs."
        return 1
    }

    # Extract the first permissions field.
    #
    # macOS ls uses + to indicate an ACL.
    # An @ indicator represents extended attributes
    # and is not automatically an ACL failure.

    permissions_field="${ls_output%%[[:space:]]*}"

    if [[ -z "$permissions_field" ]]; then
        logMe "ERROR: Unable to parse destination permissions."
        return 1

    fi

    # Reject ACL indicators.

    if [[ "$permissions_field" == *"+"* ]]; then
        logMe "ERROR: Unexpected ACL on recovery destination."
        return 1
    fi

    # --------------------------------------------------
    # Reject explicit ACL entries
    # --------------------------------------------------

    local acl_line=""

    while IFS= read -r acl_line; do
        if [[ "$acl_line" =~ '^[[:space:]]*[0-9]+:' ]]; then
            logMe "ERROR: Destination contains ACL entries."
            return 1
        fi

    done <<< "$ls_output"

    # --------------------------------------------------
    # Inspect Destination Filesystem Identity
    # --------------------------------------------------

    # Capture:
    # - Filesystem device number
    # - Inode number
    # - Filesystem object type

    current_identity=$(/usr/bin/stat -f "%d:%i:%HT" "$dest_folder" 2>/dev/null)
    identity_status=$?
    if (( identity_status != 0 )) || [[ -z "$current_identity" ]]; then
        logMe "ERROR: Unable to inspect destination identity."
        return 1
    fi

    # --------------------------------------------------
    # Capture Initial Destination Identity
    # --------------------------------------------------

    if [[ "$validation_mode" == "capture" ]]; then

        # Never silently replace an existing baseline.

        if [[ "${DESTINATION_IDENTITY_CAPTURED:-false}" == true || -n "${DESTINATION_IDENTITY:-}" || -n "${DESTINATION_IDENTITY_PATH:-}" ]]; then
            logMe "ERROR: Destination identity already captured."
            logMe "ERROR: Refusing to overwrite existing baseline."
            return 1
        fi

        # Record identity only after all destination
        # security checks have passed.

        DESTINATION_IDENTITY="$current_identity"
        DESTINATION_IDENTITY_PATH="$dest_folder"
        DESTINATION_IDENTITY_CAPTURED=true

        logMe "SUCCESS: Initial destination identity captured."
        logMe "Destination identity: ${DESTINATION_IDENTITY}"

    # --------------------------------------------------
    # Verify Previously Captured Identity
    # --------------------------------------------------

    else

        # Require a previously established baseline.

        if [[ "${DESTINATION_IDENTITY_CAPTURED:-false}" != true || -z "${DESTINATION_IDENTITY:-}" || -z "${DESTINATION_IDENTITY_PATH:-}" ]]; then
            logMe "ERROR: Destination identity baseline unavailable."
            logMe "ERROR: Destination verification prohibited."
            return 1
        fi

        # Ensure the selected destination has not changed.

        if [[ "$dest_folder" != "$DESTINATION_IDENTITY_PATH" ]]; then

            logMe "ERROR: Destination path differs from captured baseline."
            logMe "EXPECTED: ${DESTINATION_IDENTITY_PATH}"
            logMe "ACTUAL: ${dest_folder}"
            return 1

        fi

        # Compare current device, inode, and object type.

        if [[ "$current_identity" != "$DESTINATION_IDENTITY" ]]; then

            logMe "ERROR: Recovery destination identity changed."
            logMe "EXPECTED: ${DESTINATION_IDENTITY}"
            logMe "ACTUAL: ${current_identity}"
            logMe "ERROR: Source cleanup prohibited."
            return 1
        fi

        logMe "SUCCESS: Recovery destination identity verified."

    fi
    # --------------------------------------------------
    # Validate Recovered Folder Structure
    # --------------------------------------------------

    if [[ "$validation_mode" == "verify_contents" ]]; then

        logMe "Starting recovery destination folder-structure validation."

        # --------------------------------------------------
        # Determine expected recovered folders
        # --------------------------------------------------

        case "${DESKTOP_RECOVERY_STATUS:-}" in

            "Recovered and Verified")
                expected_desktop=true
                ;;

            "Not Available"|"Empty - Nothing to Recover")
                expected_desktop=false
                ;;

            *)
                logMe "ERROR: Unexpected Desktop recovery status."
                logMe "STATUS: ${DESKTOP_RECOVERY_STATUS:-Unset}"
                return 1
                ;;

        esac

        case "${DOCUMENTS_RECOVERY_STATUS:-}" in

            "Recovered and Verified")
                expected_documents=true
                ;;

            "Not Available"|"Empty - Nothing to Recover")
                expected_documents=false
                ;;

            *)
                logMe "ERROR: Unexpected Documents recovery status."
                logMe "STATUS: ${DOCUMENTS_RECOVERY_STATUS:-Unset}"
                return 1
                ;;

        esac

        # --------------------------------------------------
        # Require at least one recovered folder
        # --------------------------------------------------

        if [[ "$expected_desktop" != true &&
            "$expected_documents" != true ]]; then

            logMe "ERROR: No successfully recovered folders available."
            logMe "ERROR: Destination structure validation prohibited."

            return 1

        fi

        # --------------------------------------------------
        # Establish expected destination paths
        # --------------------------------------------------

        desktop_path="${dest_folder}/Desktop"
        documents_path="${dest_folder}/Documents"

        # --------------------------------------------------
        # Validate Desktop destination
        # --------------------------------------------------

        if [[ "$expected_desktop" == true ]]; then

            if [[ -L "$desktop_path" || ! -d "$desktop_path" ]]; then
                logMe "ERROR: Expected Desktop destination is missing or unsafe."
                logMe "PATH: ${desktop_path}"
                return 1

            fi
            (( expected_count++ ))
            logMe "SUCCESS: Expected Desktop destination exists."

        else

            if [[ -e "$desktop_path" || -L "$desktop_path" ]]; then
                logMe "ERROR: Unexpected Desktop destination exists."
                logMe "PATH: ${desktop_path}"
                return 1
            fi
            logMe "INFO: Desktop destination correctly absent."
        fi

        # --------------------------------------------------
        # Validate Documents destination
        # --------------------------------------------------

        if [[ "$expected_documents" == true ]]; then
            if [[ -L "$documents_path" || ! -d "$documents_path" ]]; then
                logMe "ERROR: Expected Documents destination is missing or unsafe."
                logMe "PATH: ${documents_path}"
                return 1
            fi
            (( expected_count++ ))
            logMe "SUCCESS: Expected Documents destination exists."
        else
            if [[ -e "$documents_path" || -L "$documents_path" ]]; then
                logMe "ERROR: Unexpected Documents destination exists."
                logMe "PATH: ${documents_path}"
                return 1
            fi
            logMe "INFO: Documents destination correctly absent."
        fi

        # --------------------------------------------------
        # Inventory immediate destination children
        # --------------------------------------------------

        # Zsh glob qualifiers:
        #
        # D = Include hidden entries.
        # N = Return an empty list when no matches exist.
        #
        # This inspects only immediate children.
        # It does not descend into recovered folders.

        destination_items=("$dest_folder"/*(DN))

        # --------------------------------------------------
        # Inspect each destination object
        # --------------------------------------------------

        for destination_item in "${destination_items[@]}"; do
            (( actual_count++ ))
            destination_name="${destination_item:t}"
            case "$destination_name" in

                Desktop)

                    if [[ "$expected_desktop" != true ]]; then
                        logMe "ERROR: Unexpected Desktop destination."
                        return 1
                    fi

                    ;;

                Documents)

                    if [[ "$expected_documents" != true ]]; then
                        logMe "ERROR: Unexpected Documents destination."
                        return 1
                    fi

                    ;;

                *)

                    logMe "ERROR: Unexpected destination object detected."
                    logMe "ITEM: ${destination_item}"
                    return 1
                    ;;

            esac

            # --------------------------------------------------
            # Reject symbolic links and unexpected object types
            # --------------------------------------------------

            if [[ -L "$destination_item" || ! -d "$destination_item" ]]; then
                logMe "ERROR: Unsafe destination object detected."
                logMe "ITEM: ${destination_item}"
                return 1
            fi
        done

        # --------------------------------------------------
        # Compare expected and actual folder counts
        # --------------------------------------------------

        if (( actual_count != expected_count )); then

            logMe "ERROR: Destination folder count mismatch."
            logMe "EXPECTED: ${expected_count}"
            logMe "ACTUAL: ${actual_count}"

            return 1

        fi

        # --------------------------------------------------
        # Report successful structure validation
        # --------------------------------------------------

        logMe "SUCCESS: Recovery destination folder structure verified."
        logMe "Expected destination folders: ${expected_count}"
        logMe "Actual destination folders: ${actual_count}"
        logMe "Unexpected destination objects: 0"

    fi
    # --------------------------------------------------
    # Report successful validation
    # --------------------------------------------------

    logMe "SUCCESS: Recovery destination security validation passed."

    logMe "Destination: ${dest_folder}"
    logMe "Owner UID: ${dest_uid}"
    logMe "Group GID: ${dest_gid}"
    logMe "Permissions: ${dest_mode}"
    logMe "Filesystem flags: ${dest_flags}"
    logMe "ACL entries: None detected"

    return 0
}

function move_folder_to_dest ()
{
    # PURPOSE:
    # Safely copy and verify Desktop or Documents.
    #
    # SECURITY:
    # - Requires root privileges.
    # - Only accepts Desktop or Documents.
    # - Validates source and destination paths.
    # - Rejects symbolic-link source/destination directories.
    # - Refuses to overwrite existing destination contents.
    # - Preserves macOS metadata using Apple's rsync -E option.
    # - Verifies file contents using checksums.
    # - Requires zero outstanding rsync differences.
    # - Never deletes original files.
    #
    # RETURN:
    # 0 = Copy and verification successful
    # 1 = Validation, copy, or verification failed
    #
    # NOTE:
    # This is a COPY-ONLY implementation.
    # Source deletion will be handled separately.

    local folder_name="${1:-}"
    local source_folder
    local dest_root
    local user_dest
    local dest_folder
    local verify_file
    local copy_status
    local verify_status
    local differences
    local source_real
    local home_real
    local dest_real

    # --------------------------------------------------
    # Validate requested folder
    # --------------------------------------------------

    case "$folder_name" in
        Desktop|Documents)
            ;;
        *)
            logMe "ERROR: Invalid migration folder: ${folder_name}"
            return 1
            ;;
    esac

    # --------------------------------------------------
    # Construct paths
    # --------------------------------------------------

    dest_root="${DEST_DIR%/}"
    source_folder="${USER_DIR%/}/${folder_name}"
    user_dest="${dest_root}/${SOURCE_USER}"
    dest_folder="${user_dest}/${folder_name}"

    logMe "Preparing migration for ${folder_name}"
    logMe "Source: ${source_folder}"
    logMe "Destination: ${dest_folder}"

    # --------------------------------------------------
    # Validate destination root
    # --------------------------------------------------

    if [[ "$dest_root" != "/Users/Shared" ||
          ! -d "$dest_root" ||
          -L "$dest_root" ]]; then

        logMe "ERROR: Invalid destination root."
        return 1
    fi

    # --------------------------------------------------
    # Validate source
    # --------------------------------------------------

    if [[ ! -d "$source_folder" || -L "$source_folder" ]]; then
        logMe "ERROR: Source is missing or is a symbolic link."
        return 1
    fi

    if [[ ! -d "$USER_DIR" || -L "$USER_DIR" ]]; then
        logMe "ERROR: Invalid user home directory."
        return 1
    fi

    home_real="${USER_DIR:A}"
    source_real="${source_folder:A}"

    if [[ "$source_real" != "${home_real}/${folder_name}" ]]; then
        logMe "ERROR: Source path validation failed."
        return 1
    fi

    # --------------------------------------------------
    # Validate user destination
    # --------------------------------------------------

    if [[ ! -d "$user_dest" || -L "$user_dest" ]]; then
        logMe "ERROR: User destination is missing or unsafe."
        return 1
    fi

    # Refuse to operate on an existing destination folder.
    # This prevents accidental overwriting or merging.

    if [[ -e "$dest_folder" || -L "$dest_folder" ]]; then
        logMe "ERROR: Destination folder already exists."
        logMe "ERROR: Refusing to overwrite existing data."
        return 1
    fi

    # --------------------------------------------------
    # Create destination folder
    # --------------------------------------------------

    logMe "Creating destination folder."

    if ! /bin/mkdir -m 700 "$dest_folder"; then
        logMe "ERROR: Unable to create destination folder."
        return 1
    fi

    dest_real="${dest_folder:A}"

    if [[ "$dest_real" != "${user_dest:A}/${folder_name}" ]]; then
        logMe "ERROR: Destination path validation failed."
        return 1
    fi

    # --------------------------------------------------
    # Copy files
    # --------------------------------------------------

    logMe "Copying ${folder_name} files..."

    # macOS-provided rsync:
    # -a = Archive mode
    # -E = Preserve extended attributes/resource forks
    # --checksum = Compare file contents using checksums

    /usr/bin/rsync -aE --checksum "${source_folder}/" "${dest_folder}/"

    copy_status=$?

    if (( copy_status != 0 )); then
        logMe "ERROR: rsync copy failed with status ${copy_status}."
        logMe "Original files have NOT been deleted."
        return 1
    fi

    logMe "Initial copy completed."

    # --------------------------------------------------
    # Create temporary verification file
    # --------------------------------------------------

    verify_file=$(/usr/bin/mktemp "/private/var/tmp/${SCRIPT_NAME}.verify.XXXXXXXX")
    if [[ -z "$verify_file" || ! -f "$verify_file" ]]; then
        logMe "ERROR: Unable to create verification file."
        return 1
    fi

    # --------------------------------------------------
    # Verify copied contents
    # --------------------------------------------------

    logMe "Performing checksum verification..."

    # Verify ordinary file contents without invoking
    # openrsync's extended-attribute dry-run handling.

    /usr/bin/rsync -acni "${source_folder}/" "${dest_folder}/" > "$verify_file" 2>&1
    verify_status=$?

    # First verify rsync completed successfully.

    if (( verify_status != 0 )); then

        logMe "ERROR: Verification failed with status ${verify_status}."

        while IFS= read -r line; do
            logMe "VERIFY: ${line}"
        done < "$verify_file"

        /bin/rm -f "$verify_file"
        logMe "Original files have NOT been deleted."
        return 1
    fi

    # Next verify that rsync reported no differences.
    # Exit status 0 alone does not mean the files match.

    if [[ -s "$verify_file" ]]; then

        logMe "ERROR: Verification detected differences."

        while IFS= read -r line; do
            logMe "VERIFY: ${line}"
        done < "$verify_file"

        /bin/rm -f "$verify_file"

        logMe "Original files have NOT been deleted."
        return 1
    fi

    # --------------------------------------------------
    # Clean up verification file
    # --------------------------------------------------

    if ! /bin/rm -f "$verify_file"; then
        logMe "WARNING: Unable to remove verification file."
    fi

    # --------------------------------------------------
    # Verify macOS metadata
    # --------------------------------------------------

    logMe "Verifying macOS metadata for ${folder_name}."
    if ! verify_macos_metadata "$source_folder" "$dest_folder"; then
        logMe "ERROR: macOS metadata verification failed for ${folder_name}."
        logMe "ERROR: Recovery cannot be marked fully verified."
        logMe "INFO: Original files remain untouched."
        return 1
    fi

    logMe "SUCCESS: macOS metadata verification passed for ${folder_name}."

    # --------------------------------------------------
    # Final result
    # --------------------------------------------------

    logMe "SUCCESS: ${folder_name} copy completed."
    logMe "SUCCESS: File-content checksum verification passed."
    logMe "SUCCESS: Supported macOS metadata checks passed."
    logMe "INFO: Original files remain untouched."

    return 0
}

function verify_macos_metadata ()
{
    # PURPOSE:
    # Perform read-only verification of macOS filesystem metadata.
    #
    # SECURITY:
    # - Fail closed on command errors.
    # - Reject symlink traversal through directory components.
    # - Never follow symbolic links during inventory.
    # - Compare symbolic link targets directly.
    # - Detect missing and unexpected destination items.
    # - Never modify source or destination contents.
    #
    # NOTE:
    # The destination root intentionally has different
    # ownership and permissions. These are not compared.
    #
    # RETURN:
    # 0 = All supported comparisons passed.
    # 1 = Verification failed.

    emulate -L zsh
    setopt local_options pipe_fail no_nomatch

    local source_root="${1:-}"
    local dest_root="${2:-}"

    local source_item
    local dest_item
    local relative_path
    local path_component
    local current_path

    local source_type
    local dest_type
    local source_stat
    local dest_stat
    local source_acl
    local dest_acl
    local source_attrs
    local dest_attrs
    local source_value
    local dest_value
    local source_link
    local dest_link
    local source_inventory=""
    local dest_inventory=""
    local attr
    local item_count=0
    local error_count=0
    local unexpected_count=0
    local metadata_status=0
    local -a attr_names
    local -a path_parts
    local source_acl_output=""
    local dest_acl_output=""
    local acl_line=""

    # --------------------------------------------------
    # Validate input
    # --------------------------------------------------

    if [[ -z "$source_root" || -z "$dest_root" ]]; then
        logMe "ERROR: Metadata verification requires two paths."
        return 1
    fi

    source_root="${source_root%/}"
    dest_root="${dest_root%/}"

    if [[ "$source_root" != /* || "$dest_root" != /* ]]; then
        logMe "ERROR: Metadata paths must be absolute."
        return 1
    fi

    # --------------------------------------------------
    # Validate directory components
    # --------------------------------------------------

    # Reject symlinks in any existing path component.
    # This prevents traversal through redirected directories.

    for current_path in "$source_root" "$dest_root"; do

        path_parts=("${(@s:/:)current_path}")
        path_component=""

        for attr in "${path_parts[@]}"; do
            [[ -z "$attr" ]] && continue
            if [[ "$attr" == "." || "$attr" == ".." ]]; then
                logMe "ERROR: Unsafe path component: ${current_path}"
                return 1
            fi

            path_component="${path_component}/${attr}"
            if [[ -L "$path_component" ]]; then
                logMe "ERROR: Symbolic link in directory path: ${path_component}"
                return 1
            fi
        done
        if [[ ! -d "$current_path" ]]; then
            logMe "ERROR: Directory unavailable: ${current_path}"
            return 1
        fi
    done

    # Prevent overlapping directories.

    if [[ "$source_root" == "$dest_root" || "$source_root" == "$dest_root/"* || "$dest_root" == "$source_root/"* ]]; then
        logMe "ERROR: Metadata verification paths overlap."
        return 1
    fi

    # --------------------------------------------------
    # Create temporary inventories
    # --------------------------------------------------

    source_inventory=$(/usr/bin/mktemp "/private/var/tmp/MoveDesktopDocs.source.XXXXXXXX") || {
        logMe "ERROR: Unable to create source inventory."
        return 1
    }

    dest_inventory=$(/usr/bin/mktemp "/private/var/tmp/MoveDesktopDocs.dest.XXXXXXXX") || {
        logMe "ERROR: Unable to create destination inventory."
        /bin/rm -f "$source_inventory"
        return 1
    }

    # Restrict access to inventory files.

    if ! /bin/chmod 600 "$source_inventory" "$dest_inventory"; then
        logMe "ERROR: Unable to secure inventory files."
        /bin/rm -f "$source_inventory" "$dest_inventory"
        return 1
    fi

    # --------------------------------------------------
    # Build inventories
    # --------------------------------------------------

    if ! /usr/bin/find -P "$source_root" -print0 > "$source_inventory"; then
        logMe "ERROR: Source inventory failed."
        /bin/rm -f "$source_inventory" "$dest_inventory"
        return 1
    fi

    if ! /usr/bin/find -P "$dest_root" -print0 > "$dest_inventory"; then
        logMe "ERROR: Destination inventory failed."
        /bin/rm -f "$source_inventory" "$dest_inventory"
        return 1
    fi

    logMe "Starting hardened macOS metadata verification."

    # --------------------------------------------------
    # Verify source inventory
    # --------------------------------------------------

    while IFS= read -r -d '' source_item; do

        (( item_count++ ))

        relative_path="${source_item#$source_root}"
        dest_item="${dest_root}${relative_path}"

        # ----------------------------------------------
        # Verify destination path components
        # ----------------------------------------------

        # Check every intermediate component before
        # accessing the destination item.

        current_path="$dest_root"

        path_parts=("${(@s:/:)relative_path}")

        local component_failed=false

        for attr in "${path_parts[@]}"; do
            [[ -z "$attr" ]] && continue
            if [[ "$attr" == "." || "$attr" == ".." ]]; then
                logMe "ERROR: Unsafe relative path: ${relative_path}"
                component_failed=true
                break
            fi

            current_path="${current_path}/${attr}"

            if [[ -L "$current_path" ]]; then

                # The final component may legitimately
                # be a symbolic link.
                #
                # Intermediate symlinks are forbidden.

                if [[ "$current_path" != "$dest_item" ]]; then
                    logMe "ERROR: Destination symlink traversal blocked: ${current_path}"
                    component_failed=true
                    break
                fi
            fi
        done

        if [[ "$component_failed" == true ]]; then
            (( error_count++ ))
            continue
        fi

        # ----------------------------------------------
        # Verify destination existence
        # ----------------------------------------------

        if [[ ! -e "$dest_item" && ! -L "$dest_item" ]]; then
            logMe "ERROR: Missing destination item: ${relative_path}"
            (( error_count++ ))
            continue
        fi

        # ----------------------------------------------
        # Compare object types
        # ----------------------------------------------

        source_type=$(/usr/bin/stat -f "%HT" "$source_item")
        if (( $? != 0 )); then
            logMe "ERROR: Unable to inspect source type: ${relative_path}"
            (( error_count++ ))
            continue
        fi

        dest_type=$(/usr/bin/stat -f "%HT" "$dest_item")
        if (( $? != 0 )); then
            logMe "ERROR: Unable to inspect destination type: ${relative_path}"
            (( error_count++ ))
            continue
        fi

        if [[ "$source_type" != "$dest_type" ]]; then
            logMe "ERROR: Object type mismatch: ${relative_path}"
            (( error_count++ ))
            continue
        fi

        case "$source_type" in

            "Regular File"|"Directory"|"Symbolic Link")
                ;;

            *)
                logMe "ERROR: Unsupported object type: ${source_type}"
                logMe "ITEM: ${relative_path}"
                (( error_count++ ))
                continue
                ;;

        esac

        # ----------------------------------------------
        # Compare symbolic link targets
        # ----------------------------------------------

        if [[ "$source_type" == "Symbolic Link" ]]; then

            source_link=$(/bin/readlink "$source_item")
            if (( $? != 0 )); then
                logMe "ERROR: Unable to read source symlink: ${relative_path}"
                (( error_count++ ))
                continue
            fi

            dest_link=$(/bin/readlink "$dest_item")

            if (( $? != 0 )); then
                logMe "ERROR: Unable to read destination symlink: ${relative_path}"
                (( error_count++ ))
                continue
            fi

            if [[ "$source_link" != "$dest_link" ]]; then
                logMe "ERROR: Symbolic link target mismatch: ${relative_path}"
                (( error_count++ ))
            fi

        fi

        # ----------------------------------------------
        # Compare ownership, permissions and timestamps
        # ----------------------------------------------

        # The recovery root intentionally has different
        # ownership and permissions.

        if [[ "$source_item" != "$source_root" ]]; then

            source_stat=$(/usr/bin/stat -f "%u:%g:%Lp:%m" "$source_item")
            if (( $? != 0 )); then
                logMe "ERROR: Source stat failed: ${relative_path}"
                (( error_count++ ))
                continue
            fi

            dest_stat=$(/usr/bin/stat -f "%u:%g:%Lp:%m" "$dest_item")
            if (( $? != 0 )); then
                logMe "ERROR: Destination stat failed: ${relative_path}"
                (( error_count++ ))
                continue
            fi

            if [[ "$source_stat" != "$dest_stat" ]]; then
                logMe "ERROR: Filesystem metadata mismatch: ${relative_path}"
                logMe "SOURCE: ${source_stat}"
                logMe "DEST: ${dest_stat}"
                (( error_count++ ))
            fi

        fi

        # ----------------------------------------------
        # Compare ACLs
        # ----------------------------------------------

        source_acl=""
        dest_acl=""

        # ----------------------------------------------
        # Inspect source ACL information
        # ----------------------------------------------

        source_acl_output=$(/bin/ls -lde "$source_item" 2>/dev/null) || {
            logMe "ERROR: Unable to inspect source ACL: ${relative_path}"
            (( error_count++ ))
            continue
        }

        if [[ -z "$source_acl_output" || "${source_acl_output%%$'\n'*}" != [-dlcbps]* ]]; then
            logMe "ERROR: Invalid source ACL inspection output: ${relative_path}"
            (( error_count++ ))
            continue

        fi

        # ----------------------------------------------
        # Inspect destination ACL information
        # ----------------------------------------------

        dest_acl_output=$(/bin/ls -lde "$dest_item" 2>/dev/null) || {
            logMe "ERROR: Unable to inspect destination ACL: ${relative_path}"
            (( error_count++ ))
            continue
        }

        if [[ -z "$dest_acl_output" || "${dest_acl_output%%$'\n'*}" != [-dlcbps]* ]]; then
            logMe "ERROR: Invalid destination ACL inspection output: ${relative_path}"
            (( error_count++ ))
            continue

        fi

        # ----------------------------------------------
        # Extract source ACL entries
        # ----------------------------------------------

        while IFS= read -r acl_line; do

            if [[ "$acl_line" =~ '^[[:space:]]*[0-9]+:' ]]; then
                source_acl+="${acl_line}"
                source_acl+=$'\n'
            fi
        done <<< "$source_acl_output"

        # ----------------------------------------------
        # Extract destination ACL entries
        # ----------------------------------------------

        while IFS= read -r acl_line; do

            if [[ "$acl_line" =~ '^[[:space:]]*[0-9]+:' ]]; then
                dest_acl+="${acl_line}"
                dest_acl+=$'\n'
            fi

        done <<< "$dest_acl_output"

        # ----------------------------------------------
        # Compare ACL entries
        # ----------------------------------------------

        if [[ "$source_acl" != "$dest_acl" ]]; then
            logMe "ERROR: ACL mismatch: ${relative_path}"
            (( error_count++ ))

        fi

        # ----------------------------------------------
        # Compare extended attribute names
        # ----------------------------------------------

        source_attrs=$(/usr/bin/xattr -s "$source_item" 2>/dev/null | /usr/bin/sort )

        if (( $? != 0 )); then
            logMe "ERROR: Unable to enumerate source attributes: ${relative_path}"
            (( error_count++ ))
            continue
        fi
        dest_attrs=$(/usr/bin/xattr -s "$dest_item" 2>/dev/null | /usr/bin/sort )
        if (( $? != 0 )); then
            logMe "ERROR: Unable to enumerate destination attributes: ${relative_path}"
            (( error_count++ ))
            continue
        fi

        if [[ "$source_attrs" != "$dest_attrs" ]]; then
            logMe "ERROR: Extended attribute list mismatch: ${relative_path}"
            (( error_count++ ))
            continue
        fi

        # ----------------------------------------------
        # Compare extended attribute values
        # ----------------------------------------------

        attr_names=("${(@f)source_attrs}")
        for attr in "${attr_names[@]}"; do

            [[ -z "$attr" ]] && continue

            source_value=$(/usr/bin/xattr -s -px "$attr" "$source_item" 2>/dev/null)

            if (( $? != 0 )); then
                logMe "ERROR: Unable to read source attribute: ${attr}"
                logMe "ITEM: ${relative_path}"
                (( error_count++ ))
                continue
            fi

            dest_value=$(/usr/bin/xattr -s -px "$attr" "$dest_item" 2>/dev/null)
            if (( $? != 0 )); then
                logMe "ERROR: Unable to read destination attribute: ${attr}"
                logMe "ITEM: ${relative_path}"
                (( error_count++ ))
                continue
            fi

            if [[ "$source_value" != "$dest_value" ]]; then
                logMe "ERROR: Extended attribute value mismatch."
                logMe "ITEM: ${relative_path}"
                logMe "ATTRIBUTE: ${attr}"
                (( error_count++ ))
            fi

        done

    done < "$source_inventory"

    # --------------------------------------------------
    # Detect unexpected destination items
    # --------------------------------------------------

    logMe "Checking for unexpected destination items."

    while IFS= read -r -d '' dest_item; do
        relative_path="${dest_item#$dest_root}"
        source_item="${source_root}${relative_path}"
        if [[ ! -e "$source_item" && ! -L "$source_item" ]]; then
            logMe "ERROR: Unexpected destination item: ${relative_path}"
            (( unexpected_count++ ))
            (( error_count++ ))
        fi
    done < "$dest_inventory"

    # --------------------------------------------------
    # Cleanup temporary inventories
    # --------------------------------------------------

    if ! /bin/rm -f "$source_inventory" "$dest_inventory"; then
        logMe "ERROR: Unable to remove temporary inventories."
        return 1
    fi

    # --------------------------------------------------
    # Final result
    # --------------------------------------------------

    logMe "Metadata items examined: ${item_count}"
    logMe "Unexpected destination items: ${unexpected_count}"
    logMe "Metadata differences detected: ${error_count}"

    if (( error_count > 0 )); then
        logMe "ERROR: macOS metadata verification failed."
        return 1
    fi
    logMe "SUCCESS: Supported macOS metadata verification passed."
    return 0
}

function verify_source_identity ()
{
    # PURPOSE:
    # Compare a source object's current filesystem identity
    # against a previously captured identity.
    #
    # RETURN:
    # 0 = Identity matches
    # 1 = Identity differs or inspection failed

    emulate -L zsh

    local source_item="${1:-}"
    local expected_identity="${2:-}"
    local current_identity=""

    if [[ -z "$source_item" || -z "$expected_identity" ]]; then
        logMe "ERROR: Missing source identity information."
        return 1
    fi

    # Capture:
    # Device, inode, file type, UID, GID,
    # permissions, size, modification time,
    # and change time.

    current_identity=$(/usr/bin/stat -f "%d:%i:%HT:%u:%g:%Lp:%z:%m:%c" "$source_item" 2>/dev/null) || {
        logMe "ERROR: Unable to inspect source identity."
        return 1
    }

    if [[ "$current_identity" != "$expected_identity" ]]; then
        logMe "ERROR: Source filesystem identity changed."
        logMe "ITEM: ${source_item}"
        return 1
    fi

    return 0
}

function remove_verified_source ()
{
    # PURPOSE:
    # Manifest-driven cleanup of verified source files.
    #
    # MODES:
    # DELETE_SOURCE_FILES=false : Verification only
    # DELETE_SOURCE_FILES=true  : Live source cleanup
    #
    # SAFETY:
    # - Requires root privileges.
    # - Accepts only Desktop or Documents.
    # - Requires completed recovery verification.
    # - Rejects symbolic links and special files.
    # - Records filesystem identities.
    # - Revalidates identities before deletion.
    # - Performs fresh content and metadata verification.
    # - Uses individual rm and rmdir operations.
    # - Preserves Desktop/Documents root directories.
    # - Stops on the first deletion error.
    #
    # RETURN:
    # 0 = Verification passed or cleanup completed.
    # 1 = Validation, verification, or cleanup failed.
    #
    # LIMITATION:
    # Pathname-based validation and deletion are not atomic.
    # A concurrent filesystem change remains possible.

    emulate -L zsh
    setopt local_options pipe_fail

    local folder_name="${1:-}"
    local source_home="${USER_DIR%/}"
    local dest_root="${DEST_DIR%/}"
    local source_folder
    local dest_folder
    local user_dest
    local manifest=""
    local inventory=""
    local verify_file=""
    local item
    local expected_identity
    local current_identity
    local identity_format
    local item_type
    local relative_path
    local parent_path
    local item_count=0
    local deleted_count=0
    local verify_status=0
    local cleanup_status=0
    local remaining_item=""

    # --------------------------------------------------
    # Validate requested folder
    # --------------------------------------------------

    case "$folder_name" in
        Desktop|Documents)
            ;;
        *)
            logMe "ERROR: Invalid cleanup folder: ${folder_name}"
            return 1
            ;;
    esac

    # --------------------------------------------------
    # Require successful recovery
    # --------------------------------------------------

    if [[ "${RECOVERY_BOTH_VERIFIED:-false}" != true ]]; then
        logMe "ERROR: Recovery verification is incomplete."
        return 1
    fi

    if [[ "$source_home" != "/Users/${SOURCE_USER}" || "$dest_root" != "/Users/Shared" ]]; then
        logMe "ERROR: Unexpected recovery paths."
        return 1
    fi

    source_folder="${source_home}/${folder_name}"
    user_dest="${dest_root}/${SOURCE_USER}"
    dest_folder="${user_dest}/${folder_name}"

    # --------------------------------------------------
    # Validate directory structure
    # --------------------------------------------------

    for item in "/Users" "$source_home" "$source_folder" "$dest_root" "$user_dest" "$dest_folder"; do

        if [[ ! -d "$item" || -L "$item" ]]; then
            logMe "ERROR: Unsafe or missing directory: ${item}"
            return 1
        fi

    done

    # Validate recovery destination ownership.

    local dest_owner
    local dest_mode

    dest_owner=$(/usr/bin/stat -f "%u:%g" "$user_dest") || return 1
    dest_mode=$(/usr/bin/stat -f "%Lp" "$user_dest") || return 1
    if [[ "$dest_owner" != "0:0" ||
          "$dest_mode" != "700" ]]; then

        logMe "ERROR: Recovery destination security validation failed."
        return 1
    fi

    logMe "Preparing manifest-driven cleanup: ${folder_name}"
    logMe "Source: ${source_folder}"
    logMe "Destination: ${dest_folder}"

    # --------------------------------------------------
    # Create protected temporary files
    # --------------------------------------------------

    manifest=$(/usr/bin/mktemp "/private/var/tmp/MoveDesktopDocs.manifest.XXXXXXXX") || return 1
    inventory=$(/usr/bin/mktemp "/private/var/tmp/MoveDesktopDocs.inventory.XXXXXXXX") || {
        /bin/rm -f "$manifest"
        return 1
    }

    verify_file=$(/usr/bin/mktemp "/private/var/tmp/MoveDesktopDocs.verify.XXXXXXXX") || {
        /bin/rm -f "$manifest" "$inventory"
        return 1
    }

    if ! /bin/chmod 600 "$manifest" "$inventory" "$verify_file"; then
        logMe "ERROR: Unable to secure cleanup files."
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 1
    fi

    # --------------------------------------------------
    # Build source inventory
    # --------------------------------------------------

    logMe "Building source cleanup inventory."

    if ! /usr/bin/find "$source_folder" -depth -print0 > "$inventory"; then
        logMe "ERROR: Source inventory failed."
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 1
    fi

    # --------------------------------------------------
    # Build identity manifest
    # --------------------------------------------------

    identity_format="%d:%i:%HT:%u:%g:%Lp:%z:%m:%c"

    while IFS= read -r -d '' item; do

        # Never include the source root itself.

        [[ "$item" == "$source_folder" ]] && continue

        # Reject symbolic links.

        if [[ -L "$item" ]]; then
            logMe "ERROR: Symbolic link detected: ${item}"
            cleanup_status=1
            break
        fi

        # Accept only regular files and directories.

        if [[ ! -f "$item" && ! -d "$item" ]]; then
            logMe "ERROR: Unsupported source object: ${item}"
            cleanup_status=1
            break
        fi

        # Capture filesystem identity.

        current_identity=$(/usr/bin/stat -f "$identity_format" "$item")
        if (( $? != 0 )) || [[ -z "$current_identity" ]]; then
            logMe "ERROR: Unable to capture source identity."
            logMe "ITEM: ${item}"

            cleanup_status=1
            break
        fi

        # Write NUL-delimited path/identity pairs.

        if ! printf '%s\0%s\0' "$item" "$current_identity" >> "$manifest"; then
            logMe "ERROR: Unable to write cleanup manifest."
            cleanup_status=1
            break
        fi
        (( item_count++ ))
    done < "$inventory"

    if (( cleanup_status != 0 )); then
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 1
    fi

    logMe "Manifest created successfully."
    logMe "Source objects recorded: ${item_count}"

    # --------------------------------------------------
    # Forward checksum verification
    # --------------------------------------------------

    logMe "Performing final forward checksum verification."

    /usr/bin/rsync -acni "${source_folder}/" "${dest_folder}/" > "$verify_file" 2>&1
    verify_status=$?
    if (( verify_status != 0 )) || [[ -s "$verify_file" ]]; then
        logMe "ERROR: Forward checksum verification failed."
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 1
    fi

    # --------------------------------------------------
    # Reverse checksum verification
    # --------------------------------------------------

    if ! : > "$verify_file"; then
        logMe "ERROR: Unable to reset verification file."
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 1
    fi

    logMe "Performing final reverse checksum verification."
    /usr/bin/rsync -acni "${dest_folder}/" "${source_folder}/" > "$verify_file" 2>&1
    verify_status=$?

    if (( verify_status != 0 )) || [[ -s "$verify_file" ]]; then
        logMe "ERROR: Reverse checksum verification failed."
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 1
    fi

    logMe "SUCCESS: Bidirectional checksum verification passed."

    # --------------------------------------------------
    # Verify macOS metadata
    # --------------------------------------------------

    logMe "Performing final macOS metadata verification."

    if ! verify_macos_metadata "$source_folder" "$dest_folder"; then
        logMe "ERROR: Metadata verification failed."
        logMe "INFO: Source cleanup prohibited."
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 1
    fi

    logMe "SUCCESS: Final macOS metadata verification passed."

    # --------------------------------------------------
    # Validate manifest identities
    # --------------------------------------------------

    logMe "Validating recorded source identities."

    while IFS= read -r -d '' item &&
          IFS= read -r -d '' expected_identity; do

        if [[ ! -e "$item" || -L "$item" ]]; then

            logMe "ERROR: Source object missing or changed."
            logMe "ITEM: ${item}"
            cleanup_status=1
            break
        fi

        current_identity=$(/usr/bin/stat -f "$identity_format" "$item")
        if (( $? != 0 )) || [[ "$current_identity" != "$expected_identity" ]]; then
            logMe "ERROR: Source identity mismatch."
            logMe "ITEM: ${item}"
            cleanup_status=1
            break
        fi

    done < "$manifest"

    if (( cleanup_status != 0 )); then
        logMe "ERROR: Manifest validation failed."
        logMe "INFO: No source deletion attempted."
        /bin/rm -f "$manifest" "$inventory" "$verify_file"

        return 1
    fi

    logMe "SUCCESS: Recorded source identities validated."

    # --------------------------------------------------
    # Verification-only mode
    # --------------------------------------------------

    if [[ "${DELETE_SOURCE_FILES:-false}" != true ]]; then

        logMe "INFO: Source deletion disabled."
        logMe "INFO: Verification-only cleanup completed."
        logMe "INFO: ${item_count} objects eligible for removal."
        logMe "INFO: Original files remain untouched."
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 0
    fi

    # --------------------------------------------------
    # Independent Live-Deletion Authorization
    # --------------------------------------------------

    if [[ "${SOURCE_ACCOUNT_TYPE:-UNKNOWN}" != "EXISTING_ACCOUNT" || "${SOURCE_ACCOUNT_ACTIVITY:-UNKNOWN}" != "INACTIVE" ]]; then
        logMe "ERROR: Live deletion is not authorized for this account type."
        logMe "INFO: Original files remain untouched by this cleanup attempt."
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 1
    fi

    # --------------------------------------------------
    # Protected Account Deletion Guard
    # --------------------------------------------------

    if (( ${PROTECTED_ACCOUNTS[(Ie)${SOURCE_USER:-}]} > 0 )); then

        logMe "ERROR: Source deletion prohibited for protected account."
        logMe "ERROR: Protected account: ${SOURCE_USER}"
        /bin/rm -f "$manifest" "$inventory" "$verify_file"
        return 1
    fi
    # --------------------------------------------------
    # Live deletion
    # --------------------------------------------------

    logMe "WARNING: Beginning manifest-driven source deletion."

    # Process entries in depth-first order.
    # Files are removed before parent directories.

    while IFS= read -r -d '' item && IFS= read -r -d '' expected_identity; do

        # Reject symlinks or missing objects.

        if [[ ! -e "$item" || -L "$item" ]]; then
            logMe "ERROR: Source object changed during deletion."
            logMe "ITEM: ${item}"
            cleanup_status=1
            break
        fi

        # Determine current object type.

        item_type=$(/usr/bin/stat -f "%HT" "$item")
        if (( $? != 0 )); then
            logMe "ERROR: Unable to inspect source object."
            cleanup_status=1
            break
        fi

        # --------------------------------------------------
        # Regular file deletion
        # --------------------------------------------------

        if [[ "$item_type" == "Regular File" ]]; then

            if ! verify_source_identity "$item" "$expected_identity"; then
                logMe "ERROR: File identity changed."
                cleanup_status=1
                break
            fi

            if ! /bin/rm -- "$item"; then
                logMe "ERROR: Unable to delete verified file."
                logMe "ITEM: ${item}"
                cleanup_status=1
                break
            fi

        # --------------------------------------------------
        # Directory deletion
        # --------------------------------------------------

        elif [[ "$item_type" == "Directory" ]]; then

            # Directory modification timestamps change
            # as their children are removed.
            #
            # Verify stable device/inode identity instead.

            current_dir_identity=$(/usr/bin/stat -f "%d:%i:%HT" "$item") || {
                cleanup_status=1
                break
            }

            # Extract device, inode, and type from
            # the recorded identity.

            local -a identity_parts
            identity_parts=("${(@s/:/)expected_identity}")

            expected_dir_identity="${identity_parts[1]}:${identity_parts[2]}:${identity_parts[3]}"

            if [[ "$current_dir_identity" != "$expected_dir_identity" ]]; then

                logMe "ERROR: Directory identity changed."
                logMe "ITEM: ${item}"
                cleanup_status=1
                break
            fi

            if ! /bin/rmdir "$item"; then
                logMe "ERROR: Unable to remove source directory."
                logMe "ITEM: ${item}"
                cleanup_status=1
                break
            fi

        else
            logMe "ERROR: Unsupported object during deletion."
            logMe "ITEM: ${item}"
            cleanup_status=1
            break
        fi

        # Verify the pathname no longer exists.

        if [[ -e "$item" || -L "$item" ]]; then
            logMe "ERROR: Source object remains after deletion."
            logMe "ITEM: ${item}"
            cleanup_status=1
            break
        fi
        (( deleted_count++ ))
    done < "$manifest"

    # --------------------------------------------------
    # Cleanup temporary files
    # --------------------------------------------------

    if ! /bin/rm -f "$manifest" "$inventory" "$verify_file"; then
        logMe "ERROR: Unable to remove cleanup temporary files."
        cleanup_status=1
    fi

    # --------------------------------------------------
    # Report deletion errors
    # --------------------------------------------------

    if (( cleanup_status != 0 )); then

        logMe "ERROR: Source cleanup incomplete."
        logMe "ERROR: Objects removed: ${deleted_count}"
        logMe "ERROR: Manual review required."
        return 1
    fi

    # --------------------------------------------------
    # Verify source root remains
    # --------------------------------------------------

    if [[ ! -d "$source_folder" || -L "$source_folder" ]]; then
        logMe "ERROR: Original source directory is missing."
        return 1
    fi

    # --------------------------------------------------
    # Verify source root is empty
    # --------------------------------------------------

    remaining_item=$(/usr/bin/find "$source_folder" -mindepth 1 -print -quit )
    if (( $? != 0 )); then
        logMe "ERROR: Unable to verify source cleanup."
        return 1
    fi

    if [[ -n "$remaining_item" ]]; then
        logMe "ERROR: Source directory is not empty."
        logMe "ERROR: Remaining item: ${remaining_item}"
        return 1
    fi

    logMe "SUCCESS: ${folder_name} cleanup completed."
    logMe "SUCCESS: Removed ${deleted_count} source objects."
    logMe "SUCCESS: Original ${folder_name} directory preserved."

    return 0
}

function display_recovery_summary ()
{
    # PURPOSE:
    # Display the final Desktop and Documents recovery
    # results using SwiftDialog.
    #
    # SUPPORTED RESULTS:
    # SUCCESS_REMOVED
    # SUCCESS_PRESERVED
    # PARTIAL_FAILURE
    #
    # SECURITY:
    # - Does not modify filesystem contents.
    # - Does not infer success from DELETE_SOURCE_FILES.
    # - Defaults to failure if the result is unknown.
    #
    # RETURN:
    # 0 = Summary displayed and dismissed normally.
    # 1 = SwiftDialog failed or returned unexpectedly.

    emulate -L zsh

    local result="${RECOVERY_RESULT:-PARTIAL_FAILURE}"

    local source_user="${SOURCE_USER:-Unknown}"
    local source_home="${USER_DIR:-Unknown}"
    local dest_folder="${DEST_DIR%/}/${SOURCE_USER}"

    local desktop_status="${DESKTOP_RECOVERY_STATUS:-Not Processed}"
    local documents_status="${DOCUMENTS_RECOVERY_STATUS:-Not Processed}"
    local cleanup_status="${SOURCE_CLEANUP_STATUS:-Not Started}"
    local failure_stage="${RECOVERY_FAILURE_STAGE:-NONE}"
    local failure_reason="${RECOVERY_FAILURE_REASON:-}"
    
    local summary_title
    local summary_subtitle
    local summary_icon
    local summary_message
    local summary_details=""
    local button_text

    local dialog_status=1

    local -a MainDialogBody

    # --------------------------------------------------
    # Determine recovery result
    # --------------------------------------------------

    case "$result" in

        SUCCESS_REMOVED)

            summary_title="Data Recovery Complete"
            summary_subtitle="Recovery and Source Cleanup Successful"
            summary_icon="SF=checkmark.circle.fill,color=green"
            button_text="Done"

            summary_details="**All available folders were successfully recovered and verified. Original files from the recovered folders were removed.**"
            ;;

        SUCCESS_PRESERVED)

            summary_title="Data Recovery Complete"
            summary_subtitle="Recovered Files Verified"
            summary_icon="SF=checkmark.circle.fill,color=blue"
            button_text="Done"

            summary_details="**All available folders were successfully recovered and verified. Original files remain in their existing locations.**"
            if [[ "$cleanup_status" == "Blocked - Source Account Active" ]]; then

                summary_details="**Recovery completed successfully.**<br><br>"
                summary_details+="The original files were preserved because activity was detected under the selected source account.<br><br>"
                summary_details+="Source deletion was blocked to prevent potential data loss."
            fi
            ;;

        PARTIAL_FAILURE|*)

            summary_title="Data Recovery Incomplete"
            summary_subtitle="Administrator Review Required"
            summary_icon="SF=exclamationmark.triangle.fill,color=red"
            button_text="Close"
            if [[ "$failure_stage" != "NONE" &&
                -n "$failure_reason" ]]; then

                summary_details+="<br><br>"
                summary_details+="**Failure Stage:** ${failure_stage}"

                summary_details+="<br>"
                summary_details+="**Reason:** ${failure_reason}"

            fi
            ;;

    esac

    # --------------------------------------------------
    # Construct summary message
    # --------------------------------------------------

    summary_message="### ${summary_title}<br><br>"
    summary_message+="<br>**Selected User:** ${source_user}<br><br>"
    summary_message+="**Recovery Location:** ${dest_folder}" 
    summary_message+="<br><br>**Recovery Results**<br><br>"
    summary_message+="- Desktop: **${desktop_status}**<br>"
    summary_message+="- Documents: **${documents_status}**<br>"
    summary_message+="- Source Cleanup: **${cleanup_status}**<br>"
    summary_message+="<br>---<br>"
    summary_message+="<br>${summary_details}"

    # --------------------------------------------------
    # Configure SwiftDialog
    # --------------------------------------------------
    local dialog_height=550

    # --------------------------------------------------
    # Adjust dialog height for longer messages
    # --------------------------------------------------

    if [[ "$result" == "PARTIAL_FAILURE" ]]; then
        dialog_height=650
    elif [[ "$result" == "SUCCESS_PRESERVED" && "$cleanup_status" == "Blocked - Source Account Active" ]]; then
        dialog_height=620
    fi

    MainDialogBody=(
        --message "$summary_message"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --ontop
        --icon "$summary_icon"
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "$summary_subtitle"
        --infobox "${SD_INFO_BOX_MSG}"
        --width 820
        --height "$dialog_height"
        --ignorednd
        --moveable
        --button1text "$button_text"
    )

    # --------------------------------------------------
    # Display summary
    # --------------------------------------------------

    logMe "Displaying recovery completion summary."
    logMe "Recovery result: ${result}"
    logMe "Desktop status: ${desktop_status}"
    logMe "Documents status: ${documents_status}"
    logMe "Source cleanup status: ${cleanup_status}"

    "${SW_DIALOG}" "${MainDialogBody[@]}" >/dev/null 2>&1

    dialog_status=$?

    if (( dialog_status != 0 )); then
        logMe "WARNING: Recovery summary closed unexpectedly."
        logMe "WARNING: SwiftDialog exit status: ${dialog_status}"
        return 1
    fi
    logMe "Recovery completion summary dismissed."
    return 0
}

####################################################################################################
#
# Main Script
#
####################################################################################################

autoload 'is-at-least'

check_for_sudo || cleanup_and_exit 1
create_log_directory || cleanup_and_exit 1

# --------------------------------------------------
# Enforce Single-Instance Execution
# --------------------------------------------------

check_swift_dialog_install || cleanup_and_exit 1
check_support_files || cleanup_and_exit 1
create_infobox_message


# Select the source user.

if ! select_source_user; then
    logMe "INFO: No valid source user selected."
    cleanup_and_exit 1
fi

# --------------------------------------------------
# Classify selected source account
# --------------------------------------------------

if ! classify_source_account; then

    RECOVERY_FAILURE_STAGE="ACCOUNT_VALIDATION"
    RECOVERY_FAILURE_REASON="Source account identity could not be validated."
    RECOVERY_FAILURE_DETAILS="${SOURCE_ACCOUNT_REASON}"

    logMe "ERROR: Source account classification failed."
    logMe "ERROR: Classification: ${SOURCE_ACCOUNT_TYPE}"
    logMe "ERROR: Reason: ${SOURCE_ACCOUNT_REASON}"

    display_failure_message
    cleanup_and_exit 1

fi

# --------------------------------------------------
# Validate account classification
# --------------------------------------------------

case "${SOURCE_ACCOUNT_TYPE:-UNKNOWN}" in

    ORPHANED_DIRECTORY)

        logMe "INFO: Orphaned directory candidate detected."

        if ! validate_orphaned_directory; then

            RECOVERY_FAILURE_STAGE="ORPHAN_VALIDATION"
            RECOVERY_FAILURE_REASON="The selected orphaned directory could not be validated."
            RECOVERY_FAILURE_DETAILS="${ORPHAN_VALIDATION_REASON}"

            logMe "ERROR: Orphaned directory validation failed."
            logMe "ERROR: Reason: ${ORPHAN_VALIDATION_REASON}"
            logMe "INFO: Recovery was not started."

            display_failure_message
            cleanup_and_exit 1

        fi

        logMe "SUCCESS: Orphaned directory validation passed."
        logMe "INFO: Permanent source deletion remains prohibited."
        ;;

    EXISTING_ACCOUNT)

        logMe "INFO: Existing account classification accepted."
        ;;

    *)

        DELETE_SOURCE_FILES=false

        RECOVERY_FAILURE_STAGE="ACCOUNT_VALIDATION"
        RECOVERY_FAILURE_REASON="Source account classification is not approved."

        logMe "ERROR: Unapproved source account classification."
        logMe "ERROR: Recovery was not started."

        display_failure_message
        cleanup_and_exit 1
        ;;

esac

# --------------------------------------------------
# Check source folder contents
# --------------------------------------------------

if ! check_source_folder_contents; then

    RECOVERY_FAILURE_STAGE="SOURCE_PREFLIGHT"
    RECOVERY_FAILURE_REASON="No eligible Desktop or Documents contents were available."
    RECOVERY_FAILURE_DETAILS="Recovery was not started."

    logMe "INFO: No eligible source contents available."
    logMe "INFO: Recovery was not started."

    display_failure_message
    cleanup_and_exit 1

fi

# --------------------------------------------------
# Confirm recovery operation
# --------------------------------------------------

if ! confirm_recovery; then
    logMe "INFO: Recovery was not confirmed."
    cleanup_and_exit 1
fi

# --------------------------------------------------
# Disk-space preflight
# --------------------------------------------------

if ! check_disk_space; then

    RECOVERY_FAILURE_STAGE="DISK_SPACE"
    RECOVERY_FAILURE_REASON="Destination disk-space requirements were not satisfied."
    RECOVERY_FAILURE_DETAILS="Recovery was not started."

    logMe "ERROR: Disk-space preflight failed."

    display_failure_message
    cleanup_and_exit 1

fi

# Prepare destination.

if ! create_dest_folder; then

    RECOVERY_FAILURE_STAGE="DESTINATION_CREATION"
    RECOVERY_FAILURE_REASON="The recovery destination could not be prepared."
    RECOVERY_FAILURE_DETAILS="The destination may require manual inspection."

    logMe "ERROR: Unable to prepare recovery destination."

    display_failure_message
    cleanup_and_exit 1

fi

if ! validate_recovery_destination capture; then

    DELETE_SOURCE_FILES=false

    RECOVERY_FAILURE_STAGE="DESTINATION_SECURITY"
    RECOVERY_FAILURE_REASON="Recovery destination security validation failed."
    RECOVERY_FAILURE_DETAILS="The destination directory may have been created. Manual inspection is recommended."

    logMe "ERROR: Initial destination security validation failed."
    logMe "ERROR: Recovery was not started."

    display_failure_message
    cleanup_and_exit 1

fi

# Copy Desktop.

if [[ "${DESKTOP_HAS_CONTENTS:-false}" == true ]]; then
    if ! move_folder_to_dest "Desktop"; then

        RECOVERY_FAILURE_STAGE="DESKTOP_COPY"
        RECOVERY_FAILURE_REASON="Desktop recovery or verification failed."
        RECOVERY_FAILURE_DETAILS="Original Desktop files were preserved."

        DESKTOP_RECOVERY_STATUS="Failed"
        RECOVERY_RESULT="PARTIAL_FAILURE"
        logMe "ERROR: Desktop recovery failed."
        display_recovery_summary
        cleanup_and_exit 1

    fi
    DESKTOP_RECOVERY_STATUS="Recovered and Verified"
else
    logMe "INFO: Desktop recovery skipped: ${DESKTOP_RECOVERY_STATUS}"
fi

# Copy Documents.

if [[ "${DOCUMENTS_HAS_CONTENTS:-false}" == true ]]; then
    if ! move_folder_to_dest "Documents"; then
        RECOVERY_FAILURE_STAGE="DOCUMENTS_COPY"
        RECOVERY_FAILURE_REASON="Documents recovery or verification failed."
        RECOVERY_FAILURE_DETAILS="Original Documents files were preserved."
        DOCUMENTS_RECOVERY_STATUS="Failed"
        RECOVERY_RESULT="PARTIAL_FAILURE"
        logMe "ERROR: Documents recovery failed."
        display_recovery_summary
        cleanup_and_exit 1
    fi
    DOCUMENTS_RECOVERY_STATUS="Recovered and Verified"
else
    logMe "INFO: Documents recovery skipped: ${DOCUMENTS_RECOVERY_STATUS}"
fi

# --------------------------------------------------
# Recovery verification completed
# --------------------------------------------------

RECOVERY_BOTH_VERIFIED=true

logMe "SUCCESS: All available source folders copied and verified."

# --------------------------------------------------
# Verification-only cleanup
# --------------------------------------------------

DELETE_SOURCE_FILES=false

# Validate Desktop cleanup eligibility.

if [[ "$DESKTOP_RECOVERY_STATUS" == "Recovered and Verified" ]]; then
    if ! remove_verified_source "Desktop"; then
        RECOVERY_FAILURE_STAGE="CLEANUP_VALIDATION"
        RECOVERY_FAILURE_REASON="Desktop cleanup validation failed."
        SOURCE_CLEANUP_STATUS="Validation Failed"
        RECOVERY_RESULT="PARTIAL_FAILURE"
        logMe "ERROR: Desktop cleanup validation failed."
        display_recovery_summary
        cleanup_and_exit 1
    fi

else
    logMe "INFO: Desktop was not recovered. Skipping cleanup validation."
fi

# Validate Documents cleanup eligibility.

if [[ "$DOCUMENTS_RECOVERY_STATUS" == "Recovered and Verified" ]]; then
    if ! remove_verified_source "Documents"; then
        RECOVERY_FAILURE_STAGE="CLEANUP_VALIDATION"
        RECOVERY_FAILURE_REASON="Documents cleanup validation failed."
        SOURCE_CLEANUP_STATUS="Validation Failed"
        RECOVERY_RESULT="PARTIAL_FAILURE"
        logMe "ERROR: Documents cleanup validation failed."
        display_recovery_summary
        cleanup_and_exit 1
    fi
else
    logMe "INFO: Documents was not recovered. Skipping cleanup validation."
fi

logMe "SUCCESS: All recovered folders passed cleanup validation."

if ! validate_recovery_destination verify_contents; then

    RECOVERY_FAILURE_STAGE="DESTINATION_SECURITY"
    RECOVERY_FAILURE_REASON="Destination security, identity, or folder-structure verification failed."
    DELETE_SOURCE_FILES=false
    SOURCE_CLEANUP_STATUS="Blocked - Destination Security Failure"
    RECOVERY_RESULT="PARTIAL_FAILURE"

    logMe "ERROR: Recovery destination security or identity validation failed."
    logMe "ERROR: Source cleanup prohibited."

    display_recovery_summary
    cleanup_and_exit 1

fi

# --------------------------------------------------
# Explicit orphaned-directory preservation
# --------------------------------------------------

if [[ "${SOURCE_ACCOUNT_TYPE:-UNKNOWN}" == "ORPHANED_DIRECTORY" ]]; then

    # Orphaned directories are recovery-only.
    # Permanent source deletion is prohibited.

    DELETE_SOURCE_FILES=false

    SOURCE_CLEANUP_STATUS="Originals Preserved - Orphaned Directory"
    RECOVERY_RESULT="SUCCESS_PRESERVED"

    logMe "INFO: Orphaned directory recovery completed."
    logMe "INFO: Account classification: ${SOURCE_ACCOUNT_TYPE}"
    logMe "INFO: Orphan validation: ${ORPHAN_VALIDATION_STATUS}"
    logMe "INFO: Permanent source deletion is prohibited."
    logMe "INFO: Original files remain untouched."

    # --------------------------------------------------
    # Preserve originals for unapproved account types
    # --------------------------------------------------

elif [[ "${SOURCE_ACCOUNT_TYPE:-UNKNOWN}" != "EXISTING_ACCOUNT" ]]; then

    DELETE_SOURCE_FILES=false

    SOURCE_CLEANUP_STATUS="Blocked - Account Identity Unverified"
    RECOVERY_RESULT="SUCCESS_PRESERVED"

    logMe "WARNING: Account identity is not approved for deletion."
    logMe "INFO: Original files remain untouched."

else

    # --------------------------------------------------
    # Request final deletion authorization
    # --------------------------------------------------

    DELETE_SOURCE_FILES=true

    if ! confirm_source_deletion; then

        DELETE_SOURCE_FILES=false

        SOURCE_CLEANUP_STATUS="Originals Preserved"
        RECOVERY_RESULT="SUCCESS_PRESERVED"

        logMe "INFO: Administrator elected to preserve originals."
        logMe "INFO: Recovery completed without source deletion."

    else

        # --------------------------------------------------
        # Check account activity before deletion
        # --------------------------------------------------

        if ! check_source_user_inactive; then

            logMe "Activity reason: ${SOURCE_ACCOUNT_ACTIVITY_REASON}"
            DELETE_SOURCE_FILES=false

            case "${SOURCE_ACCOUNT_ACTIVITY:-UNKNOWN}" in

                ACTIVE_SESSION)
                    SOURCE_CLEANUP_STATUS="Blocked - Active Login Session"
                    ;;

                BACKGROUND_ACTIVITY)
                    SOURCE_CLEANUP_STATUS="Blocked - Background Account Activity"
                    ;;

                UNKNOWN|*)
                    SOURCE_CLEANUP_STATUS="Blocked - Activity Status Unknown"
                    ;;

            esac
            RECOVERY_RESULT="SUCCESS_PRESERVED"

            logMe "WARNING: Source account activity detected."
            logMe "INFO: Recovery completed, but deletion was blocked."
            logMe "INFO: Original files remain untouched."

        else

            # --------------------------------------------------
            # Begin verified source deletion
            # --------------------------------------------------

            logMe "WARNING: Beginning verified source deletion."

            # --------------------------------------------------
            # Delete verified Desktop originals
            # --------------------------------------------------

            if [[ "$DESKTOP_RECOVERY_STATUS" == "Recovered and Verified" ]]; then

                if ! remove_verified_source "Desktop"; then

                    RECOVERY_FAILURE_STAGE="SOURCE_DELETION"
                    RECOVERY_FAILURE_REASON="Desktop source cleanup was incomplete. Original data may have been partially removed."
                    SOURCE_CLEANUP_STATUS="Incomplete - Manual Review Required"
                    RECOVERY_RESULT="PARTIAL_FAILURE"

                    logMe "ERROR: Desktop source deletion failed."

                    display_recovery_summary
                    cleanup_and_exit 1

                fi

                logMe "SUCCESS: Desktop source cleanup completed."

            else

                logMe "INFO: Desktop was not recovered. Skipping source deletion."

            fi

            # --------------------------------------------------
            # Delete verified Documents originals
            # --------------------------------------------------

            if [[ "$DOCUMENTS_RECOVERY_STATUS" == "Recovered and Verified" ]]; then

                if ! remove_verified_source "Documents"; then

                    RECOVERY_FAILURE_STAGE="SOURCE_DELETION"
                    RECOVERY_FAILURE_REASON="Documents source cleanup was incomplete. Original data may have been partially removed."
                    SOURCE_CLEANUP_STATUS="Incomplete - Manual Review Required"
                    RECOVERY_RESULT="PARTIAL_FAILURE"

                    logMe "ERROR: Documents source deletion failed."

                    display_recovery_summary
                    cleanup_and_exit 1

                fi

                logMe "SUCCESS: Documents source cleanup completed."

            else

                logMe "INFO: Documents was not recovered. Skipping source deletion."

            fi

            # --------------------------------------------------
            # All recovered source folders cleaned
            # --------------------------------------------------

            SOURCE_CLEANUP_STATUS="Originals Removed"
            RECOVERY_RESULT="SUCCESS_REMOVED"

            logMe "SUCCESS: All recovered source folders cleaned."

        fi  # End account activity check

    fi  # End final deletion confirmation

fi  # End source account disposition


# --------------------------------------------------
# Final recovery result logging
# --------------------------------------------------

logMe "Recovery result: ${RECOVERY_RESULT}"
logMe "Source: ${USER_DIR}"
logMe "Destination: ${DEST_DIR}/${SOURCE_USER}"

case "$RECOVERY_RESULT" in

    SUCCESS_REMOVED)
        logMe "SUCCESS: Verified original files were removed."
        ;;

    SUCCESS_PRESERVED)
        logMe "SUCCESS: Recovery completed."
        logMe "INFO: Original files remain untouched."
        ;;

    PARTIAL_FAILURE|*)
        logMe "ERROR: Recovery or source cleanup incomplete."
        logMe "ERROR: Manual review required."
        ;;

esac

# --------------------------------------------------
# Display recovery completion summary
# --------------------------------------------------

if ! display_recovery_summary; then
    logMe "WARNING: Unable to display recovery summary."
fi

# --------------------------------------------------
# Final exit
# --------------------------------------------------

if [[ "$RECOVERY_RESULT" == "PARTIAL_FAILURE" ]]; then
    cleanup_and_exit 1
fi

cleanup_and_exit 0
