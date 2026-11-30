#!/bin/zsh
#
# ChangeFVKey
#
# by: Scott Kendall
#
# Written: 09/03/2025
# Last updated: 11/30/2026
#
# Script Purpose: Change users personal recovery key and escrow to server
#
# 1.0 - Initial
# 1.1 - Code cleanup
#       Added feature to read in defaults file
#       removed unnecessary variables.
#       Bumped min version of SD to 2.5.0
#       Fixed typos
# 2.0 - Updated SD Version requirements to 3.1.0
#       Added ability to set subtitle, color, and padding from defaults file
# 2.1 - Improved FileVault recovery key generation and escrow workflow
#       Added validation and error handling for fdesetup key regeneration
#       Added validation of Jamf inventory submission
#       Added explicit Jamf binary availability checks
#       Added FileVault Personal Recovery Key status validation
#       Improved logged-in user password validation and retry handling
#       Added XML escaping for credentials passed to fdesetup
#       Improved handling of SwiftDialog exit codes and returned password data
#       Added contextual help explaining password requirements and FileVault recovery keys
#       Improved success, failure, and logging messages
#       Improved credential handling and removal of sensitive command output from logs
#       Improved function return-code handling throughout the workflow
#       General code cleanup and reliability improvements

######################################################################################################
#
# Global "Common" variables
#
######################################################################################################
#set -x
SCRIPT_NAME="ChangeFVKey"
LOGGED_IN_USER=$( scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }' )

FREE_DISK_SPACE=$(($( /usr/sbin/diskutil info / | /usr/bin/grep "Free Space" | /usr/bin/awk '{print $6}' | /usr/bin/cut -c 2- ) / 1024 / 1024 / 1024 ))
MAC_RAM=$(($(sysctl -n hw.memsize) / 1024**3))" GB"
MAC_CPU=$(sysctl -n machdep.cpu.brand_string)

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

SD_WINDOW_TITLE="Change FileVault Key"
OVERLAY_ICON="SF=wrench.and.screwdriver.fill,color=blue"
SD_ICON="https://eshop.macsales.com/blog/wp-content/uploads/2019/03/SmallFileVaultIcon.png"

# Trigger installs for Images & icons

SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
DIALOG_INSTALL_POLICY="install_SwiftDialog"

##################################################
#
# Passed in variables
# 
#################################################

DISPLAY_USER="${3:-$LOGGED_IN_USER}"
SD_FIRST_NAME="${(C)DISPLAY_USER%%.*}"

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
        mkdir -p "$LOG_DIR" || { print -u2 "ERROR: Unable to create log directory: ${LOG_DIR}"; return 1; }
    fi
    chmod 755 "$LOG_DIR" || { print -u2 "ERROR: Unable to set permissions on: ${LOG_DIR}"; return 1; }
    # If the log file does not exist - create it and set the permissions
    if [[ ! -f "$LOG_FILE" ]]; then
        touch "$LOG_FILE" || { print -u2 "ERROR: Unable to create log file: ${LOG_FILE}"; return 1;}
    fi

    chmod 640 "$LOG_FILE" || { print -u2 "ERROR: Unable to secure log file: ${LOG_FILE}"; return 1;}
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

    userPass=""

    exit "$exit_code"
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM

function welcomemsg()
{
    local HELP_MESSAGE
    local returnval
    local returnCode
    local -a MainDialogBody
    # PURPOSE: Display a custom message to the user with option button selections
    # RETURNS: value of which button was pressed
    # PARAMETERS: $1 = Message to display
    #             $2 = keyword "password" if you want to challenge the user for their password
    #                  keyword "change" to allow the user to change their existing password
    #             $3 - Overlay icon to show
    # EXPECTED: None
    HELP_MESSAGE="### Why am I being asked for my password?<br><br>Your login password is required by macOS to authorize the creation of a new FileVault Personal Recovery Key.<br><br>"
    HELP_MESSAGE+="Your password is used only to verify your identity and authorize the FileVault operation. It is not stored or sent to the Jamf server.<br><br>"
    HELP_MESSAGE+="### What is a FileVault Recovery Key?<br><br>"
    HELP_MESSAGE+="A FileVault Personal Recovery Key is a unique key that can be used to regain access to your Mac if you forget your login password.<br><br>"
    HELP_MESSAGE+="After the new recovery key is created, this utility will update your Mac's inventory so the recovery key can be securely escrowed to Jamf."

	MainDialogBody=(
        --message "${SD_DIALOG_GREETING}, ${SD_FIRST_NAME}. $1"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1, offset=${BANNER_TEXT_PADDING}, color=${BANNER_TEXT_COLOR:l}"
        --ontop
        --icon "${SD_ICON}"
        --overlayicon "${3}"
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --infobox "${SD_INFO_BOX_MSG}"
        --helpmessage "$HELP_MESSAGE"
        --moveable
        --height 480
        --width 820
        --ignorednd
        --quitkey 0
        --button2text "Cancel"
    )

    # Add items to the array depending on what info was passed

    [[ "$2" == "password" ]] && MainDialogBody+=(--textfield "Enter Password",secure,required)
    [[ "$2" == "change" ]] && MainDialogBody+=(--button1text "Change" --textfield "Enter Password",secure,required) || MainDialogBody+=(--button1text "OK")

	returnval=$("${SW_DIALOG}" "${MainDialogBody[@]}" 2>/dev/null)
    returnCode=$?

    case "$returnCode" in
        0)
            ;;
        2|10)
            logMe "INFO: User exited without making changes."
            cleanup_and_exit 0
            ;;
        *)
            logMe "ERROR: SwiftDialog exited unexpectedly with code ${returnCode}."
            cleanup_and_exit 1
            ;;
    esac

    # retrieve the password

    if [[ "$returnval" == "Enter Password : "* ]]; then
        userPass="${returnval#Enter Password : }"
    else
        logMe "ERROR: SwiftDialog did not return the expected password field."
        userPass=""
        return 1
    fi
}

