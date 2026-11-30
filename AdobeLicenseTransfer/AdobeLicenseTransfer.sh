#!/bin/zsh
#
# by: Scott Kendall
#
# Written: 04/16/2025
# Last updated: 11/30/2026

# Script for store users to request an Adobe license transfer 
#
# 1.0 - Initial code
# 1.1 - more concise model name ("2023 Macbook Pro") vs ("MacBook Pro (14-inch, Nov 2023)")
# 1.2 - Remove the MAC_HADWARE_CLASS item as it was misspelled and not used anymore...
# 1.3 - Code cleanup / Added feature to read in defaults file / removed unnecessary variables.
# 1.4 - Fixed window layout for Tahoe & SD v3.0
# 1.5 - Changed JAMF 'policy -trigger' to JAMF 'policy -event'
# 2.0 - Updated SD Version requirements to 3.1.0
#       Added ability to set subtitle, color, and padding from defaults file
# 2.1 - Added SwiftDialog version and support-file validation
#       Added form input and returned-data validation
#       Improved cancel, error, and exit-code handling
#       Improved clipboard handling and logging
#       Refactored dialog construction and general script reliability
#
######################################################################################################
#
# Global "Common" variables
#
######################################################################################################

SCRIPT_NAME="AdobeLicenseTransfer"
LOGGED_IN_USER=$( scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }' )

[[ "$(/usr/bin/uname -p)" == 'i386' ]] && HWtype="SPHardwareDataType.0.cpu_type" || HWtype="SPHardwareDataType.0.chip_type"

SYSTEM_PROFILER_BLOB=$( /usr/sbin/system_profiler -json 'SPHardwareDataType')
MAC_CPU=$( echo $SYSTEM_PROFILER_BLOB | /usr/bin/plutil -extract "${HWtype}" 'raw' -)
MAC_RAM=$( echo $SYSTEM_PROFILER_BLOB | /usr/bin/plutil -extract 'SPHardwareDataType.0.physical_memory' 'raw' -)
FREE_DISK_SPACE=$(($( /usr/sbin/diskutil info / | /usr/bin/grep "Free Space" | /usr/bin/awk '{print $6}' | /usr/bin/cut -c 2- ) / 1024 / 1024 / 1024 ))

ICON_FILES="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

# Swift Dialog version requirements

SW_DIALOG="/usr/local/bin/dialog"
MIN_SD_REQUIRED_VERSION="3.1.0"

SD_DIALOG_GREETING=$((){print Good ${argv[2+($1>11)+($1>18)]}} ${(%):-%D{%H}} morning afternoon evening)

###################################################
#
# App Specific variables (Feel free to change these)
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

# Title Header
SD_WINDOW_TITLE="Adobe License Transfer"
SD_INFO_BOX_MSG=""
OVERLAY_ICON="/Applications/Utilities/Adobe Creative Cloud/ACC/Creative Cloud.app"
SD_ICON=$ICON_FILES"ToolbarCustomizeIcon.icns"

# Trigger installs for Images & icons

SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
DIALOG_INSTALL_POLICY="install_SwiftDialog"

TSD_URL="https://gianteagle.service-now.com/ge?id=sc_cat_item&sys_id=227586311b9790503b637518dc4bcb3d"

##################################################
#
# Passed in variables
# 
#################################################

JAMF_LOGGED_IN_USER=${3:-"$LOGGED_IN_USER"}    # Passed in by JAMF automatically
SD_FIRST_NAME="${(C)JAMF_LOGGED_IN_USER%%.*}"   

####################################################################################################
#
# Functions
#
####################################################################################################

function admin_user ()
{
    (( UID == 0 ))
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

    trap - INT TERM

    [[ -n "${JSON_DIALOG_BLOB:-}" ]] && /bin/rm -f -- "$JSON_DIALOG_BLOB"
    [[ -n "${DIALOG_COMMAND_FILE:-}" ]] && /bin/rm -f -- "$DIALOG_COMMAND_FILE"

    exit "$exit_code"
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM

function display_welcome_message ()
{
    local -a MainDialogBody
    local buttonpress
    MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --icon "${SD_ICON}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1, offset=${BANNER_TEXT_PADDING}, color=${BANNER_TEXT_COLOR:l}"
        --message "${SD_DIALOG_GREETING} ${SD_FIRST_NAME}, Please fill out this form to have your Adobe license transferred from one store to another."
        --messagefont name=Arial,size=17
        --vieworder "dropdown,textfield"
        --textfield "Previous Store # to transfer from",required,prompt="4 Digit Store Code",name="OldStoreID",regex="^[0-9]{4}$",regexerror="Old Store Code must be a four digit number"
        --textfield "Previous Store Artist Name",required,prompt="First.Last name",name="OldStoreUser"
        --textfield "New Store # to transfer to",required,prompt="4 Digit Store Code",name="NewStoreID",regex="^[0-9]{4}$",regexerror="New Store Code must be a four digit number"
        --textfield "New Store Artist Name",required,prompt="First.Last Name",name="NewStoreUser",value="$LOGGED_IN_USER"
        --button1text "Continue"
        --button2text "Quit"
        --infobox "${SD_INFO_BOX_MSG}"
        --overlayicon "${OVERLAY_ICON}"
        --ontop
        --height 480
        --json
        --moveable
        )

    "$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null

    buttonpress=$?
    case "$buttonpress" in
        0)
            return 0
            ;;
        2)
            logMe "User cancelled the Adobe license transfer request."
            cleanup_and_exit 0
            ;;
        *)
            logMe "ERROR: SwiftDialog exited unexpectedly with code ${buttonpress}."
            cleanup_and_exit "$buttonpress"
            ;;
    esac

}

