#!/bin/zsh
#
# RemovePrinters
#
# by: Scott Kendall
#
# Written: 03/18/2026
# Last updated: 04/01/2026  
#
# Script Purpose: Remove currently installed printers
#
# 1.0 - Initial
# 2.0 - Updated SD Version requirements to 3.1.0
#       Added ability to set subtitle, color, and padding from defaults file
# 3.0 - Redesigned printer selection and removal workflow
#       Added SwiftDialog printer status display and confirmation before removal
#       Added printer queue validation before executing lpadmin removal
#       Added secure temporary JSON and command file handling with automatic cleanup
#       Improved SwiftDialog installation/version validation and support-file handling
#       Added JSON-safe list item and dropdown generation
#       Improved CUPS printer status detection and error handling

######################################################################################################
#
# Global "Common" variables
#
######################################################################################################
#set -x 
SCRIPT_NAME="RemovePrinters"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
LOGGED_IN_USER=$( scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }' )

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

SD_WINDOW_TITLE="Remove Printers"
SD_ICON_FILE="/System/Library/CoreServices/AddPrinter.app"
SD_OVERLAY_ICON="SF=trash.fill,color=black"

SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
DIALOG_INSTALL_POLICY="install_SwiftDialog"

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
    return 0
}

function make_temp_files ()
{
    JSON_DIALOG_BLOB=$(/usr/bin/mktemp "/var/tmp/${SCRIPT_NAME}_json.XXXXX") || {
        logMe "ERROR: Unable to create SwiftDialog JSON file."
        return 1
    }

    DIALOG_COMMAND_FILE=$(/usr/bin/mktemp "/var/tmp/${SCRIPT_NAME}_cmd.XXXXX") || {
        logMe "ERROR: Unable to create SwiftDialog command file."
        /bin/rm -f -- "$JSON_DIALOG_BLOB" 
        JSON_DIALOG_BLOB=""
        return 1
    }

    if ! /bin/chmod 644 "$JSON_DIALOG_BLOB" "$DIALOG_COMMAND_FILE"; then
        logMe "ERROR: Unable to secure temporary SwiftDialog files."
        /bin/rm -f -- "$JSON_DIALOG_BLOB" "$DIALOG_COMMAND_FILE"

        JSON_DIALOG_BLOB=""
        DIALOG_COMMAND_FILE=""
        return 1
    fi

    return 0
}

function cleanup_and_exit ()
{
    local exit_code="${1:-0}"

    trap - INT TERM

    [[ -n "${JSON_DIALOG_BLOB:-}" ]] && /bin/rm -f -- "$JSON_DIALOG_BLOB"
    [[ -n "${DIALOG_COMMAND_FILE:-}" ]] && /bin/rm -f -- "$DIALOG_COMMAND_FILE"
    [[ -n "${DIALOG_COMMAND_FILE:-}" ]] && /bin/rm -rf -- "${DIALOG_COMMAND_FILE}.lock"

    exit "$exit_code"
}

function construct_dialog_header_settings ()
{
    # Construct the basic Swift Dialog screen info that is used on all messages
    #
    # RETURN: None
	# VARIABLES expected: All of the Widow variables should be set
	# PARMS Passed: $1 is message to be displayed on the window

	echo '{
        "icon" : "'${SD_ICON_FILE}'",
        "message" : "'$1'",
        "bannerimage" : "'${SD_BANNER_IMAGE}'",
        "overlayicon" : "'${SD_OVERLAY_ICON}'",
        "ontop" : "true",
        "bannertitle" : "'${SD_WINDOW_TITLE}'",
        "subtitle" : "'${BANNER_SUBTITLE}'",
        "titlefont" : "shadow=1, offset='${BANNER_TEXT_PADDING}', color='${BANNER_TEXT_COLOR:l}'",
        "helpmessage" : "Please choose the printer you wish to remove from the dropdown menu.<br>For assistance, please contact the TSD.",
        "button1text" : "OK",
        "button2text" : "Cancel",
        "moveable" : "true",
        "height" : "480",
        "width" : "900",
        "json" : "true", 
        "ignorednd" : "true",
        "quitkey" : "0",'
}