function checkFVStatus ()
{
    # PURPOSE: Check whether a personal FileVault recovery key currently exists
    # RETURNS: true if a personal recovery key exists, otherwise false
    # PARAMETERS: None
    # EXPECTED: None
    /usr/bin/fdesetup haspersonalrecoverykey
}     

function regen_and_escrow()
{
    # PURPOSE: Generate a new FileVault Personal Recovery Key
    # RETURNS: 0 when fdesetup succeeds; otherwise the fdesetup exit code
    # PARAMETERS: None
    # EXPECTED: LOGGED_IN_USER and userPass contain valid credentials

    local escaped_user
    local escaped_password
    local fde_setup_output
    local fde_setup_exit_code

    escaped_user=$(escape_xml_string "$LOGGED_IN_USER")
    escaped_password=$(escape_xml_string "$userPass")

    logMe "Generating a new FileVault Personal Recovery Key."

    fde_setup_output=$(/usr/bin/fdesetup changerecovery -verbose -personal -inputplist 2>&1 << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Username</key>
    <string>${escaped_user}</string>
    <key>Password</key>
    <string>${escaped_password}</string>
</dict>
</plist>
EOF
    )
    fde_setup_exit_code=$?

    escaped_password=""
    escaped_user=""
    fde_setup_output=""

    if (( fde_setup_exit_code != 0 )); then
        logMe "ERROR: Unable to generate a new FileVault Personal Recovery Key. Exit code: ${fde_setup_exit_code}"
        return "$fde_setup_exit_code"
    fi

    logMe "FileVault Personal Recovery Key successfully regenerated."
    return 0
}

function show_end_prompt()
{
    "${SW_DIALOG}" --message "Your new FileVault recovery key was generated successfully,<br>and your Mac submitted an inventory update to the Jamf server." \
        --icon "${SD_ICON}" \
        --width 550 \
        --height 200 \
        --mini \
        --bannertitle "FileVault Key"
}

function escape_xml_string()
{
    local value="$1"

    value="${value//&/&amp;}"
    value="${value//</&lt;}"
    value="${value//>/&gt;}"

    print -r -- "$value"
}
####################################################################################################
#
# Main Script
#
####################################################################################################

declare isFVEnabled
declare userPass

autoload 'is-at-least'

check_for_sudo || cleanup_and_exit 1
create_log_directory || cleanup_and_exit 1

if [[ -z "$LOGGED_IN_USER" || "$LOGGED_IN_USER" == "root" ]]; then
    logMe "ERROR: No valid logged-in user was detected."
    cleanup_and_exit 1
fi

check_swift_dialog_install || cleanup_and_exit 1
check_support_files || cleanup_and_exit 1

create_infobox_message

isFVEnabled=$(checkFVStatus)
case "$isFVEnabled" in

    false)
        logMe "WARNING: No FileVault key found, prompting user to create key"
        message="This Mac does not appear to have a FileVault Personal Recovery Key. A recovery key can be used to help restore access to your Mac if you forget your login password.<br><br>Please enter your login password to create a new recovery key."
        welcomemsg "$message" "password" "warning" || cleanup_and_exit 1
        ;;
    true)
        logMe "INFO: Existing FileVault Key found, allow user to force change"
        message="This Mac already has a FileVault Personal Recovery Key. You can generate a new recovery key and submit an inventory update to the Jamf server.<br><br>To continue, enter your login password below."
        welcomemsg "$message" "change" "${OVERLAY_ICON}" || cleanup_and_exit 1
        ;;
    *)
        logMe "ERROR: Unexpected response from fdesetup: ${isFVEnabled}"
        cleanup_and_exit 1
        ;;
esac
while true; do

    if /usr/bin/dscl /Local/Default -authonly "${LOGGED_IN_USER}" "${userPass}" &>/dev/null; then
        logMe "Password verified."
        if ! regen_and_escrow; then
            userPass=""
            logMe "ERROR: Unable to regenerate the FileVault personal recovery key."
            cleanup_and_exit 1
        fi

        userPass=""

        if [[ ! -x /usr/local/bin/jamf ]]; then
            logMe "ERROR: Jamf binary not found. Unable to submit the inventory update."
            cleanup_and_exit 1
        fi

        logMe "Submitting a Jamf inventory update."

        if ! /usr/local/bin/jamf recon; then
            logMe "ERROR: Jamf inventory update failed after regenerating the FileVault recovery key."
            cleanup_and_exit 1
        fi

        logMe "FileVault recovery key regenerated and Jamf inventory update completed."
        show_end_prompt
        break
    fi

    userPass=""

    logMe "WARNING: Password verification failed for ${LOGGED_IN_USER}."
    welcomemsg "Password verification failed for ${LOGGED_IN_USER}. Please try again." "password" "warning" || cleanup_and_exit 1

done

cleanup_and_exit 0