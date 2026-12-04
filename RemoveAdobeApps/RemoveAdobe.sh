#!/bin/zsh
#
# RemoveAdobeApps.sh
#
# by: Scott Kendall
#
# Written: 04/29/2025
# Last updated: 12/03/2026
#
# Script Purpose: Selectively remove Adobe apps from a users system
#
# 1.0 - Initial
# 1.1 - Changed buttons to "Next" and "Remove" on the appropriate screens
# 1.2 - Change find command to exclude Adobe Experience Manager and Adobe Acrobat DC
# 1.3 - Add option for "silent" remove (no prompt) and which apps than can be removed 3D & CC or CC only
# 1.4 - Move some functions calls to the top to make sure they get execute for both types of removal
# 1.5 - Remove the MAC_HADWARE_CLASS item as it was misspelled and not used anymore...
# 1.6 - Modified section headers for better organization
# 1.7 - Fix line #468 to force check lowercase parameter
# 1.8 - Added option to allow deletion of current year / fixed Bridge 2025 version #
# 1.9 - Code cleanup
#       Added feature to read in defaults file
#       removed unnecessary variables.
#       Fixed typos
# 1.10- Changed JAMF 'policy -trigger' to JAMF 'policy -event'
#       Optimized "Common" section for better performance
# 2.0 - Updated SD Version requirements to 3.1.0
#       Added ability to set subtitle, color, and padding from defaults file
# 3.0 - Complete redesign of Adobe application discovery and removal
#       Replaced hardcoded Adobe product mappings with a dynamic JSON
#       catalog built from AdobeUninstaller's installed product inventory.
#       Added discovery of additional Adobe products without predefined
#       product mappings, excluding unresolved or ambiguous applications.
#       Implemented exact product identification using SAP codes,
#       BaseVersions, installed versions, and application bundle metadata.
#       Improved application bundle resolution to support products
#       containing multiple application bundles, including After Effects.
#       Added latest-installed-version protection using SAP-code
#       BaseVersions, application-family versions, and release years.
#       Retained configurable current-year protection and added Jamf
#       parameter 9 to control latest-installed-version protection.
#       Added dry-run validation through Jamf parameter 8.
#       Unified interactive and silent removal into a single validated
#       removal workflow.
#       Added strict AdobeUninstaller inventory parsing and validation.
#       Implemented pre-removal and post-removal inventory comparison
#       to verify successful removal and detect unexpected changes.
#       Added critical failure handling to stop remaining removals
#       when inventory retrieval, catalog construction, uninstall
#       execution, or post-removal verification cannot be trusted.
#       Improved error propagation and nonzero exit status reporting
#       for critical failures.
#       Redesigned SwiftDialog selection, confirmation, and progress
#       reporting with JSON-safe application lists and status updates.
#       Added explicit distinction between user cancellation and
#       operational failures.
#       Added secure temporary-file creation, ownership, and cleanup.
#       Implemented single-instance execution locking to prevent
#       overlapping Jamf policies or administrator executions.
#       Improved logging, error handling, and zsh compatibility.
#       Removed obsolete removal functions, legacy cleanup routines,
#       redundant variables, and duplicated application-processing logic.
# 3.1   Added running-application detection to prevent removal of Adobe applications that are actively in use.
#       Added installation-specific process detection to distinguish between multiple installed versions of the same Adobe product.
#       Added automatic skipping of running applications without terminating their processes or interrupting the removal queue.
#       Added separate return codes for successful, failed, skipped, and critical removal operations.
#       Enhanced removal tracking with separate successful, skipped, and failed application counters.
#       Updated SwiftDialog progress reporting to display skipped applications with a yellow warning indicator.
#       Improved completion summaries to report verified removals, skipped applications, and failures independently.
#       Preserved latest-installed-version protection and refreshed inventory validation before each removal.
#       Improved logging for running-application detection, skipped removals, and final workflow results.
#       Verified dry-run and live removal workflows, including post-removal inventory comparison and cleanup.
#
######################################################################################################
#
# Global "Common" variables
#
######################################################################################################
#set -x
SCRIPT_NAME="RemoveAdobeApps"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin
LOGGED_IN_USER=$( scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }' )

FREE_DISK_SPACE=$(($( /usr/sbin/diskutil info / | /usr/bin/grep "Free Space" | /usr/bin/awk '{print $6}' | /usr/bin/cut -c 2- ) / 1024 / 1024 / 1024 ))
MAC_RAM=$(($(sysctl -n hw.memsize) / 1024**3))" GB"
MAC_CPU=$(sysctl -n machdep.cpu.brand_string)

ICON_FILES="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

# Swift Dialog version requirements

SW_DIALOG="/usr/local/bin/dialog"
MIN_SD_REQUIRED_VERSION="3.1.0"

SD_DIALOG_GREETING=$((){print Good ${argv[2+($1>11)+($1>18)]}} ${(%):-%D{%H}} morning afternoon evening)

###################################################
#
# App Specific variables (Feel free to change these)
# Please see my wiki page for more information on how to use these variables and what they do.
# https://github.com/ScottEKendall/JAMF-Pro-Scripts/wiki/Defaults-Configuration-File-Details-&-Examples
#
###################################################
   
# See if there is a "defaults" file...if so, read in the contents
DEFAULTS_DIR="/Library/Managed Preferences/com.gianteaglescript.defaults.plist"
if [[ -f "$DEFAULTS_DIR" ]]; then
    echo "Found Defaults Files.  Reading in Info"
    SUPPORT_DIR=$(defaults read "$DEFAULTS_DIR" SupportFiles)
    SD_BANNER_IMAGE=$(defaults read "$DEFAULTS_DIR" BannerImage)
    BANNER_TEXT_PADDING=$(defaults read "$DEFAULTS_DIR" BannerPadding)
    BANNER_SUBTITLE=$(defaults read "$DEFAULTS_DIR" BannerSubtitle)
    BANNER_TEXT_COLOR=$(defaults read "$DEFAULTS_DIR" TitleFontColor)
else
    SUPPORT_DIR="/Library/Application Support/GiantEagle"
    SD_BANNER_IMAGE="GE_SD_BannerImage.png"
    BANNER_TEXT_PADDING=10 #10 spaces to accommodate for icon offset
    BANNER_SUBTITLE=""
fi
[[ -e $SUPPORT_DIR/$SD_BANNER_IMAGE ]] && SD_BANNER_IMAGE="$SUPPORT_DIR/$SD_BANNER_IMAGE"
[[ -z "$BANNER_TEXT_COLOR" ]] && BANNER_TEXT_COLOR="white"

# Log files location

LOG_FILE="${SUPPORT_DIR}/logs/${SCRIPT_NAME}.log"

# Display items (banner / icon)

SD_WINDOW_TITLE="Remove Adobe Apps"
SD_ICON_FILE="/Applications/Utilities/Adobe Creative Cloud/ACC/Creative Cloud.app"
OVERLAY_ICON="SF=trash.fill, color=black, weight=light"

HELP_DESK_TICKET="https://gianteagle.service-now.com/ge?id=sc_cat_item&sys_id=227586311b9790503b637518dc4bcb3d"

# Trigger installs for Images & icons

DIALOG_INSTALL_POLICY="install_SwiftDialog"
SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
JQ_FILE_INSTALL_POLICY="install_jq"
ADOBE_UNINSTALLER="/usr/local/bin/AdobeUninstaller"
ADOBE_SUPPORT_FILE="install_adobeuninstaller"

##################################################
#
# Passed in variables
# 
#################################################

JAMF_LOGGED_IN_USER=${3:-"$LOGGED_IN_USER"}    # Passed in by JAMF automatically
SD_FIRST_NAME="${(C)JAMF_LOGGED_IN_USER%%.*}"
ADOBE_CURRENT_YEAR=$4
SCRIPT_METHOD="${5:-"Prompt"}"                  # 'Silent' or 'Prompt'
REMOVAL_METHOD="${6:-"All"}"                    # 'All' or 'CConly'
DELETE_CURRENT_YEAR="${7:-"no"}"                # Yes or No - protect current year from being removed

# Safety: Set to "yes" to validate without uninstalling
ADOBE_DRY_RUN="${8:-no}"
PROTECT_LATEST_INSTALLED="${9:-yes}"

####################################################################################################
#
# Functions
#
####################################################################################################

function admin_user ()
{
    (( UID == 0 ))
}

function check_for_sudo ()
{
    if ! admin_user; then
        print -u2 -r -- "ERROR: This script must be run as root."
        return 1
    fi

    return 0
}

function check_logged_in_user ()
{    
    # PURPOSE: Make sure there is a logged in user
    # RETURN: None
    # EXPECTED: $LOGGED_IN_USER
    if [[ -z "$LOGGED_IN_USER" ]] || [[ "$LOGGED_IN_USER" == "loginwindow" ]]; then
        logMe "INFO: No user logged in, exiting"
        cleanup_and_exit 0
    else
        logMe "INFO: User $LOGGED_IN_USER is logged in"
    fi
}