function create_listitem_list ()
{
    # PURPOSE: Create the display list for the dialog box
    # RETURN: None
    # EXPECTED: JSON_DIALOG_BLOB should be defined
    # PARMS: $1 - message to be displayed on the window
    #        $2 - type of data to parse XML or JSON
    #        #3 - key to parse for list items
    #        $4 - string to parse for list items
    # EXPECTED: None
    local message="$1"
    local printerlist=""
    local item=""
    local icon_path=""
    local lpstat1=""
    local lpstat2=""
    local printer_status=""

    construct_dialog_header_settings "$message" > "${JSON_DIALOG_BLOB}"
    create_listitem_message_body "" "" "" "" "" "first"

    for item in "${app_list[@]}"; do
        [[ -z "$item" ]] && continue
        icon_path=$(get_printer_icon "${item}") #Get the printer icon from the PPD file
        if printer_status=$(/usr/bin/lpstat -p "$item" 2>/dev/null); then

            if print -r -- "$printer_status" | /usr/bin/grep -Fq " disabled "; then
                lpstat1="error"
                lpstat2="Paused"
            else
                lpstat1="success"
                lpstat2="Enabled"
            fi

        else
            lpstat1="error"
            lpstat2="Unknown"
        fi
        create_listitem_message_body "$item" "" "$icon_path" "$lpstat2" "$lpstat1" ""
        printerlist+='"'$item'",'
    done

    print -r -- "]," >> "${JSON_DIALOG_BLOB}"
    create_dropdown_message_body "Select Printer to Remove:" "${printerlist%,}" "first"
    print -r -- "]}" >> "${JSON_DIALOG_BLOB}"
}

function create_listitem_message_body ()
{
    # PURPOSE: Construct the List item body of the dialog box
    # "listitem" : [
    #			{"title" : "macOS Version:", "icon" : "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/FinderIcon.icns", "status" : "${macOS_version_icon}", "statustext" : "$sw_vers"},
    # RETURN: None
    # EXPECTED: message
    # PARMS: $1 - title 
    #        $2 - icon
    #        $3 - status text (for display)
    #        $4 - status
    #        $5 - first or last - construct appropriate listitem heders / footers

    declare line && line=""

    [[ "$6:l" == "first" ]] && line+='"listitem" : ['
    [[ ! -z $1 ]] && [[ ! -z $2 ]] && line+='{"title" : "'$1'", "subtitle" : "'$2'", "icon" : "'$3'", "status" : "'$5'", "statustext" : "'$4'"},'
    [[ ! -z $1 ]] && [[ -z $2 ]] && line+='{"title" : "'$1'", "icon" : "'$3'", "status" : "'$5'", "statustext" : "'$4'"},'
    [[ "$6:l" == "last" ]] && line+=']}'
    print -r -- $line >> ${JSON_DIALOG_BLOB}
}

function create_dropdown_message_body ()
{
    # PURPOSE: Construct the List item body of the dialog box
    # "listitem" : [
    #			{"title" : "macOS Version:", "icon" : "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/FinderIcon.icns", "status" : "${macOS_version_icon}", "statustext" : "$sw_vers"},

    # RETURN: None
    # EXPECTED: message
    # PARMS: $1 - title (Display)
    #        $2 - values (comma separated list)
    #        $3 - first or last - construct appropriate listitem heders / footers

    declare line && line=""

    [[ "$3:l" == "first" ]] && line+=' "selectitems" : ['
    [[ ! -z $1 ]] && line+='{"title" : "'$1'", "values" : ['$2']},'
    [[ "$3:l" == "last" ]] && line+=']'
    print -r -- $line >> ${JSON_DIALOG_BLOB}
}

####################################################################################################
#
# Script Specific Functions
#
####################################################################################################

function read_in_printers ()
{
    # PURPOSE: Read in the currently installed printers and create an array of them
    # RETURN: None
    # EXPECTED: None
    # PARMS: None

    app_list=()
    while IFS= read -r line; do
        app_list+=("$line")
    done < <(lpstat -p | awk '{print $2}')
}