function TSD_Ticket_message ()
{
    local -a MainDialogBody
    local buttonpress
    local ticket_message=$1
     MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --icon "${SD_ICON}"
        --overlayicon "${OVERLAY_ICON}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1, offset=${BANNER_TEXT_PADDING}, color=${BANNER_TEXT_COLOR:l}"
        --message "The following message has been created and put onto the clipboard:<br><br>**"$ticket_message"**<br><br>Click on the 'Create Ticket' button to put in the ticket to the TSD and make sure to paste (Option-V or Edit > Paste) this message into the _Description_ field"
        --button1text "Create Ticket"
        --button1action "$TSD_URL"
        --button2text "Cancel"
        --infobox "$SD_INFO_BOX_MSG"
        --ontop
        --height 480
        --moveable
     )
	
        "$SW_DIALOG" "${MainDialogBody[@]}" >/dev/null 2>&1
        buttonpress=$?
        case "$buttonpress" in
        0)
            return 0
            ;;
        2)
            logMe "User cancelled the TSD Ticket Creation."
            cleanup_and_exit 0
            ;;
        *)
            logMe "ERROR: SwiftDialog exited unexpectedly with code ${buttonpress}."
            cleanup_and_exit "$buttonpress"
            ;;
    esac
    

}

####################################################################################################
#
# Main Script
#
####################################################################################################

declare message
autoload 'is-at-least'

if ! admin_user; then
    print -u2 -r -- "ERROR: ${SCRIPT_NAME} must be run as root."
    exit 1
fi

create_log_directory || exit 1
check_swift_dialog_install || {
    logMe "ERROR: Unable to verify SwiftDialog."
    cleanup_and_exit 1
}

check_support_files
create_infobox_message
display_welcome_message

if [[ -z "$message" ]]; then
    logMe "ERROR: SwiftDialog returned no form data."
    cleanup_and_exit 1
fi

if ! oldstore=$(print -r -- "$message" |
    /usr/bin/plutil -extract "OldStoreID" raw - 2>/dev/null); then
    logMe "ERROR: Unable to retrieve the previous store number."
    cleanup_and_exit 1
fi

if ! newstore=$(print -r -- "$message" |
    /usr/bin/plutil -extract "NewStoreID" raw - 2>/dev/null); then
    logMe "ERROR: Unable to retrieve the new store number."
    cleanup_and_exit 1
fi

if ! OldStoreUser=$(print -r -- "$message" |
    /usr/bin/plutil -extract "OldStoreUser" raw - 2>/dev/null); then
    logMe "ERROR: Unable to retrieve the previous store artist name."
    cleanup_and_exit 1
fi

if ! NewStoreUser=$(print -r -- "$message" |
    /usr/bin/plutil -extract "NewStoreUser" raw - 2>/dev/null); then
    logMe "ERROR: Unable to retrieve the new store artist name."
    cleanup_and_exit 1
fi

if [[ ! "$oldstore" =~ '^[0-9]{4}$' ]]; then
    logMe "ERROR: Invalid previous store number returned: ${oldstore}"
    cleanup_and_exit 1
fi

if [[ ! "$newstore" =~ '^[0-9]{4}$' ]]; then
    logMe "ERROR: Invalid new store number returned: ${newstore}"
    cleanup_and_exit 1
fi

if [[ -z "$OldStoreUser" || -z "$NewStoreUser" ]]; then
    logMe "ERROR: One or more artist names were returned empty."
    cleanup_and_exit 1
fi

TicketMessage="Please transfer the Adobe License from ${OldStoreUser} (Store #${oldstore}) to ${NewStoreUser} (Store #${newstore})"

if ! print -r -- "$TicketMessage" | /usr/bin/pbcopy; then
    logMe "ERROR: Unable to copy the Adobe license transfer message to the clipboard."
    cleanup_and_exit 1
fi

logMe "Adobe license transfer request copied to the clipboard."
TSD_Ticket_message "$TicketMessage"
logMe "${SCRIPT_NAME} completed successfully."
cleanup_and_exit 0