function create_log_directory ()
{
    # Ensure that the log directory and the log files exist. If they
    # do not then create them and set the permissions.
    #
    # RETURN: None

	# If the log directory doesn't exist - create it and set the permissions (using zsh parameter expansion to get directory)
    local LOG_DIR="${LOG_FILE%/*}"

    admin_user || return 0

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

function create_infobox_message ()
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

function make_temp_files ()
{
    ####################################################################################################
    #
    # Function: make_temp_files
    #
    # Description:
    #   Creates temporary files used by the Adobe removal workflow.
    #
    #   SwiftDialog files are owned by the logged-in user.
    #   Internal processing files remain owned by root.
    #
    # Returns:
    #   0 = All temporary files created and secured.
    #   1 = Temporary file initialization failed.
    #
    ####################################################################################################
    local -a created_files=()

    # Initialize temporary file variables.
    JSON_DIALOG_BLOB=""
    DIALOG_COMMAND_FILE=""
    JSON_OPTIONS=""


    # Validate the logged-in user's UID.
    if [[ "$SCRIPT_METHOD" == "prompt" ]]; then

        if [[ -z "${USER_UID:-}" ||
            ! "$USER_UID" =~ '^[0-9]+$' ]]; then

            logMe "ERROR: Invalid logged-in user UID."
            return 1
        fi

    fi

    # ------------------------------------------------------------------
    # Create SwiftDialog JSON file.
    # ------------------------------------------------------------------

    JSON_DIALOG_BLOB=$(/usr/bin/mktemp "/var/tmp/${SCRIPT_NAME}_json.XXXXX") || {
        logMe "ERROR: Unable to create SwiftDialog JSON file."
        return 1
    }

    created_files+=("$JSON_DIALOG_BLOB")

    # ------------------------------------------------------------------
    # Create SwiftDialog command file.
    # ------------------------------------------------------------------

    DIALOG_COMMAND_FILE=$(/usr/bin/mktemp "/var/tmp/${SCRIPT_NAME}_cmd.XXXXX") || {
        logMe "ERROR: Unable to create SwiftDialog command file."
        /bin/rm -f -- "${created_files[@]}"
        return 1
    }

    created_files+=("$DIALOG_COMMAND_FILE")

    # ------------------------------------------------------------------
    # Create application selection JSON file.
    # ------------------------------------------------------------------

    JSON_OPTIONS=$(/usr/bin/mktemp "/var/tmp/${SCRIPT_NAME}_options.XXXXX") || {
        logMe "ERROR: Unable to create Adobe selection JSON file."
        /bin/rm -f -- "${created_files[@]}"
        return 1
    }

    created_files+=("$JSON_OPTIONS")

    # ------------------------------------------------------------------
    # Set SwiftDialog file ownership.
    #
    # JSON_OPTIONS is included because SwiftDialog reads it through
    # the --jsonfile argument.
    # ------------------------------------------------------------------

    if [[ "$SCRIPT_METHOD" == "prompt" ]]; then

        if ! /usr/sbin/chown "$USER_UID" \
            "$JSON_DIALOG_BLOB" \
            "$DIALOG_COMMAND_FILE" \
            "$JSON_OPTIONS"; then

            logMe "ERROR: Unable to set SwiftDialog file ownership."

            /bin/rm -f -- "${created_files[@]}"
            return 1
        fi

    fi

    # ------------------------------------------------------------------
    # Restrict permissions on all temporary files.
    # ------------------------------------------------------------------

    if ! /bin/chmod 600 "${created_files[@]}"; then
        logMe "ERROR: Unable to secure temporary file permissions."
        /bin/rm -f -- "${created_files[@]}"
        return 1
    fi
    logMe "Temporary Adobe removal files initialized successfully."
    return 0
}

function cleanup_and_exit ()
{
    local exit_code="${1:-0}"
    local temp_file

    for temp_file in \
        "${JSON_DIALOG_BLOB:-}" \
        "${DIALOG_COMMAND_FILE:-}" \
        "${JSON_OPTIONS:-}" 
    do
        [[ -n "$temp_file" ]] || continue

        if [[ -f "$temp_file" && ! -L "$temp_file" ]]; then
            /bin/rm -f -- "$temp_file"
        fi
    done

    JSON_DIALOG_BLOB=""
    DIALOG_COMMAND_FILE=""
    JSON_OPTIONS=""

    # Release the single-instance execution lock.
    if [[ "$ADOBE_LOCK_ACQUIRED" == "yes" ]]; then

        if ! release_execution_lock; then

            logMe "ERROR: Unable to release execution lock."

            # Do not overwrite an existing failure code.
            if (( exit_code == 0 )); then
                exit_code=1
            fi

        fi

    fi

    exit "$exit_code"
}

function update_display_list ()
{
    local action="${1:l}"
    local app_name="${2:-}"
    local item_status="${3:-}"
    local status_text="${4:-}"
    local progress_text="${5:-}"
    local progress_value="${6:-}"

    local app_index
    local command_text

    # Silent mode never uses SwiftDialog.
    [[ "$SCRIPT_METHOD" == "prompt" ]] || return 0

    # Progress dialog must be initialized.
    [[ "$ADOBE_PROGRESS_ACTIVE" == "yes" ]] || return 0

    # Verify the command file is available.
    if [[ -z "${DIALOG_COMMAND_FILE:-}" ||
          ! -f "$DIALOG_COMMAND_FILE" ||
          -L "$DIALOG_COMMAND_FILE" ]]; then

        logMe "WARNING: SwiftDialog command file is unavailable."
        return 1
    fi

    # Do not write commands to a dialog that has exited.
    if [[ -z "$ADOBE_PROGRESS_PID" ]] ||
       ! /bin/kill -0 "$ADOBE_PROGRESS_PID" 2>/dev/null; then

        logMe "WARNING: SwiftDialog progress process is no longer running."
        ADOBE_PROGRESS_ACTIVE="no"
        return 1
    fi

    case "$action" in

        change)

            # Find the selected application's list index.
            app_index=${ADOBE_SELECTED_APPS[(Ie)$app_name]}

            if (( app_index == 0 )); then
                logMe "WARNING: Application not found in progress list: $app_name"
                return 1
            fi

            # SwiftDialog list indexes start at zero.
            ((app_index--))

            case "$item_status" in
                pending|wait|success|fail|error|progress)
                    ;;
                *)
                    logMe "WARNING: Invalid progress status: $item_status"
                    return 1
                    ;;
            esac

            # Avoid command-file delimiter injection.
            status_text="${status_text//$'\n'/ }"
            status_text="${status_text//$'\r'/ }"
            status_text="${status_text//,/;}"

            command_text="listitem: index: ${app_index}, status: ${item_status}, statustext: ${status_text}"

            print -r -- "$command_text" >> "$DIALOG_COMMAND_FILE" || return 1

            ;;

        progress)

            if [[ ! "$progress_value" =~ '^[0-9]+$' ]]; then
                logMe "WARNING: Invalid progress value."
                return 1
            fi

            (( progress_value > 100 )) && progress_value=100

            progress_text="${progress_text//$'\n'/ }"
            progress_text="${progress_text//$'\r'/ }"

            print -r -- "progress: ${progress_value}" >> "$DIALOG_COMMAND_FILE" || return 1
            print -r -- "progresstext: ${progress_text}" >> "$DIALOG_COMMAND_FILE" || return 1
            ;;

        done)

            progress_text="${progress_text//$'\n'/ }"
            progress_text="${progress_text//$'\r'/ }"
            print -r -- "progress: complete" >> "$DIALOG_COMMAND_FILE" || return 1
            print -r -- "progresstext: ${progress_text}" >> "$DIALOG_COMMAND_FILE" || return 1
            print -r -- "button1: enable" >> "$DIALOG_COMMAND_FILE" || return 1
            ;;

        buttonenable)

            print -r -- "button1: enable" >> "$DIALOG_COMMAND_FILE" || return 1
            ;;

        buttondisable)

            print -r -- "button1: disable" >> "$DIALOG_COMMAND_FILE" || return 1
            ;;

        *)

            logMe "WARNING: Unknown progress action: $action"
            return 1

            ;;

    esac

    return 0
}