function get_printer_icon ()
{
    local printer_name="$1"
    local ppd_file="/private/etc/cups/ppd/${printer_name}.ppd"
    local icon_path=""

    if [[ -r "$ppd_file" ]]; then
        icon_path=$(/usr/bin/awk -F'"' '/^\*APPrinterIconPath:/ { print $2; exit }' "$ppd_file")
    fi

    [[ -n "$icon_path" && -e "$icon_path" ]] || icon_path="/System/Library/CoreServices/AddPrinter.app"
    print -r -- "$icon_path"
}

function choose_printers ()
{
    # PURPOSE: Display the printer selection dialog and return the selected printer
    # RETURN: Selected printer name on stdout, 1 if canceled/invalid
    # EXPECTED: None
    # PARMS: None

    local selectedPrinter=""
    local dialogExitCode=0

    create_listitem_list "${SD_DIALOG_GREETING}, ${SD_FIRST_NAME}. Please choose the printer you wish to remove from the dropdown menu."

    DIALOG_RESULTS=$("$SW_DIALOG" --jsonfile "${JSON_DIALOG_BLOB}" --commandfile "${DIALOG_COMMAND_FILE}")
    dialogExitCode=$?

    (( dialogExitCode != 0 )) && return 1
    selectedPrinter=$(print -r -- "$DIALOG_RESULTS" | /usr/bin/plutil -extract "SelectedOption" raw - 2>/dev/null)
    [[ -z "$selectedPrinter" ]] && return 1

    print -r -- "$selectedPrinter"
}

function printer_exists ()
{
    local printer_name="$1"

    /usr/bin/lpstat -p "$printer_name" >/dev/null 2>&1
}

function confirm_printer_removal ()
{
    # PURPOSE: Display a confirmation dialog to the user to confirm printer removal
    # RETURN: None
    # EXPECTED: None
    # PARMS: $1 - Printer name
    local printer_name="$1"
    local icon_path=""
    local -a MainDialogBody
    
    icon_path=$(get_printer_icon "${printer_name}") #Get the printer icon from the PPD file
	MainDialogBody=(
        --message "Please confirm that you want to remove the printer '$printer_name'."
        --ontop
        --icon "${icon_path}"
        --overlayicon warning
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --titlefont "shadow=1, offset=${BANNER_TEXT_PADDING}, color=${BANNER_TEXT_COLOR:l}"
        --button1text "Confirm"
        --button2text "Cancel"
    )

    if "$SW_DIALOG" "${MainDialogBody[@]}" >/dev/null 2>&1; then
        return 0
    fi

    return 1
}

####################################################################################################
#
# Main Script
#
####################################################################################################
typeset -a app_list
typeset selectedPrinter=""
typeset selectionExitCode=0
typeset JSON_DIALOG_BLOB=""
typeset DIALOG_COMMAND_FILE=""

autoload 'is-at-least'

check_for_sudo || cleanup_and_exit 1
create_log_directory || cleanup_and_exit 1
check_logged_in_user
check_swift_dialog_install || cleanup_and_exit 1
check_support_files || cleanup_and_exit 1
make_temp_files || cleanup_and_exit 1
read_in_printers

if (( ${#app_list[@]} == 0 )); then
    logMe "INFO: No installed printers were found."
    cleanup_and_exit 0
fi

selectedPrinter=$(choose_printers)
selectionExitCode=$?

if (( selectionExitCode != 0 )) || [[ -z "$selectedPrinter" ]]; then
    logMe "No printer selected. The user canceled or SwiftDialog returned an invalid response."
    cleanup_and_exit 0
fi

if confirm_printer_removal "$selectedPrinter"; then

    logMe "User confirmed printer removal for '$selectedPrinter'"

    if ! printer_exists "$selectedPrinter"; then
        logMe "ERROR: Printer '$selectedPrinter' is no longer installed or is not a valid printer queue."
        cleanup_and_exit 1
    fi

    logMe "Removing printer '$selectedPrinter'"

    if /usr/sbin/lpadmin -x "$selectedPrinter"; then
        logMe "Successfully removed printer '$selectedPrinter'"
    else
        logMe "ERROR: Failed to remove printer '$selectedPrinter'"
        cleanup_and_exit 1
    fi

else
    logMe "User canceled printer removal...exiting"
fi
cleanup_and_exit 0