function validate_script_parameters ()
{
    local current_year

    current_year=$(/bin/date +%Y)

    SCRIPT_METHOD="${SCRIPT_METHOD:l}"
    REMOVAL_METHOD="${REMOVAL_METHOD:l}"
    DELETE_CURRENT_YEAR="${DELETE_CURRENT_YEAR:l}"
    ADOBE_DRY_RUN="${ADOBE_DRY_RUN:l}"
    PROTECT_LATEST_INSTALLED="${PROTECT_LATEST_INSTALLED:l}"

    case "$SCRIPT_METHOD" in
        prompt|silent)
            ;;
        *)
            logMe "ERROR: Invalid script method: $SCRIPT_METHOD"
            return 1
            ;;
    esac

    case "$REMOVAL_METHOD" in
        all|cconly)
            ;;
        *)
            logMe "ERROR: Invalid removal method: $REMOVAL_METHOD"
            return 1
            ;;
    esac

    case "$DELETE_CURRENT_YEAR" in
        yes|no)
            ;;
        *)
            logMe "ERROR: Invalid current-year removal option."
            return 1
            ;;
    esac

    case "$ADOBE_DRY_RUN" in
        yes|no)
            ;;
        *)
            logMe "ERROR: Invalid dry-run option."
            return 1
            ;;
    esac
    # Validate latest-installed-version protection.

    case "$PROTECT_LATEST_INSTALLED" in
        yes|no)
            ;;
        *)
            logMe "ERROR: Invalid latest-installed protection option."
            logMe "ERROR: Expected Yes or No."
            return 1
            ;;
    esac

    if [[ ! "$ADOBE_CURRENT_YEAR" =~ '^[0-9]{4}$' ]]; then
        logMe "ERROR: Adobe current year must be four digits."
        return 1
    fi

    if (( 10#$ADOBE_CURRENT_YEAR < 2020 ||
          10#$ADOBE_CURRENT_YEAR > current_year + 1 )); then

        logMe "ERROR: Adobe current year is outside the allowed range."
        return 1
    fi

    ADOBE_PROTECTED_YEAR="$ADOBE_CURRENT_YEAR"

    logMe "INFO: Adobe current year: $ADOBE_CURRENT_YEAR"
    logMe "INFO: Script method: $SCRIPT_METHOD"
    logMe "INFO: Removal method: $REMOVAL_METHOD"
    logMe "INFO: Allow current-year removal: $DELETE_CURRENT_YEAR"
    logMe "INFO: Dry run: $ADOBE_DRY_RUN"
    logMe "INFO: Protect latest installed version: $PROTECT_LATEST_INSTALLED"

    return 0
}

function display_welcome_message ()
{
    local message
    local dialog_response
    local dialog_exit
    local -a MainDialogBody

    # Verify that applications were discovered.
    if (( ${#ADOBE_DISCOVERED_APPS[@]} == 0 )); then
        logMe "ERROR: No Adobe applications available for selection."
        return 1
    fi

    # Verify the selection JSON exists and is valid.
    if [[ ! -s "$JSON_OPTIONS" ]] || ! jq -e 'type == "object" and (.checkbox | type == "array")' "$JSON_OPTIONS" >/dev/null 2>&1; then
        logMe "ERROR: Invalid SwiftDialog selection configuration."
        return 1
    fi

    # Construct the welcome message.
    message="The following Adobe applications are installed on your system.  "
    message+="Select the applications you would like to remove."

    if [[ "$DELETE_CURRENT_YEAR" == "no" ]]; then

        message+="<br><br>:red[IMPORTANT: Adobe releases from "
        message+="${ADOBE_PROTECTED_YEAR} or newer are protected "
        message+="and cannot be selected for removal.]"

    else
        message+="<br><br>:orange[WARNING: Current and newer "
        message+="Adobe releases are eligible for removal.]"
    fi

    if [[ "$ADOBE_DRY_RUN" == "yes" ]]; then
        message+="<br><br>:blue[DRY RUN MODE: Applications "
        message+="will be validated but not removed.]"
    fi

    if [[ "$PROTECT_LATEST_INSTALLED" == "yes" ]]; then

        message+="<br><br>:blue[The latest installed version of each "
        message+="Adobe application is also protected from removal.]"

    fi
    # Construct the SwiftDialog arguments.
    helpMessage="This utility helps you safely remove older versions of Adobe applications that are no longer needed.<br><br>"
    helpMessage+="How It Works:<br>"
    helpMessage+="* Select the Adobe applications you want to remove.<br>"
    helpMessage+="* Applications with disabled switches are protected and cannot be removed.<br>"
    helpMessage+="* The latest installed version of each Adobe application is protected by default.<br>"
    helpMessage+="* Click Next to review your selections before proceeding.<br>"
    helpMessage+="* Confirm your selections to begin removing the applications.<br><br>"
    helpMessage+="**Important Information:**<br><br>"
    helpMessage+="* Removing an application does not delete your personal documents or project files.<br>"
    helpMessage+="* Make sure you have saved your work and closed any Adobe applications before proceeding.<br>"
    helpMessage+="* Applications that cannot be safely identified are excluded from removal.<br>"
    helpMessage+="* Once removal begins, the selected applications will be uninstalled.<br><br>"
    helpMessage+="If you are unsure which applications to remove, click Cancel and contact your IT support team."

    MainDialogBody=(
        --message "$SD_DIALOG_GREETING $SD_FIRST_NAME. $message"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --icon "$SD_ICON_FILE"
        --overlayicon "$OVERLAY_ICON"
        --bannerimage "$SD_BANNER_IMAGE"
        --bannertitle "$SD_WINDOW_TITLE"
        --subtitle "$BANNER_SUBTITLE"
        --infobox "$SD_INFO_BOX_MSG"
        --messagefont size=18
        --helpmessage "$helpMessage"
        --width 900
        --height 800
        --ignorednd
        --jsonfile "$JSON_OPTIONS"
        --quitkey 0
        --button1text "Next"
        --button2text "Cancel"
        --infobutton
        --infobuttontext "Get Help"
        --infobuttonaction "$HELP_DESK_TICKET"
        --ontop
        --moveable
        --json
    )

    logMe "Displaying Adobe application selection dialog."

    # Display the dialog and capture its response.
    dialog_response=$("$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null)
    dialog_exit=$?

    # Only the primary button is considered successful.
    case "$dialog_exit" in
        0)
            ;;
        2)
            logMe "INFO: User cancelled Adobe application selection."
            return 2
            ;;
        *)
            logMe "ERROR: Adobe selection dialog failed."
            logMe "ERROR: SwiftDialog exit code: $dialog_exit"
            return 1
            ;;
    esac

    # Require a valid JSON object.
    if ! print -r -- "$dialog_response" | jq -e 'type == "object"' >/dev/null 2>&1; then
        logMe "ERROR: SwiftDialog returned an invalid JSON response."
        return 1
    fi

    # Preserve the response for the selection parser.
    temp="$dialog_response"

    logMe "Adobe application selection dialog completed successfully."
    return 0
}

function confirm_removal()
{
    local message
    local app_name
    local safe_app_name
    local dialog_exit
    local -a MainDialogBody

    # Require at least one selected application.
    if (( ${#ADOBE_SELECTED_APPS[@]} == 0 )); then
        logMe "ERROR: No Adobe applications selected for confirmation."
        return 1
    fi

    # Build the confirmation message.
    if [[ "$ADOBE_DRY_RUN" == "yes" ]]; then
        message="The following Adobe applications will be validated."
        message+="<br><br>:blue[DRY RUN: No applications will be removed.]"

    else
        message="Are you sure you want to remove the following Adobe applications?"
        message+="<br><br>:red[WARNING: This operation will uninstall "
        message+="the selected applications.]"
    fi

    message+="<br><br>"

    # Display only the applications in the validated selection.
    for app_name in "${ADOBE_SELECTED_APPS[@]}"; do

        # Recheck eligibility before displaying confirmation.
        if (( ${ADOBE_ELIGIBLE_APPS[(Ie)$app_name]} == 0 )); then

            logMe "ERROR: Ineligible application in confirmation list: $app_name"
            return 1
        fi

        # Escape application names before inserting into dialog markup.
        safe_app_name=$(jq -nr --arg name "$app_name" '$name | @html') || {
            logMe "ERROR: Unable to format application name."
            return 1
        }

        message+="• ${safe_app_name}<br>"

    done

    message+="<br>"

    if [[ "$ADOBE_DRY_RUN" == "yes" ]]; then
        message+="Click Validate to continue or Cancel to exit."
    else
        message+="Click Remove to proceed or Cancel to exit."
    fi

    # Construct the confirmation dialog.
    MainDialogBody=(
        --message "$message"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --ontop
        --icon "$SD_ICON_FILE"
        --overlayicon "$OVERLAY_ICON"
        --bannerimage "$SD_BANNER_IMAGE"
        --bannertitle "$SD_WINDOW_TITLE"
        --subtitle "$BANNER_SUBTITLE"
        --infobox "$SD_INFO_BOX_MSG"
        --messagefont size=18
        --width 900
        --height 700
        --ignorednd
        --moveable
        --quitkey 0
        --button2text "Cancel"
    )

    # Set the primary button according to execution mode.
    if [[ "$ADOBE_DRY_RUN" == "yes" ]]; then
        MainDialogBody+=(--button1text "Validate")
    else
        MainDialogBody+=(--button1text "Remove")
    fi

    logMe "Displaying Adobe removal confirmation dialog."

    # Display the dialog.
    "$SW_DIALOG" "${MainDialogBody[@]}" >/dev/null 2>&1

    dialog_exit=$?

    # Require explicit confirmation.
    case "$dialog_exit" in
        0)
            logMe "Adobe removal confirmation accepted."
            return 0
            ;;
        2)
            logMe "INFO: User cancelled Adobe removal confirmation."
            return 2
            ;;
        *)
            logMe "ERROR: Adobe confirmation dialog failed."
            logMe "ERROR: SwiftDialog exit code: $dialog_exit"
            return 1
            ;;
    esac

    logMe "Adobe removal confirmation accepted."
    return 0
}

function build_adobe_product_catalog()
{
    ####################################################################################################
    #
    # Function: build_adobe_product_catalog
    #
    # Description:
    #   Builds a read-only Adobe product catalog from the validated
    #   AdobeUninstaller inventory.
    #
    #   Resolves installed application bundles using product names,
    #   installed versions, and application metadata.
    #
    #   Evaluates removal eligibility using:
    #     - Exact SAP code and BaseVersion identity
    #     - Application bundle resolution
    #     - Current-year protection
    #     - Latest BaseVersion within each SAP code
    #     - Latest installed version within each product family
    #     - Latest resolved release year within each product family
    #     - Removal scope restrictions
    #
    #   Ambiguous or unresolved products are never eligible.
    #
    # Returns:
    #   0 = Catalog built and validated successfully.
    #   1 = Inventory, resolution, or catalog validation failed.
    #
    # Output:
    #   ADOBE_PRODUCT_CATALOG
    #
    ####################################################################################################

    local row app_dir app_name app_path app_version app_family app_year
    local name code base ver identifier
    local candidate_count matched_path matched_name matched_year
    local inventory_matches
    local catalog='[]'
    local entry result

    # Require a validated AdobeUninstaller inventory.
    [[ -n "${ADOBE_UNINSTALLER_INVENTORY:-}" ]] || {
        logMe "ERROR: Adobe inventory is unavailable."
        return 1
    }

    # Validate the inventory structure and unique product identifiers.
    if ! print -r -- "$ADOBE_UNINSTALLER_INVENTORY" | jq -e '
        type == "array" and
        all(.[];
            (.name | type == "string" and length > 0) and
            (.sapCode | type == "string" and test("^[A-Z0-9]+$")) and
            (.baseVersion | type == "string" and test("^[0-9]+(\\.[0-9]+)*$")) and
            (.installedVersion | type == "string" and test("^[0-9]+(\\.[0-9]+)*$"))
        ) and
        ([.[] | .sapCode + "#" + .baseVersion] | length) ==
        ([.[] | .sapCode + "#" + .baseVersion] | unique | length)
    ' >/dev/null 2>&1; then
        logMe "ERROR: Invalid catalog source inventory."
        return 1
    fi

    # Process each inventory record.
    while IFS= read -r row; do

        [[ -n "$row" ]] || continue

        name=$(print -r -- "$row" | jq -r '.name') || return 1
        code=$(print -r -- "$row" | jq -r '.sapCode') || return 1
        base=$(print -r -- "$row" | jq -r '.baseVersion') || return 1
        ver=$(print -r -- "$row" | jq -r '.installedVersion') || return 1

        identifier="${code}#${base}"

        candidate_count=0
        matched_path=""
        matched_name=""
        matched_year=""

        # Discover installed Adobe application directories.
        for app_dir in /Applications/Adobe*(N/); do

            # Reject symbolic links.
            [[ -L "$app_dir" ]] && continue

            app_name="${app_dir:t}"
            app_family="${app_name#Adobe }"
            app_year=""

            # Extract the release year when present.
            if [[ "$app_family" =~ ' ([0-9]{4})$' ]]; then
                app_year="${match[1]}"
                app_family="${app_family% $app_year}"
            fi

            # Require an exact normalized family-name match.
            [[ "${app_family:l}" == "${name:l}" ]] || continue

            # Resolve the actual application bundle.
            app_path=$(resolve_app_path "$app_name") || continue

            [[ -L "$app_path" ]] && continue

            # Read the installed application version.
            app_version=$(
                /usr/libexec/PlistBuddy \
                    -c 'Print :CFBundleShortVersionString' \
                    "$app_path/Contents/Info.plist" 2>/dev/null
            ) || continue

            # Require an exact version or complete version-prefix match.
            [[ "$app_version" == "$ver" ||
               "$app_version" == "${ver}."* ]] || continue

            # Reject bundle versions matching multiple inventory records.
            inventory_matches=$(
                print -r -- "$ADOBE_UNINSTALLER_INVENTORY" |
                    jq -r \
                        --arg family "$name" \
                        --arg version "$app_version" '
                        [
                            .[]
                            | select(
                                (.name | ascii_downcase) ==
                                ($family | ascii_downcase)
                            )
                            | .installedVersion as $v
                            | select(
                                $version == $v or
                                ($version | startswith($v + "."))
                            )
                        ] | length
                    '
            ) || return 1

            [[ "$inventory_matches" == "1" ]] || continue

            (( candidate_count += 1 ))

            matched_path="$app_path"
            matched_name="$app_name"
            matched_year="$app_year"

        done

        # Construct the catalog entry.
        entry=$(
            jq -n \
                --arg name "$name" \
                --arg code "$code" \
                --arg base "$base" \
                --arg version "$ver" \
                --arg id "$identifier" \
                --arg path "$matched_path" \
                --arg application "$matched_name" \
                --arg year "$matched_year" \
                --argjson matches "$candidate_count" '
                {
                    name: $name,
                    sapCode: $code,
                    baseVersion: $base,
                    installedVersion: $version,
                    identifier: $id,
                    application: $application,

                    applicationPath:
                        (if $matches == 1 then $path else null end),

                    releaseYear:
                        (
                            if $matches == 1 and
                               ($year | test("^[0-9]{4}$"))
                            then
                                ($year | tonumber)
                            else
                                null
                            end
                        ),

                    resolutionStatus:
                        (
                            if $matches == 1 then
                                "resolved"
                            elif $matches > 1 then
                                "ambiguous"
                            else
                                "inventory_only"
                            end
                        ),

                    eligible: false,
                    protectionReasons: ["Not evaluated"]
                }
            '
        ) || return 1

        catalog=$(
            print -r -- "$catalog" |
                jq -c --argjson item "$entry" '. + [$item]'
        ) || return 1

    done < <(
        print -r -- "$ADOBE_UNINSTALLER_INVENTORY" |
            jq -c '.[]'
    )

    # Evaluate protection and removal eligibility.
    #
    # Protection is deliberately conservative:
    #   1. Highest BaseVersion within each SAP code.
    #   2. Highest installed version within each named family.
    #   3. Latest resolved release year within each named family.
    #
    # Existing protection rules remain independently enforced.

    result=$(
        print -r -- "$catalog" |
            jq -c \
                --arg protect "$PROTECT_LATEST_INSTALLED" \
                --arg allowYear "$DELETE_CURRENT_YEAR" \
                --arg scope "$REMOVAL_METHOD" \
                --argjson threshold "$ADOBE_PROTECTED_YEAR" '

                def verparts:
                    split(".") | map(tonumber);

                def family:
                    .name | ascii_downcase;

                . as $all |

                map(
                    . as $p |

                    # Highest BaseVersion for this SAP code.
                    (
                        [
                            $all[]
                            | select(.sapCode == $p.sapCode)
                            | .baseVersion
                        ]
                        | sort_by(verparts)
                        | last
                    ) as $highestBase |

                    # Highest installed version within the named family.
                    (
                        [
                            $all[]
                            | select(family == ($p | family))
                            | .installedVersion
                        ]
                        | sort_by(verparts)
                        | last
                    ) as $highestInstalled |

                    # Latest resolved release year within the family.
                    (
                        [
                            $all[]
                            | select(
                                family == ($p | family) and
                                .releaseYear != null
                            )
                            | .releaseYear
                        ]
                        | max // null
                    ) as $latestFamilyYear |

                    # Detect duplicate application bundle associations.
                    (
                        [
                            $all[]
                            | select(
                                .applicationPath != null and
                                .applicationPath == $p.applicationPath
                            )
                        ]
                        | length
                    ) as $pathMatches |

                    # Determine every reason the product is protected.
                    (
                        [
                            if $p.resolutionStatus != "resolved"
                            then
                                "Unresolved application identity"
                            else
                                empty
                            end,

                            if $p.applicationPath != null and
                               $p.releaseYear == null and
                               $allowYear == "no"
                            then
                                "Unknown release year"
                            else
                                empty
                            end,

                            if $p.applicationPath != null and
                               $pathMatches != 1
                            then
                                "Ambiguous bundle association"
                            else
                                empty
                            end,

                            if $scope == "cconly" and
                               $p.releaseYear == null
                            then
                                "CC-only requires release year"
                            else
                                empty
                            end,

                            if $allowYear == "no" and
                               $p.releaseYear == null
                            then
                                "Release year unknown"
                            else
                                empty
                            end,

                            if $allowYear == "no" and
                               $p.releaseYear != null and
                               $p.releaseYear >= $threshold
                            then
                                "Protected release year"
                            else
                                empty
                            end,

                            # Preserve SAP-code BaseVersion protection.
                            if $protect == "yes" and
                               $p.baseVersion == $highestBase
                            then
                                "Latest installed BaseVersion candidate"
                            else
                                empty
                            end,

                            # Protect highest installed family version.
                            if $protect == "yes" and
                               $p.installedVersion == $highestInstalled
                            then
                                "Latest installed family version"
                            else
                                empty
                            end,

                            # Protect latest resolved family release year.
                            if $protect == "yes" and
                               $p.releaseYear != null and
                               $p.releaseYear == $latestFamilyYear
                            then
                                "Latest installed family release year"
                            else
                                empty
                            end
                        ]
                    ) as $reasons |

                    $p + {
                        latestBaseVersionCandidate: $highestBase,

                        isHighestBaseVersion:
                            ($p.baseVersion == $highestBase),

                        latestInstalledFamilyVersion:
                            $highestInstalled,

                        latestInstalledFamilyYear:
                            $latestFamilyYear,

                        isLatestInstalledFamilyVersion:
                            ($p.installedVersion == $highestInstalled),

                        protectionReasons: $reasons,

                        eligible:
                            ($reasons | length == 0)
                    }
                )
            '
    ) || {
        logMe "ERROR: Unable to evaluate Adobe catalog."
        return 1
    }

    # Reject duplicate catalog display labels.
    if ! print -r -- "$result" | jq -e '
        (
            [
                .[]
                | (
                    (if .application != ""
                     then .application
                     else .name
                     end)
                    + " [" + .identifier + "]"
                )
            ]
            | unique
            | length
        ) == length
    ' >/dev/null 2>&1; then

        logMe "ERROR: Duplicate Adobe catalog display labels."
        return 1
    fi

    # Commit the validated catalog.
    ADOBE_PRODUCT_CATALOG="$result"

    logMe "Adobe catalog records: $(print -r -- "$result" | jq 'length')"

    logMe "Adobe catalog eligible: $(print -r -- "$result" | jq '[.[] | select(.eligible)] | length')"

    logMe "Adobe catalog protection evaluation completed."

    return 0
}

function create_file_list()
{
    local entry app_name app_icon checked disabled json_array='[]' json_item
    ADOBE_DISCOVERED_APPS=()
    ADOBE_ELIGIBLE_APPS=()
    [[ -f "$JSON_OPTIONS" && ! -L "$JSON_OPTIONS" ]] || return 1
    # Catalog is the only source of discovery and eligibility.
    while IFS= read -r entry; do
        app_name=$(print -r -- "$entry" | jq -r '(if .application != "" then .application else .name end) + " [" + .identifier + "]"') || return 1
        app_icon=$(print -r -- "$entry" | jq -r '.applicationPath // "SF=app"') || return 1
        checked=$(print -r -- "$entry" | jq -r '.eligible') || return 1
        if [[ "$checked" == "true" ]]; then
            disabled=false
            ADOBE_ELIGIBLE_APPS+=("$app_name")
            logMe "ELIGIBLE: $app_name"
        else
            disabled=true
            logMe "EXCLUDED: $app_name"
        fi
        ADOBE_DISCOVERED_APPS+=("$app_name")
        json_item=$(jq -n --arg label "$app_name" --arg icon "$app_icon" --argjson checked "$checked" --argjson disabled "$disabled" \
            '{label:$label,icon:$icon,checked:$checked,disabled:$disabled}') || return 1
        json_array=$(print -r -- "$json_array" | jq -c --argjson item "$json_item" '. + [$item]') || return 1
    done < <(print -r -- "$ADOBE_PRODUCT_CATALOG" | jq -c '.[]')
    print -r -- "$json_array" | jq '{checkbox:.,checkboxstyle:{style:"switch",size:"small"}}' > "$JSON_OPTIONS" || return 1
    jq -e 'type == "object" and (.checkbox | type == "array")' "$JSON_OPTIONS" >/dev/null || return 1
    logMe "Discovered ${#ADOBE_DISCOVERED_APPS[@]} Adobe inventory products."
    logMe "Eligible ${#ADOBE_ELIGIBLE_APPS[@]} Adobe products."
    return 0
}

function validate_adobe_uninstaller()
{
    ####################################################################################################
    #
    # Function: validate_adobe_uninstaller
    #
    # Description:
    #   Retrieves and strictly validates the AdobeUninstaller inventory.
    #
    # Parameters:
    #   $1 = Optional inventory mode:
    #        "normal"       - Require at least one installed product.
    #        "post-removal" - Permit an empty inventory.
    #
    # Returns:
    #   0 = Inventory successfully validated.
    #   1 = Inventory retrieval or validation failed.
    #
    # Output:
    #   Updates ADOBE_UNINSTALLER_INVENTORY with validated JSON.
    #
    # Safety:
    #   - Rejects malformed or incomplete inventory output.
    #   - Rejects duplicate SAP code / BaseVersion combinations.
    #   - Requires a successful AdobeUninstaller exit code.
    #   - Requires the expected inventory header and footer.
    #   - Does not overwrite the existing inventory on failure.
    #
    ####################################################################################################
    local inventory_mode="${1:-normal}"
    local inventory_output
    local inventory_rows
    local inventory_json
    local inventory_count
    local uninstall_exit

    # ------------------------------------------------------------------
    # Validate inventory mode.
    # ------------------------------------------------------------------

    case "$inventory_mode" in
        normal|post-removal)
            ;;
        *)
            logMe "ERROR: Invalid Adobe inventory validation mode."
            return 1
            ;;
    esac

    # ------------------------------------------------------------------
    # Verify AdobeUninstaller exists.
    # ------------------------------------------------------------------

    if [[ ! -x "$ADOBE_UNINSTALLER" ]]; then
        logMe "ERROR: AdobeUninstaller is missing or not executable."
        return 1
    fi

    # ------------------------------------------------------------------
    # Retrieve Adobe inventory.
    #
    # AdobeUninstaller may produce sandbox warnings on stderr.
    # These are excluded from the inventory parser.
    # ------------------------------------------------------------------

    inventory_output=$("$ADOBE_UNINSTALLER" --list 2>/dev/null)

    uninstall_exit=$?

    if (( uninstall_exit != 0 )); then
        logMe "ERROR: AdobeUninstaller inventory command failed."
        logMe "ERROR: Exit code: $uninstall_exit"
        return 1
    fi

    if [[ -z "$inventory_output" ]]; then
        logMe "ERROR: AdobeUninstaller returned empty output."
        return 1
    fi

    # ------------------------------------------------------------------
    # Strictly parse AdobeUninstaller output.
    #
    # Expected format:
    #
    # Name SapCode BaseVersion Version
    # --------------------------------
    # InDesign IDSN 18.0 18.5.4
    # Creative Cloud Desktop KCCC 6.11.0 6.11.0
    #
    # AdobeUninstaller exiting with Return Code (0)
    #
    # Output is converted to tab-separated records.
    # ------------------------------------------------------------------

    inventory_rows=$(
        print -r -- "$inventory_output" |
            /usr/bin/awk '
                BEGIN {
                    state = 0
                    rows = 0
                    failed = 0
                }

                {
                    line = $0

                    sub(/\r$/, "", line)

                    # Ignore blank lines.
                    if (line ~ /^[[:space:]]*$/)
                        next

                    # State 0: Require inventory header.
                    if (state == 0) {

                        if (line !~ /^[[:space:]]*Name[[:space:]]+SapCode[[:space:]]+BaseVersion[[:space:]]+Version[[:space:]]*$/) {
                            failed = 1
                            exit 1
                        }

                        state = 1
                        next
                    }

                    # State 1: Require separator.
                    if (state == 1) {

                        if (line !~ /^[[:space:]]*-{3,}[[:space:]]*$/) {
                            failed = 1
                            exit 1
                        }

                        state = 2
                        next
                    }

                    # State 2: Parse product records or footer.
                    if (state == 2) {

                        if (line ~ /^[[:space:]]*AdobeUninstaller exiting with Return Code \(0\)[[:space:]]*$/) {
                            state = 3
                            next
                        }

                        # Product rows require at least four fields.
                        if (NF < 4) {
                            failed = 1
                            exit 1
                        }

                        sap = $(NF-2)
                        base = $(NF-1)
                        version = $NF

                        # Validate SAP code.
                        if (sap !~ /^[A-Z0-9]+$/) {
                            failed = 1
                            exit 1
                        }

                        # Validate BaseVersion.
                        if (base !~ /^[0-9]+(\.[0-9]+)*$/) {
                            failed = 1
                            exit 1
                        }

                        # Validate installed version.
                        if (version !~ /^[0-9]+(\.[0-9]+)*$/) {
                            failed = 1
                            exit 1
                        }

                        # Reconstruct application name.
                        name = $1

                        for (i = 2; i <= NF-3; i++)
                            name = name " " $i

                        if (name == "") {
                            failed = 1
                            exit 1
                        }

                        # Reject duplicate product identifiers.
                        identifier = sap "#" base

                        if (identifier in seen) {
                            failed = 1
                            exit 1
                        }

                        seen[identifier] = 1

                        print name "\t" sap "\t" base "\t" version

                        rows++
                        next
                    }

                    # State 3: Reject unexpected content after footer.
                    if (state == 3) {
                        failed = 1
                        exit 1
                    }
                }

                END {
                    # Reject incomplete output.
                    if (failed || state != 3)
                        exit 1
                }
            '
    ) || {
        logMe "ERROR: AdobeUninstaller inventory contains invalid or incomplete data."
        return 1
    }

    # ------------------------------------------------------------------
    # Convert validated records into JSON.
    # ------------------------------------------------------------------

    inventory_json=$(jq -n --arg rows "$inventory_rows" \
            '
                if $rows == "" then
                    []
                else
                    [
                        $rows
                        | split("\n")[]
                        | split("\t")
                        | {
                            name: .[0],
                            sapCode: .[1],
                            baseVersion: .[2],
                            installedVersion: .[3]
                        }
                    ]
                end
            '
    ) || {
        logMe "ERROR: Failed to convert Adobe inventory to JSON."
        return 1
    }

    # ------------------------------------------------------------------
    # Validate JSON structure.
    # ------------------------------------------------------------------

    if ! print -r -- "$inventory_json" |
        jq -e '
            type == "array" and
            all(.[];
                (.name | type == "string") and
                (.sapCode | type == "string") and
                (.baseVersion | type == "string") and
                (.installedVersion | type == "string")
            )
        ' >/dev/null 2>&1; then

        logMe "ERROR: Adobe inventory JSON validation failed."
        return 1
    fi

    # ------------------------------------------------------------------
    # Count validated inventory records.
    # ------------------------------------------------------------------

    inventory_count=$(print -r -- "$inventory_json" | jq -er 'length') || {
        logMe "ERROR: Unable to count Adobe inventory records."
        return 1
    }

    # ------------------------------------------------------------------
    # Handle empty inventory.
    #
    # Normal mode requires installed products.
    # Post-removal mode permits zero products.
    # ------------------------------------------------------------------

    if (( inventory_count == 0 )); then

        if [[ "$inventory_mode" != "post-removal" ]]; then
            logMe "ERROR: AdobeUninstaller returned no installed products."
            return 1
        fi
        logMe "INFO: AdobeUninstaller inventory is empty after removal."
    fi

    # ------------------------------------------------------------------
    # Commit the validated inventory.
    #
    # The global variable is updated only after every validation passes.
    # ------------------------------------------------------------------

    ADOBE_UNINSTALLER_INVENTORY="$inventory_json"

    logMe "AdobeUninstaller inventory validated successfully."
    logMe "Adobe inventory records: $inventory_count"

    return 0
}

function validate_adobe_product()
{
    local base_code="$1"
    local base_version="$2"
    local match_count

    if [[ ! "$base_code" =~ '^[A-Z0-9]+$' ]]; then
        logMe "ERROR: Invalid Adobe SAP code."
        return 1
    fi

    if [[ ! "$base_version" =~ '^[0-9]+(\.[0-9]+)*$' ]]; then
        logMe "ERROR: Invalid Adobe base version."
        return 1
    fi

    match_count=$(print -r -- "$ADOBE_UNINSTALLER_INVENTORY" | jq -r \
                --arg code "$base_code" \
                --arg version "$base_version" \
                '[
                    .[]
                    | select(
                        .sapCode == $code and
                        .baseVersion == $version
                    )
                ] | length'
    ) || return 1

    if [[ "$match_count" != "1" ]]; then
        logMe "ERROR: Expected exactly one matching Adobe product."
        logMe "ERROR: Product: ${base_code}#${base_version}"
        logMe "ERROR: Matches: $match_count"
        return 1
    fi

    logMe "Validated Adobe product: ${base_code}#${base_version}"

    return 0
}

function resolve_adobe_product()
{
    local label="$1"
    local record
    local app_path
    local current_version
    local identifier

    record=$(print -r -- "$ADOBE_PRODUCT_CATALOG" | jq -ce --arg label "$label" '
        [.[] | select(((if .application != "" then .application else .name end) + " [" + .identifier + "]") == $label)] |
        if length == 1 and .[0].eligible == true then .[0] else empty end') || return 1
    app_path=$(print -r -- "$record" | jq -er '.applicationPath') || return 1
    [[ "$app_path" == /Applications/*/*.app && -d "$app_path" && ! -L "$app_path" ]] || return 1
    current_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app_path/Contents/Info.plist" 2>/dev/null) || return 1

    print -r -- "$record" | jq -e --arg version "$current_version" '.installedVersion as $v | ($version == $v or ($version | startswith($v + ".")))' >/dev/null || return 1
    identifier=$(print -r -- "$record" | jq -r '.identifier') || return 1
    print -r -- "$ADOBE_UNINSTALLER_INVENTORY" | jq -e --arg id "$identifier" '[.[] | select((.sapCode + "#" + .baseVersion) == $id)] | length == 1' >/dev/null || return 1
    print -r -- "$record" | jq -c '{application:.application,path:.applicationPath,
        releaseYear:.releaseYear,sapCode:.sapCode,baseVersion:.baseVersion,
        installedVersion:.installedVersion,inventoryVersion:.installedVersion,
        uninstallIdentifier:.identifier}'
}

####################################################################################################
#
# Extract / Resolve functions (App Path, Base Code, SAP Version)
#
####################################################################################################

function resolve_app_path()
{
    local app_name="$1"
    local app_dir="/Applications/$app_name"
    local expected_app="$app_dir/$app_name.app"
    local -a app_bundles

    # Validate the application directory.
    [[ -d "$app_dir" && ! -L "$app_dir" ]] || {
        logMe "ERROR: Invalid Adobe application directory: $app_dir"
        return 1
    }

    # Prefer an exact application-name match.
    if [[ -d "$expected_app" && ! -L "$expected_app" ]]; then
        print -r -- "$expected_app"
        return 0
    fi

    # Fall back only when exactly one application bundle exists.
    app_bundles=( "$app_dir"/*.app(N) )

    if (( ${#app_bundles[@]} == 1 )); then

        [[ ! -L "${app_bundles[1]}" ]] || {
            logMe "ERROR: Application bundle is a symbolic link."
            return 1
        }

        print -r -- "${app_bundles[1]}"
        return 0
    fi

    logMe "ERROR: Unable to uniquely resolve application bundle in $app_dir"
    return 1
}

function file_list_no_prompt ()
{
    local app_name

    ADOBE_SELECTED_APPS=()

    for app_name in "${ADOBE_ELIGIBLE_APPS[@]}"; do
        ADOBE_SELECTED_APPS+=("$app_name")
    done

    logMe "Silent mode selected ${#ADOBE_SELECTED_APPS[@]} applications."
    return 0
}

function parse_adobe_selection ()
{
    local dialog_response="$1"
    local app_name
    local selected
    local -a validated_apps=()

    ADOBE_SELECTED_APPS=()

    # Validate the response structure.
    if ! print -r -- "$dialog_response" |
        jq -e 'type == "object"' >/dev/null 2>&1; then

        logMe "ERROR: Invalid SwiftDialog selection response."
        return 1
    fi

    # Process each discovered application.
    for app_name in "${ADOBE_DISCOVERED_APPS[@]}"; do

        # Require an explicit boolean value.
        selected=$(print -r -- "$dialog_response" | jq -r \
            --arg name "$app_name" \
            '
                if has($name) and
                (.[$name] | type == "boolean")
                then
                    .[$name] | tostring
                else
                    error("Missing or invalid checkbox value")
                end
            '
        ) || {
            logMe "ERROR: Invalid selection value for $app_name"
            return 1
        }

        case "$selected" in
            true)
                ;;
            false)
                continue
                ;;
            *)
                logMe "ERROR: Unexpected selection value for $app_name"
                return 1
                ;;
        esac

        # Ignore explicitly unselected applications.
        [[ "$selected" == "true" ]] || continue

        # Verify the application is eligible.
        if (( ${ADOBE_ELIGIBLE_APPS[(Ie)$app_name]} == 0 )); then
            logMe "ERROR: Protected application was selected: $app_name"
            return 1
        fi

        # Prevent duplicate selections.
        if (( ${validated_apps[(Ie)$app_name]} != 0 )); then
            logMe "ERROR: Duplicate Adobe application selection: $app_name"
            return 1
        fi

        validated_apps+=("$app_name")

    done

    # Require at least one selected application.
    if (( ${#validated_apps[@]} == 0 )); then

        logMe "INFO: No Adobe applications selected for removal."
        return 1
    fi

    # Commit the validated selection.
    ADOBE_SELECTED_APPS=("${validated_apps[@]}")

    logMe "Validated ${#ADOBE_SELECTED_APPS[@]} Adobe application selections."

    for app_name in "${ADOBE_SELECTED_APPS[@]}"; do
        logMe "SELECTED: $app_name"
    done

    return 0
}

####################################################################################################
#
# Removal functions
#
####################################################################################################

function is_adobe_application_running()
{
    ####################################################################################################
    #
    # Function: is_adobe_application_running
    #
    # Description:
    #   Determines whether processes are running from a specific
    #   Adobe application installation.
    #
    #   Uses the resolved application directory rather than process
    #   names, allowing different installed Adobe versions to be
    #   distinguished.
    #
    # Parameters:
    #   $1 = Absolute path to the Adobe application bundle.
    #
    # Returns:
    #   0 = Application is running.
    #   1 = Application is not running.
    #   2 = Unable to reliably determine running state.
    #
    ####################################################################################################

    local app_path="$1"
    local app_directory
    local process_pid
    local process_path
    local process_list
    local executable_path

    # Validate the application bundle.
    if [[ -z "$app_path" ||
          "$app_path" != /Applications/*/*.app ||
          ! -d "$app_path" ||
          -L "$app_path" ]]; then

        logMe "ERROR: Invalid Adobe application path: $app_path"
        return 2
    fi

    app_directory="${app_path:h}"

    # Retrieve running process identifiers.
    process_list=$(/bin/ps -axo pid= 2>/dev/null) || {
        logMe "ERROR: Unable to retrieve running processes."
        return 2
    }

    # Examine each process executable.
    while IFS= read -r process_pid; do

        [[ "$process_pid" =~ '^[0-9]+$' ]] || continue

        # Obtain the executable path reported by ps.
        process_path=$(/bin/ps -p "$process_pid" -o comm= 2>/dev/null)

        [[ -n "$process_path" ]] || continue

        # Only consider executables inside this Adobe installation.
        if [[ "$process_path" == "$app_directory/"* ]]; then

            logMe "INFO: Running Adobe application detected."
            logMe "INFO: Application: $app_path"
            logMe "INFO: Process PID: $process_pid"
            logMe "INFO: Executable: $process_path"

            return 0
        fi

    done <<< "$process_list"

    return 1
}

function remove_adobe_application ()
{

    ####################################################################################################
    #
    # Function: remove_adobe_application
    #
    # Description:
    #   Validates and removes an Adobe application using AdobeUninstaller.
    #
    #   Performs:
    #     - Eligibility validation
    #     - Current-year protection
    #     - Fresh inventory retrieval
    #     - Unified product resolution
    #     - Exact product validation
    #     - Dry-run handling
    #     - AdobeUninstaller execution
    #     - Post-removal inventory comparison
    #
    # Returns:
    #   0 = Dry run passed or removal verified.
    #   1 = Application processing failed.
    #   2 = Critical inventory discrepancy or unverifiable live state.
    #
    ####################################################################################################
    local app_name="$1"
    local app_year=""
    local product_json
    local product_identifier
    local sap_code
    local base_version
    local before_inventory
    local after_inventory
    local uninstall_exit
    local comparison_exit
    local latest_check_exit
    local app_path
    local running_check_exit

    logMe "Processing Adobe application: $app_name"

    # Verify that the application is eligible for removal.
    if (( ${ADOBE_ELIGIBLE_APPS[(Ie)$app_name]} == 0 )); then
        logMe "ERROR: Application is not eligible for removal: $app_name"
        return 1
    fi

    # Refresh inventory and rebuild protection decisions immediately before removal.
    if ! validate_adobe_uninstaller || ! build_adobe_product_catalog; then
        logMe "CRITICAL: Unable to refresh Adobe product catalog."
        logMe "CRITICAL: Remaining Adobe removals must be cancelled."
        return 2
    fi
    product_json=$(resolve_adobe_product "$app_name") || {
        logMe "ERROR: Product no longer resolves as eligible: $app_name"
        return 1
    }

    # Extract validated product information.
    product_identifier=$(print -r -- "$product_json" | jq -er '.uninstallIdentifier | select(type == "string" and length > 0)') || {
        logMe "ERROR: Unable to extract Adobe uninstall identifier."
        return 1
    }

    sap_code=$(print -r -- "$product_json" | jq -er '.sapCode') || return 1
    base_version=$(print -r -- "$product_json" | jq -er '.baseVersion') || return 1

    # Verify the identifier agrees with its components.
    if [[ "$product_identifier" != "${sap_code}#${base_version}" ]]; then
        logMe "ERROR: Adobe product identifier mismatch."
        return 1
    fi

    # Independently validate the exact inventory record.
    if ! validate_adobe_product "$sap_code" "$base_version"; then
        logMe "ERROR: Adobe product validation failed: $app_name"
        return 1
    fi

    # ------------------------------------------------------------------
    # Detect running Adobe applications.
    #
    # Never uninstall an application while processes belonging to its
    # installation directory are running.
    # ------------------------------------------------------------------

    app_path=$(print -r -- "$product_json" | jq -er '.path') || {
        logMe "ERROR: Unable to determine Adobe application path."
        return 1
    }

    is_adobe_application_running "$app_path"
    running_check_exit=$?

    case "$running_check_exit" in

        0)
            logMe "WARNING: Adobe application is currently running."
            logMe "WARNING: Skipping removal: $app_name"
            return 3
            ;;

        1)
            logMe "INFO: Adobe application is not running."
            logMe "INFO: Safe to continue eligibility checks."
            ;;

        2)
            logMe "ERROR: Unable to determine Adobe application running state."
            logMe "ERROR: Skipping removal for safety: $app_name"
            return 1
            ;;

        *)
            logMe "ERROR: Unexpected*running-app detection result."
            return 1
            ;;

    esac
    # Dry-run mode never executes AdobeUninstaller removal.
    if [[ "$ADOBE_DRY_RUN" == "yes" ]]; then

        logMe "DRY RUN: Would remove $app_name"
        logMe "DRY RUN: Product identifier: $product_identifier"
        logMe "DRY RUN PASSED: $app_name"

        return 0
    fi

    # Capture the validated inventory immediately before removal.
    before_inventory="$ADOBE_UNINSTALLER_INVENTORY"

    logMe "Captured pre-removal Adobe inventory."

    # Execute AdobeUninstaller.
    logMe "Uninstalling $app_name"

    "$ADOBE_UNINSTALLER" "--products=$product_identifier" 2>&1

    uninstall_exit=$?

    if (( uninstall_exit != 0 )); then
        logMe "ERROR: Adobe uninstall failed for $app_name"
        logMe "ERROR: Exit code: $uninstall_exit"
        logMe "CRITICAL: Uninstall outcome requires verification before continuing."
        return 2
    fi

    logMe "AdobeUninstaller completed with exit code 0."

    # Refresh inventory after removal.
    # An empty inventory is permitted after removing the final product.
    if ! validate_adobe_uninstaller "post-removal"; then

        logMe "CRITICAL: Unable to retrieve post-removal Adobe inventory."
        logMe "CRITICAL: Removal cannot be verified."

        return 2
    fi

    after_inventory="$ADOBE_UNINSTALLER_INVENTORY"

    # Compare the complete before-and-after inventories.
    compare_adobe_inventories "$before_inventory" "$after_inventory" "$product_identifier"
    comparison_exit=$?

    case "$comparison_exit" in

        0)

            logMe "REMOVAL VERIFIED: $app_name"
            return 0
            ;;

        1)

            logMe "ERROR: Adobe removal verification failed."
            logMe "ERROR: Application: $app_name"

            return 2
            ;;

        2)

            logMe "CRITICAL: Unexpected Adobe inventory changes."
            logMe "CRITICAL: Stopping further removal operations."

            return 2
            ;;

        *)

            logMe "CRITICAL: Unexpected inventory comparison result."
            return 2
            ;;

    esac
}

function execute_adobe_removal()
{
    ####################################################################################################
    #
    # Function: execute_adobe_removal
    #
    # Description:
    #   Processes selected Adobe applications through the validated
    #   removal engine.
    #
    #   Tracks successful, failed, and skipped applications separately.
    #   Applications detected as running are skipped without interrupting
    #   the remaining removal queue.
    #
    #   Critical failures immediately stop further processing.
    #
    # Removal return codes:
    #   0 = Removal verified or dry-run validation passed.
    #   1 = Application processing failed.
    #   2 = Critical failure requiring immediate termination.
    #   3 = Application skipped because it is running.
    #
    # Function returns:
    #   0 = Workflow completed without failures.
    #   1 = One or more application failures occurred.
    #   2 = Critical failure terminated the workflow.
    #
    ####################################################################################################

    local app_name
    local total_apps
    local completed_apps=0
    local failed_apps=0
    local skipped_apps=0
    local processed_apps=0
    local removal_exit
    local critical_failure=0
    local progress_percent
    local progress_status
    local progress_text

    total_apps=${#ADOBE_SELECTED_APPS[@]}

    # ------------------------------------------------------------------
    # Verify applications are queued.
    # ------------------------------------------------------------------

    if (( total_apps == 0 )); then
        logMe "INFO: No Adobe applications queued for removal."
        return 0
    fi

    logMe "Starting Adobe removal workflow."
    logMe "Applications queued: $total_apps"

    # ------------------------------------------------------------------
    # Initialize SwiftDialog progress reporting.
    # ------------------------------------------------------------------

    if [[ "$SCRIPT_METHOD" == "prompt" ]]; then

        if ! start_adobe_progress; then
            logMe "ERROR: Unable to initialize Adobe progress dialog."
            return 1
        fi

    fi

    # ------------------------------------------------------------------
    # Process each selected Adobe application.
    # ------------------------------------------------------------------

    for app_name in "${ADOBE_SELECTED_APPS[@]}"; do

        logMe "Processing $app_name"

        # Update the current application status.
        update_display_list \
            "change" "$app_name" "wait" "Processing..." || true

        # Execute the validated removal engine.
        remove_adobe_application "$app_name"
        removal_exit=$?

        (( ++processed_apps ))

        # --------------------------------------------------------------
        # Evaluate removal result.
        # --------------------------------------------------------------

        case "$removal_exit" in

            0)
                # Successful removal or dry-run validation.
                (( ++completed_apps ))

                if [[ "$ADOBE_DRY_RUN" == "yes" ]]; then
                    progress_status="Validated"
                else
                    progress_status="Removed"
                fi

                logMe "SUCCESS: $app_name"

                update_display_list \
                    "change" "$app_name" "success" "$progress_status" || true
                ;;

            1)
                # Noncritical application failure.
                (( ++failed_apps ))

                logMe "ERROR: Failed to process $app_name"

                update_display_list \
                    "change" "$app_name" "fail" "Failed" || true
                ;;

            2)
                # Critical failure. Stop remaining removals.
                (( ++failed_apps ))

                critical_failure=1

                logMe "CRITICAL: Unable to safely process $app_name"
                logMe "CRITICAL: Remaining Adobe removal queue cancelled."

                update_display_list \
                    "change" "$app_name" "error" "Critical failure" || true
                ;;

            3)
                # Application is running. Skip without counting failure.
                (( ++skipped_apps ))

                logMe "SKIPPED: $app_name"
                logMe "SKIPPED: Application is currently running."

                update_display_list "change" "$app_name" "error" "Skipped: Application Running" || true
                ;;

            *)
                # Unexpected return code is treated as critical.
                (( ++failed_apps ))

                critical_failure=1

                logMe "CRITICAL: Unexpected removal return code: $removal_exit"
                logMe "CRITICAL: Remaining Adobe removal queue cancelled."

                update_display_list \
                    "change" "$app_name" "error" "Unexpected error" || true
                ;;

        esac

        # --------------------------------------------------------------
        # Update overall progress.
        # --------------------------------------------------------------

        progress_percent=$((100 * processed_apps / total_apps))

        progress_text="Processed ${processed_apps} of ${total_apps} applications"

        update_display_list \
            "progress" "" "" "" "$progress_text" "$progress_percent" || true

        # --------------------------------------------------------------
        # Stop immediately after a critical failure.
        # --------------------------------------------------------------

        if (( critical_failure != 0 )); then
            break
        fi

    done

    # ------------------------------------------------------------------
    # Preserve workflow results.
    # ------------------------------------------------------------------

    ADOBE_REMOVAL_FAILURES=$failed_apps
    ADOBE_REMOVAL_SKIPPED=$skipped_apps

    logMe "Adobe removal workflow completed."
    logMe "Successful: $completed_apps"
    logMe "Skipped: $skipped_apps"
    logMe "Failed: $failed_apps"

    # ------------------------------------------------------------------
    # Report incomplete processing after critical failure.
    # ------------------------------------------------------------------

    if (( critical_failure != 0 )); then

        logMe "CRITICAL: ${processed_apps} of ${total_apps} applications processed."
        logMe "CRITICAL: Remaining applications were not attempted."

    fi

    # ------------------------------------------------------------------
    # Complete SwiftDialog progress reporting.
    # ------------------------------------------------------------------

    finish_adobe_progress \
        "$completed_apps" \
        "$failed_apps" \
        "$skipped_apps" || true

    # ------------------------------------------------------------------
    # Return overall workflow result.
    # ------------------------------------------------------------------

    if (( critical_failure != 0 )); then
        logMe "CRITICAL: Adobe removal workflow terminated early."
        return 2
    fi

    if (( failed_apps > 0 )); then
        return 1
    fi

    return 0
}

function compare_adobe_inventories ()
{
    ####################################################################################################
    #
    # Function: compare_adobe_inventories
    #
    # Description:
    #   Compares AdobeUninstaller inventories before and after removal.
    #
    #   Verifies that:
    #     - The intended product existed before removal.
    #     - The intended product no longer exists.
    #     - No unrelated products disappeared.
    #     - No unexpected products appeared.
    #
    # Parameters:
    #   $1 = Inventory JSON before removal
    #   $2 = Inventory JSON after removal
    #   $3 = Expected uninstall identifier (SAPCode#BaseVersion)
    #
    # Returns:
    #   0 = Expected inventory change verified.
    #   1 = Target removal not verified or invalid input.
    #   2 = Unexpected inventory changes detected.
    #
    ####################################################################################################

    local before_inventory="$1"
    local after_inventory="$2"
    local expected_identifier="$3"

    local comparison_json
    local comparison_status
    local product_identifier
    local other_changed

    # Validate the expected product identifier.
    if [[ ! "$expected_identifier" =~ '^[A-Z0-9]+#[0-9]+(\.[0-9]+)*$' ]]; then
        logMe "ERROR: Invalid expected Adobe product identifier."
        return 1
    fi

    # Compare the complete Adobe inventories.
    comparison_json=$(
        jq -n \
            --argjson before "$before_inventory" \
            --argjson after "$after_inventory" \
            --arg expected "$expected_identifier" \
            '
                # Validate inventory structure and field values.
                def valid_inventory:
                    type == "array" and
                    all(.[];
                        type == "object" and
                        (.name |
                            type == "string" and length > 0) and
                        (.sapCode |
                            type == "string" and
                            test("^[A-Z0-9]+$")) and
                        (.baseVersion |
                            type == "string" and
                            test("^[0-9]+(\\.[0-9]+)*$")) and
                        (.installedVersion |
                            type == "string" and
                            test("^[0-9]+(\\.[0-9]+)*$"))
                    );

                # Construct an exact Adobe product identifier.
                def key:
                    .sapCode + "#" + .baseVersion;

                # Extract product identifiers.
                def ids:
                    map(key);

                # Reject malformed inventories.
                if (($before | valid_inventory) | not) or
                   (($after | valid_inventory) | not) then

                    {
                        status: "invalid",
                        reason: "Malformed inventory"
                    }

                else

                    ($before | ids) as $b |
                    ($after | ids) as $a |

                    # Reject duplicate identifiers.
                    if (($b | unique | length) != ($b | length)) or
                       (($a | unique | length) != ($a | length)) then

                        {
                            status: "invalid",
                            reason: "Duplicate identifiers"
                        }

                    else

                        # Find products removed from the inventory.
                        ([
                            $b[]
                            | select(
                                . as $id |
                                ($a | index($id)) == null
                            )
                        ] | unique) as $removed |

                        # Find products added to the inventory.
                        ([
                            $a[]
                            | select(
                                . as $id |
                                ($b | index($id)) == null
                            )
                        ] | unique) as $added |

                        # Compare complete unrelated product records.
                        ([
                            $before[]
                            | select(key != $expected)
                        ] | sort_by(key)) as $other_before |

                        ([
                            $after[]
                            | select(key != $expected)
                        ] | sort_by(key)) as $other_after |

                        {
                            status: (
                                if ($b | index($expected)) == null then
                                    "invalid"

                                elif (
                                    $removed == [$expected] and
                                    ($added | length) == 0 and
                                    $other_before == $other_after
                                ) then
                                    "verified"

                                elif (
                                    ($removed | length) == 0 and
                                    ($added | length) == 0 and
                                    $other_before == $other_after
                                ) then
                                    "not_removed"

                                else
                                    "critical"
                                end
                            ),

                            expected: $expected,
                            removed: $removed,
                            added: $added,
                            otherChanged: (
                                $other_before != $other_after
                            ),
                            beforeCount: ($b | length),
                            afterCount: ($a | length)
                        }

                    end
                end
            '
    ) || {
        logMe "ERROR: Unable to compare Adobe inventories."
        return 1
    }

    # Extract the comparison status.
    comparison_status=$(print -r -- "$comparison_json" | jq -er '.status') || {
        logMe "ERROR: Unable to determine inventory comparison status."
        return 1
    }

    case "$comparison_status" in

        verified)

            logMe "Adobe inventory comparison passed."
            logMe "Verified removal: $expected_identifier"

            return 0
            ;;

        not_removed)

            logMe "ERROR: Target Adobe product remains installed."
            logMe "ERROR: Product: $expected_identifier"

            return 1
            ;;

        critical)

            logMe "CRITICAL: Unexpected Adobe inventory changes detected."
            logMe "CRITICAL: Expected removal: $expected_identifier"

            # Report all missing product identifiers.
            while IFS= read -r product_identifier; do
                [[ -n "$product_identifier" ]] || continue
                logMe "CRITICAL: Removed product: $product_identifier"
            done < <(print -r -- "$comparison_json" | jq -r '.removed[]')

            # Report all unexpected new product identifiers.
            while IFS= read -r product_identifier; do
                [[ -n "$product_identifier" ]] || continue
                logMe "CRITICAL: Unexpected new product: $product_identifier"
            done < <(print -r -- "$comparison_json" | jq -r '.added[]')

            # Detect modifications to unrelated products.
            other_changed=$( print -r -- "$comparison_json" | jq -r '.otherChanged') || {
                logMe "ERROR: Unable to determine unrelated product changes."
                return 2
            }

            if [[ "$other_changed" == "true" ]]; then
                logMe "CRITICAL: One or more unrelated Adobe products changed."
                logMe "CRITICAL: Product name, version, or inventory membership differs."

            fi

            return 2
            ;;

        invalid)

            logMe "ERROR: Adobe inventory comparison input is invalid."

            return 1
            ;;

        *)

            logMe "ERROR: Unexpected Adobe inventory comparison status."
            logMe "ERROR: Status: $comparison_status"

            return 1
            ;;

    esac
}

function acquire_execution_lock ()
{
    ####################################################################################################
    #
    # Function: acquire_execution_lock
    #
    # Description:
    #   Prevents multiple instances of RemoveAdobe.sh from running
    #   simultaneously.
    #
    # Returns:
    #   0 = Lock acquired successfully.
    #   1 = Lock already exists or acquisition failed.
    #
    ####################################################################################################
    local lock_pid
    local lock_token

    # Prevent duplicate acquisition within the same process.
    if [[ "$ADOBE_LOCK_ACQUIRED" == "yes" ]]; then
        logMe "ERROR: Execution lock has already been acquired."
        return 1
    fi

    # Require root execution.
    if (( EUID != 0 )); then
        logMe "ERROR: Root privileges are required to acquire the lock."
        return 1
    fi

    # Atomically create the lock directory.
    if ! (
        umask 077
        /bin/mkdir -m 700 "$ADOBE_LOCK_DIR"
        ) 2>/dev/null; then

        logMe "ERROR: Another RemoveAdobe.sh instance may be running."
        logMe "ERROR: Execution lock exists or could not be created."
        logMe "ERROR: Lock location: $ADOBE_LOCK_DIR"

        if [[ -f "$ADOBE_LOCK_DIR/pid" ]]; then

            lock_pid=$(/bin/cat "$ADOBE_LOCK_DIR/pid" 2>/dev/null)
            if [[ "$lock_pid" =~ '^[0-9]+$' ]]; then
                if /bin/kill -0 "$lock_pid" 2>/dev/null; then
                    logMe "INFO: Lock owner PID $lock_pid is active."
                else
                    logMe "WARNING: Lock owner PID $lock_pid is not accessible or no longer exists."
                    logMe "WARNING: Manual lock inspection is required."
                fi

            fi
        fi

        return 1
    fi

    # Generate a unique token for this execution.
    lock_token=$(/usr/bin/uuidgen) || {
        logMe "ERROR: Unable to generate execution lock token."
        /bin/rmdir "$ADOBE_LOCK_DIR" 2>/dev/null
        return 1
    }

    # Record the owning process.
    if ! print -r -- "$$" > "$ADOBE_LOCK_DIR/pid"; then

        logMe "ERROR: Unable to record execution lock PID."
        /bin/rm -f -- "$ADOBE_LOCK_DIR/pid"
        /bin/rmdir "$ADOBE_LOCK_DIR" 2>/dev/null

        return 1
    fi

    # Record the unique ownership token.
    if ! print -r -- "$lock_token" > "$ADOBE_LOCK_DIR/token"; then

        logMe "ERROR: Unable to record execution lock token."

        /bin/rm -f -- "$ADOBE_LOCK_DIR/pid"
        /bin/rm -f -- "$ADOBE_LOCK_DIR/token"
        /bin/rmdir "$ADOBE_LOCK_DIR" 2>/dev/null

        return 1
    fi

    /bin/chmod 600 "$ADOBE_LOCK_DIR/pid" "$ADOBE_LOCK_DIR/token" || {
        logMe "ERROR: Unable to secure execution lock files."
        /bin/rm -f -- "$ADOBE_LOCK_DIR/pid" "$ADOBE_LOCK_DIR/token"
        /bin/rmdir "$ADOBE_LOCK_DIR" 2>/dev/null

        return 1
    }

    ADOBE_LOCK_TOKEN="$lock_token"
    ADOBE_LOCK_ACQUIRED="yes"

    logMe "Single-instance execution lock acquired."
    logMe "Execution lock PID: $$"

    return 0
}

function release_execution_lock ()
{
    ####################################################################################################
    #
    # Function: release_execution_lock
    #
    # Description:
    #   Releases the execution lock only when the current process
    #   owns it.
    #
    ####################################################################################################
    local stored_pid
    local stored_token

    # Nothing to release.
    if [[ "$ADOBE_LOCK_ACQUIRED" != "yes" ]]; then
        return 0
    fi

    # Verify the lock directory still exists.
    if [[ ! -d "$ADOBE_LOCK_DIR" || -L "$ADOBE_LOCK_DIR" ]]; then

        logMe "WARNING: Execution lock directory is missing or invalid."
        return 1
    fi

    stored_pid=$(/bin/cat "$ADOBE_LOCK_DIR/pid" 2>/dev/null) || {
        logMe "ERROR: Unable to read execution lock PID."
        return 1
    }

    stored_token=$(/bin/cat "$ADOBE_LOCK_DIR/token" 2>/dev/null) || {
        logMe "ERROR: Unable to read execution lock token."
        return 1
    }

    # Verify ownership.
    if [[ "$stored_pid" != "$$" || "$stored_token" != "$ADOBE_LOCK_TOKEN" ]]; then
        logMe "CRITICAL: Execution lock ownership mismatch."
        logMe "CRITICAL: Refusing to remove another process's lock."

        return 1
    fi

    # Remove only the files created by this locking mechanism.
    if ! /bin/rm -f -- "$ADOBE_LOCK_DIR/pid" "$ADOBE_LOCK_DIR/token"; then
        logMe "ERROR: Unable to remove execution lock files."
        return 1
    fi

    if ! /bin/rmdir "$ADOBE_LOCK_DIR"; then
        logMe "ERROR: Unable to remove execution lock directory."
        return 1
    fi

    ADOBE_LOCK_ACQUIRED="no"
    ADOBE_LOCK_TOKEN=""

    logMe "Single-instance execution lock released."

    return 0
}

function start_adobe_progress ()
{
    local app_name
    local progress_json
    local list_json='[]'
    local item_json
    local dialog_message
    local app_icon

    local -a ProgressDialogBody=()

    [[ "$SCRIPT_METHOD" == "prompt" ]] || return 0

    ADOBE_PROGRESS_TOTAL=${#ADOBE_SELECTED_APPS[@]}
    ADOBE_PROGRESS_COMPLETED=0
    ADOBE_PROGRESS_ACTIVE="no"
    ADOBE_PROGRESS_PID=""

    if (( ADOBE_PROGRESS_TOTAL == 0 )); then
        logMe "ERROR: No applications available for progress reporting."
        return 1
    fi

    if [[ ! -f "$JSON_DIALOG_BLOB" ||
          ! -f "$DIALOG_COMMAND_FILE" ]]; then

        logMe "ERROR: SwiftDialog progress files are missing."
        return 1
    fi

    # Build the list of selected applications.
    for app_name in "${ADOBE_SELECTED_APPS[@]}"; do


        app_icon=$(print -r -- "$ADOBE_PRODUCT_CATALOG" | jq -er --arg label "$app_name" '
            [.[] | select(((if .application != "" then .application else .name end) + " [" + .identifier + "]") == $label)] |
            if length == 1 then (.[0].applicationPath // "SF=app") else empty end') || app_icon="SF=app"

        item_json=$(
            jq -n \
                --arg title "$app_name" \
                --arg icon "$app_icon" \
                '{
                    title: $title,
                    icon: $icon,
                    status: "pending",
                    statustext: "Pending"
                }'
        ) || return 1

        list_json=$(print -r -- "$list_json" | jq --argjson item "$item_json" '. + [$item]') || return 1

    done

    # Construct progress dialog JSON.
    progress_json=$(jq -n --argjson items "$list_json" '{listitem: $items}') || return 1

    # Write the progress configuration.
    print -r -- "$progress_json" > "$JSON_DIALOG_BLOB" || return 1

    # Reset the command file.
    : > "$DIALOG_COMMAND_FILE" || return 1

    if [[ "$ADOBE_DRY_RUN" == "yes" ]]; then
        dialog_message="Validating selected Adobe applications."
    else
        dialog_message="Removing selected Adobe applications."
    fi

    ProgressDialogBody=(
        --message "$dialog_message"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --icon "$SD_ICON_FILE"
        --overlayicon "$OVERLAY_ICON"
        --bannerimage "$SD_BANNER_IMAGE"
        --bannertitle "$SD_WINDOW_TITLE"
        --subtitle "$BANNER_SUBTITLE"
        --infobox "$SD_INFO_BOX_MSG"
        --messagefont size=18
        --width 900
        --height 700
        --ignorednd
        --ontop
        --moveable
        --jsonfile "$JSON_DIALOG_BLOB"
        --commandfile "$DIALOG_COMMAND_FILE"
        --progress 100
        --progresstext "Preparing Adobe applications..."
        --button1text "Close"
        --button1disabled
        --quitkey 0
    )

    logMe "Starting Adobe progress dialog."

    "$SW_DIALOG" "${ProgressDialogBody[@]}" >/dev/null 2>&1 &

    ADOBE_PROGRESS_PID=$!

    /bin/sleep 0.3

    if ! /bin/kill -0 "$ADOBE_PROGRESS_PID" 2>/dev/null; then
        logMe "ERROR: SwiftDialog progress dialog failed to start."
        ADOBE_PROGRESS_PID=""
        return 1
    fi

    ADOBE_PROGRESS_ACTIVE="yes"

    logMe "Adobe progress dialog initialized."

    return 0
}

function finish_adobe_progress()
{
    ####################################################################################################
    #
    # Function: finish_adobe_progress
    #
    # Description:
    #   Completes SwiftDialog progress reporting with separate counts
    #   for successful, failed, and skipped applications.
    #
    # Parameters:
    #   $1 = Completed applications.
    #   $2 = Failed applications.
    #   $3 = Skipped applications.
    #
    ####################################################################################################

    local completed="${1:-0}"
    local failed="${2:-0}"
    local skipped="${3:-0}"
    local final_message

    # Silent mode does not use SwiftDialog.
    [[ "$SCRIPT_METHOD" == "prompt" ]] || return 0

    # Progress dialog must be active.
    [[ "$ADOBE_PROGRESS_ACTIVE" == "yes" ]] || return 0

    # ------------------------------------------------------------------
    # Construct the final progress message.
    # ------------------------------------------------------------------

    if [[ "$ADOBE_DRY_RUN" == "yes" ]]; then

        final_message="Validation complete. "
        final_message+="Passed: ${completed}. "
        final_message+="Skipped: ${skipped}. "
        final_message+="Failed: ${failed}."

    else

        final_message="Removal complete. "
        final_message+="Verified: ${completed}. "
        final_message+="Skipped: ${skipped}. "
        final_message+="Failed: ${failed}."

    fi

    # ------------------------------------------------------------------
    # Complete the progress dialog.
    # ------------------------------------------------------------------

    update_display_list \
        "done" "" "" "" "$final_message" 100 || return 1

    logMe "Adobe progress dialog completed."

    return 0
}

####################################################################################################
#
# Signal Handling
#
####################################################################################################

TRAPINT()
{
    logMe "WARNING: Adobe removal interrupted by SIGINT."
    cleanup_and_exit 130
}

TRAPTERM()
{
    logMe "WARNING: Adobe removal interrupted by SIGTERM."
    cleanup_and_exit 143
}

TRAPHUP()
{
    logMe "WARNING: Adobe removal interrupted by SIGHUP."
    cleanup_and_exit 129
}

####################################################################################################
#
# Main Script
#
####################################################################################################

# Adobe removal safety controls
typeset -ga ADOBE_DISCOVERED_APPS=()
typeset -ga ADOBE_SELECTED_APPS=()
typeset -ga ADOBE_ELIGIBLE_APPS=()

typeset -g ADOBE_PROTECTED_YEAR=""
typeset -g ADOBE_UNINSTALLER_INVENTORY=""
typeset -g ADOBE_PRODUCT_CATALOG='[]'
typeset -g ADOBE_REMOVAL_FAILURES=0
typeset -g ADOBE_REMOVAL_SKIPPED=0
typeset -g ADOBE_LOCK_DIR="/var/run/RemoveAdobe.lock"
typeset -g ADOBE_LOCK_TOKEN=""
typeset -g ADOBE_LOCK_ACQUIRED="no"
# SwiftDialog progress tracking
typeset -g ADOBE_PROGRESS_PID=""
typeset -g ADOBE_PROGRESS_ACTIVE="no"
typeset -g ADOBE_PROGRESS_TOTAL=0
typeset -g ADOBE_PROGRESS_COMPLETED=0

autoload 'is-at-least'

check_for_sudo || cleanup_and_exit 1
create_log_directory || cleanup_and_exit 1
acquire_execution_lock || cleanup_and_exit 1
validate_script_parameters || cleanup_and_exit 1
check_support_files || cleanup_and_exit 1

# Determine the logged-in user's UID for interactive mode.
if [[ "$SCRIPT_METHOD" == "prompt" ]]; then
    check_logged_in_user || cleanup_and_exit 1
    USER_UID=$(/usr/bin/id -u "$LOGGED_IN_USER") || {
        logMe "ERROR: Unable to determine logged-in user UID."
        cleanup_and_exit 1
    }

fi

make_temp_files || cleanup_and_exit 1
validate_adobe_uninstaller || cleanup_and_exit 1
build_adobe_product_catalog || cleanup_and_exit 1
create_file_list || cleanup_and_exit 1

# Two options - Silent removal (no prompts)

if [[ "$SCRIPT_METHOD" == "silent" ]]; then

    file_list_no_prompt || cleanup_and_exit 1

else

    check_swift_dialog_install || cleanup_and_exit 1
    create_infobox_message

    # Interactive selection and confirmation must be
    # integrated with the new ADOBE_SELECTED_APPS array.
    # Display the application selection dialog.
    display_welcome_message
    dialog_exit=$?

    case "$dialog_exit" in
        0)
            ;;
        2)
            logMe "INFO: Adobe application selection cancelled."
            cleanup_and_exit 0
            ;;
        *)
            logMe "ERROR: Adobe application selection failed."
            cleanup_and_exit 1
            ;;
    esac

    # Validate the selected applications.
    if ! parse_adobe_selection "$temp"; then
        logMe "INFO: No valid Adobe application selection was received."
        cleanup_and_exit 1 
    fi

    # Require explicit confirmation.
    confirm_removal
    dialog_exit=$?

    case "$dialog_exit" in
        0)
            ;;
        2)
            logMe "INFO: Adobe removal was not confirmed."
            cleanup_and_exit 0
            ;;
        *)
            logMe "INFO: Adobe removal was not confirmed."
            cleanup_and_exit 1
            ;;
    esac

    # Only confirmed selections can reach the removal engine.
    logMe "Adobe removal selection and confirmation completed."

fi

# Execute validated removals.
execute_adobe_removal
removal_exit=$?

# Allow the user to review the completed progress dialog.
if [[ "$SCRIPT_METHOD" == "prompt" &&
      "$ADOBE_PROGRESS_ACTIVE" == "yes" &&
      -n "$ADOBE_PROGRESS_PID" ]]; then

    wait "$ADOBE_PROGRESS_PID" 2>/dev/null

    ADOBE_PROGRESS_ACTIVE="no"
    ADOBE_PROGRESS_PID=""

fi

cleanup_and_exit "$removal_exit"
