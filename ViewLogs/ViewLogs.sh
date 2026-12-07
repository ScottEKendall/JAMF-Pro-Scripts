#!/bin/zsh

#
# ViewLogs
#
# Created by: Scott Kendall
#
# Created on: 01/29/25
# Last updated: 12/07/2026
# 
# 1.0 - Initial Commit
# 1.1 - Remove the MAC_HADWARE_CLASS item as it was misspelled and not used anymore...
# 1.2 - Made the variable EMAIL_APP to choose while mail app you want to use and automatically pasted the log contents into the body
# 1.3 - Code cleanup
#       Added feature to read in defaults file
#       removed unnecessary variables.
#       Fixed typos
# 1.4 - Had to increase window height for Tahoe & SD v3.0
# 1.5 - Changed JAMF 'policy -trigger' to 'JAMF policy -event'
#       Optimized "Common" section for better performance
#       Fixed variable names in the defaults file section
# 2.0 - Updated SD Version requirements to 3.1.0
#       Added ability to set subtitle, color, and padding from defaults file
# 3.0   Added Microsoft Outlook for Mac email integration using AppleScript.
#       Added user-selectable Inline HTML and File Attachment email options.
#       Added formatted HTML diagnostic reports with computer information.
#       Added HTML escaping to preserve log contents and special characters.
#       Added support for attaching selected log entries as .log files.
#       Added email size validation and attachment staging safeguards.
#       Improved SwiftDialog navigation, cancellation, and Escape handling.
#       Enhanced log validation, import handling, and temporary-file cleanup.
#       Improved error handling and diagnostic logging throughout.
#       Email messages open for review and are never sent automatically.
#
# Expected Parameters
#
# Parm #4 - Full Path of Log to view
# Parm #5 - Window Title
# Parm #6 - Length of log to display or email (in bytes)
######################################################################################################
#
# Global "Common" variables
#
######################################################################################################
#set -x
SCRIPT_NAME="ViewLogs"
LOGGED_IN_USER=$( scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }' )
USER_DIR=$( dscl . -read /Users/${LOGGED_IN_USER} NFSHomeDirectory | awk '{ print $2 }' )
USER_UID=$(id -u "${LOGGED_IN_USER}")

FREE_DISK_SPACE=$(($( /usr/sbin/diskutil info / | /usr/bin/grep "Free Space" | /usr/bin/awk '{print $6}' | /usr/bin/cut -c 2- ) / 1024 / 1024 / 1024 ))
MACOS_NAME=$(sw_vers -productName)
MACOS_VERSION=$(sw_vers -productVersion)
MAC_RAM=$(($(sysctl -n hw.memsize) / 1024**3))" GB"
MAC_CPU=$(sysctl -n machdep.cpu.brand_string)

ICON_FILES="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

# Swift Dialog version requirements

SW_DIALOG="/usr/local/bin/dialog"
MIN_SD_REQUIRED_VERSION="3.1.0"

SD_DIALOG_GREETING=$((){print Good ${argv[2+($1>11)+($1>18)]}} ${(%):-%D{%H}} morning afternoon evening)

# Make some temp files

TMP_FILE_STORAGE=$(
    /usr/bin/mktemp "/var/tmp/${SCRIPT_NAME}.XXXXX"
) || {
    print -u2 -r -- "ERROR: Unable to create temporary log storage."
    exit 1
}

if ! /bin/chmod 600 "$TMP_FILE_STORAGE"; then
    print -u2 -r -- "ERROR: Unable to secure temporary log storage."
    /bin/rm -f -- "$TMP_FILE_STORAGE"
    exit 1
fi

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

SD_ICON="${ICON_FILES}AllMyFiles.icns"
MAIL_ICON="${ICON_FILES}InternetLocation.icns"

##################################################
#
# Passed in variables
# 
#################################################

JAMF_LOGGED_IN_USER=${3:-"$LOGGED_IN_USER"}    # Passed in by JAMF automatically
SD_FIRST_NAME="${(C)JAMF_LOGGED_IN_USER%%.*}" 

LOG_TO_VIEW=${4:-"/var/log/system.log"}
LOG_WINDOW_TITLE=${5:-"System Log"}
LOG_LENGTH=${6:-100}

SD_WINDOW_TITLE="View ${LOG_WINDOW_TITLE}"

# Use the bundle identifier of your email app. you can find it by this command "osascript -e 'id of app "<appname>"' "
EMAIL_APP='com.microsoft.outlook'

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

    if [[ -n "${TMP_FILE_STORAGE:-}" ]]; then
        /bin/rm -f -- "$TMP_FILE_STORAGE"
    fi

    exit "$exit_code"
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM

function runAsUser () 
{  
    launchctl asuser "$USER_UID" sudo -iu "$LOGGED_IN_USER" open "$@"
}
####################################################################################################
#
# App Specific Functions
#
####################################################################################################

function validate_log_file ()
{
    # PURPOSE:
    # Validate the requested log file and number of lines.
    #
    # EXPECTED:
    # LOG_TO_VIEW
    # LOG_LENGTH
    #
    # RETURN:
    # 0 = Validation successful
    # 1 = Validation failed

    local resolved_path=""
    local max_log_lines=10000

    logMe "Validating requested log file..."

    # Ensure a log file path was provided
    if [[ -z "$LOG_TO_VIEW" ]]; then
        logMe "ERROR: No log file path was specified."
        return 1
    fi

    # Require an absolute path
    if [[ "$LOG_TO_VIEW" != /* ]]; then
        logMe "ERROR: Log file path must be absolute: ${LOG_TO_VIEW}"
        return 1
    fi

    # Confirm the file exists
    if [[ ! -e "$LOG_TO_VIEW" ]]; then
        logMe "ERROR: Log file does not exist: ${LOG_TO_VIEW}"
        return 1
    fi

    # Reject directories and non-regular files
    if [[ ! -f "$LOG_TO_VIEW" ]]; then
        logMe "ERROR: Path is not a regular file: ${LOG_TO_VIEW}"
        return 1
    fi

    # Reject symbolic links
    if [[ -L "$LOG_TO_VIEW" ]]; then
        logMe "ERROR: Symbolic links are not permitted: ${LOG_TO_VIEW}"
        return 1
    fi

    # Confirm the file is readable
    if [[ ! -r "$LOG_TO_VIEW" ]]; then
        logMe "ERROR: Log file is not readable: ${LOG_TO_VIEW}"
        return 1
    fi

    # Validate requested line count
    if [[ ! "$LOG_LENGTH" =~ ^[0-9]+$ ]]; then
        logMe "ERROR: Invalid log length: ${LOG_LENGTH}"
        return 1
    fi

    # Normalize leading zeros before numeric comparison
    LOG_LENGTH="${LOG_LENGTH#"${LOG_LENGTH%%[!0]*}"}"

    # An all-zero value becomes empty
    if [[ -z "$LOG_LENGTH" ]]; then
        logMe "ERROR: Log length must be greater than zero."
        return 1
    fi

    # Limit the maximum number of lines
    if (( ${#LOG_LENGTH} > ${#max_log_lines} )) ||
       { (( ${#LOG_LENGTH} == ${#max_log_lines} )) &&
         [[ "$LOG_LENGTH" > "$max_log_lines" ]]; }; then
        logMe "WARNING: Requested log length exceeds ${max_log_lines} lines."
        LOG_LENGTH="$max_log_lines"
    fi

    logMe "Log file validated: ${LOG_TO_VIEW}"
    logMe "Requested log lines: ${LOG_LENGTH}"

    return 0
}

function import_log_contents ()
{
    # PURPOSE:
    # Import the requested number of lines from the selected log
    # into a secure temporary file for SwiftDialog.
    #
    # EXPECTED:
    # LOG_TO_VIEW
    # LOG_LENGTH
    # TMP_FILE_STORAGE
    #
    # RETURN:
    # 0 = Log imported successfully
    # 1 = Import failed

    local tail_exit_code=0
    local imported_lines=0
    local imported_bytes=0

    logMe "Importing log contents..."

    # Validate the log file and requested line count
    if ! validate_log_file; then
        logMe "ERROR: Log file validation failed."
        return 1
    fi

    # Ensure temporary storage was initialized
    if [[ -z "$TMP_FILE_STORAGE" ]]; then
        logMe "ERROR: Temporary log storage was not initialized."
        return 1
    fi

    # Require an existing regular temporary file
    if [[ ! -f "$TMP_FILE_STORAGE" || -L "$TMP_FILE_STORAGE" ]]; then
        logMe "ERROR: Temporary log storage is invalid."
        return 1
    fi

    # Confirm temporary storage is writable
    if [[ ! -w "$TMP_FILE_STORAGE" ]]; then
        logMe "ERROR: Temporary log storage is not writable."
        return 1
    fi

    # Ensure temporary storage is not accessible by other users
    if ! /bin/chmod 600 "$TMP_FILE_STORAGE"; then
        logMe "ERROR: Unable to secure temporary log storage."
        return 1
    fi

    # Import the requested log lines
    /usr/bin/tail -n "$LOG_LENGTH" "$LOG_TO_VIEW" > "$TMP_FILE_STORAGE"

    tail_exit_code=$?

    # Detect read or write failures
    if (( tail_exit_code != 0 )); then
        logMe "ERROR: Unable to import log contents."
        logMe "ERROR: tail exited with status ${tail_exit_code}."

        : > "$TMP_FILE_STORAGE"

        return 1
    fi

    # Reject empty output
    if [[ ! -s "$TMP_FILE_STORAGE" ]]; then
        logMe "ERROR: No log contents were imported."
        return 1
    fi

    # Collect import statistics
    imported_lines=$(/usr/bin/awk 'END { print NR }' "$TMP_FILE_STORAGE")
    imported_bytes=$(/usr/bin/stat -f%z "$TMP_FILE_STORAGE")

    logMe "Log import completed successfully."
    logMe "Source: ${LOG_TO_VIEW}"
    logMe "Lines imported: ${imported_lines}"
    logMe "Bytes imported: ${imported_bytes}"

    return 0
}

function cleanup_mail_attachment ()
{
    # PURPOSE:
    # Safely remove a ViewLogs attachment staging directory.
    #
    # ARGUMENT:
    # $1 = Attachment staging directory
    #
    # RETURN:
    # 0 = Cleanup successful or unnecessary
    # 1 = Cleanup failed

    local target_dir="$1"
    local target_file=""

    # Nothing to clean up
    [[ -z "$target_dir" ]] && return 0

    # Validate expected directory location and name
    if [[ "$target_dir" != /var/tmp/ViewLogsAttachment.* ]]; then
        logMe "ERROR: Invalid attachment cleanup directory."
        return 1
    fi

    # Reject symbolic links
    if [[ -L "$target_dir" ]]; then
        logMe "ERROR: Attachment directory is a symbolic link."
        return 1
    fi

    # Already removed
    if [[ ! -e "$target_dir" ]]; then
        return 0
    fi

    # Require a real directory
    if [[ ! -d "$target_dir" ]]; then
        logMe "ERROR: Attachment cleanup target is not a directory."
        return 1
    fi

    # Verify the expected attachment exists
    target_file=$(
        /usr/bin/find "$target_dir" \
            -maxdepth 1 \
            -type f \
            -name 'ViewLogs_*.log' \
            -print -quit 2>/dev/null
    )

    if [[ -z "$target_file" ]]; then
        logMe "ERROR: No valid ViewLogs attachment found."
        return 1
    fi

    # Remove the attachment and its staging directory
    if ! /bin/rm -rf -- "$target_dir"; then
        logMe "ERROR: Unable to remove attachment staging directory."
        return 1
    fi

    # Verify removal
    if [[ -e "$target_dir" ]]; then
        logMe "ERROR: Attachment staging directory still exists."
        return 1
    fi

    logMe "Attachment staging directory cleaned successfully."

    return 0
}

function mail_logs ()
{
    # PURPOSE:
    # Create an Outlook email containing the selected log as either:
    #   1. Inline HTML
    #   2. File Attachment
    #
    # The user selects the delivery method through SwiftDialog.
    #
    # No email is sent automatically.
    #
    # RETURN:
    # 0 = Message opened or user cancelled
    # 1 = Error

    local dialog_output=""
    local dialog_exit_code=0

    local email_address=""
    local email_method=""
    local email_subject=""
    local email_body=""

    local computer_name=""
    local serial_number=""

    local body_bytes=0
    local max_body_bytes=100000
    local max_attachment_bytes=10485760

    local escaped_log=""
    local escaped_field=""
    local field=""

    local attachment_dir=""
    local attachment_path=""
    local attachment_name=""

    local applescript_output=""
    local applescript_exit_code=0

    local email_regex='^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$'

    local -a MainDialogBody
    local -a raw_fields
    local -a escaped_fields

    logMe "Preparing Outlook email workflow..."

    # ------------------------------------------------------------
    # Validate requirements
    # ------------------------------------------------------------

    if [[ ! -x "$SW_DIALOG" ]]; then
        logMe "ERROR: SwiftDialog is unavailable."
        return 1
    fi

    if [[ ! -x /usr/bin/jq || ! -x /usr/bin/perl || ! -x /usr/bin/osascript ]]; then

        logMe "ERROR: Required email utilities are unavailable."
        return 1
    fi

    if [[ -z "$TMP_FILE_STORAGE" ||
          ! -f "$TMP_FILE_STORAGE" ||
          -L "$TMP_FILE_STORAGE" ||
          ! -r "$TMP_FILE_STORAGE" ||
          ! -s "$TMP_FILE_STORAGE" ]]; then

        logMe "ERROR: Imported log contents are unavailable."
        return 1
    fi

    if [[ -z "$LOGGED_IN_USER" ||
          "$LOGGED_IN_USER" == "root" ||
          "$LOGGED_IN_USER" == "loginwindow" ]]; then

        logMe "ERROR: No valid logged-in user."
        return 1
    fi

    # ------------------------------------------------------------
    # Determine imported log size
    # ------------------------------------------------------------

    body_bytes=$(/usr/bin/stat -f%z "$TMP_FILE_STORAGE" 2>/dev/null)
    if [[ -z "$body_bytes" || ! "$body_bytes" =~ '^[0-9]+$' ]]; then
        logMe "ERROR: Unable to determine log size."
        return 1
    fi

    # ------------------------------------------------------------
    # Recipient and delivery method dialog
    # ------------------------------------------------------------

    MainDialogBody=(--message "Enter the recipient email address and select how the diagnostic log should be included.<br><br>Inline HTML displays the log directly in the message.
        <br><br>File Attachment includes the selected log entries as a separate file."
        --messagefont "size=16"
        --ontop
        --icon "$MAIL_ICON"
        --bannertitle "$SD_WINDOW_TITLE"
        --subtitle "$BANNER_SUBTITLE"
        --height 480
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --textfield "Email Address:,required,regex=^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$,regexerror=Please enter a valid email address"
        --selecttitle "Include Log As"
        --selectvalues "Inline HTML,File Attachment"
        --selectdefault "Inline HTML"
        --button1text "Create Email"
        --button2text "Cancel"
        --json
    )

    if [[ -f "$SD_BANNER_IMAGE" ]]; then
        MainDialogBody+=(--bannerimage "$SD_BANNER_IMAGE")
    fi

    dialog_output=$("$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null)
    dialog_exit_code=$?
    case "$dialog_exit_code" in

        0)
            logMe "Email dialog accepted."
            ;;

        2|4|10)
            logMe "Email workflow cancelled."
            return 0
            ;;

        *)
            logMe "ERROR: Email dialog exited with code ${dialog_exit_code}."
            return 1
            ;;
    esac

    # ------------------------------------------------------------
    # Parse dialog response
    # ------------------------------------------------------------

    if ! print -r -- "$dialog_output" | /usr/bin/jq -e 'type == "object"' >/dev/null 2>&1; then
        logMe "ERROR: Invalid SwiftDialog response."
        return 1
    fi

    email_address=$(print -r -- "$dialog_output" | /usr/bin/jq -r '."Email Address:" // ."Email Address" // empty')

    email_method=$(print -r -- "$dialog_output" | /usr/bin/jq -r '
        ."Include Log As"
        | if type == "object" then
            .selectedValue // empty
        elif type == "string" then
            .
        else
            empty
        end')

    email_address=$(print -r -- "$email_address" | /usr/bin/sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    if [[ ! "$email_address" =~ $email_regex ]]; then
        logMe "ERROR: Invalid recipient email address."
        return 1
    fi

    case "$email_method" in

        "Inline HTML"|"File Attachment")
            logMe "Selected email method: ${email_method}"
            ;;

        *)
            logMe "ERROR: Invalid email delivery method: ${email_method}"
            return 1
            ;;
    esac

    # ------------------------------------------------------------
    # Validate selected delivery method
    # ------------------------------------------------------------

    if [[ "$email_method" == "Inline HTML" ]] && (( body_bytes > max_body_bytes )); then
        logMe "WARNING: Log exceeds inline HTML size limit."
        "$SW_DIALOG" \
            --title "Inline Email Size Limit" \
            --message "The selected log contains ${body_bytes} bytes.<br><br>Inline HTML supports a maximum of ${max_body_bytes} bytes.<br><br>
            Please select File Attachment to include this larger log.<br><br>No email was created." \
            --icon caution \
            --button1text "OK" \
            --ontop \
            >/dev/null 2>&1

        return 0
    fi

    if [[ "$email_method" == "File Attachment" ]] &&
       (( body_bytes > max_attachment_bytes )); then

        logMe "WARNING: Log exceeds attachment size limit."

        "$SW_DIALOG" \
            --title "Attachment Size Limit" \
            --message "The selected log exceeds the 10 MB attachment limit.<br><br>Please select fewer log lines before creating the email.<br><br>No email was created." \
            --icon caution \
            --button1text "OK" \
            --ontop \
            >/dev/null 2>&1

        return 0
    fi

    # ------------------------------------------------------------
    # Computer information
    # ------------------------------------------------------------

    computer_name=$(/usr/sbin/scutil --get ComputerName 2>/dev/null)
    [[ -z "$computer_name" ]] && computer_name=$(/bin/hostname)
    serial_number=$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice | /usr/bin/awk -F '"' '/IOPlatformSerialNumber/ {print $4; exit}')
    [[ -z "$serial_number" ]] && serial_number="Unknown"
    email_subject="ViewLogs - ${LOG_WINDOW_TITLE} - ${computer_name}"

    # ------------------------------------------------------------
    # HTML escape computer information
    # ------------------------------------------------------------

    raw_fields=(
        "$computer_name"
        "$serial_number"
        "$LOGGED_IN_USER"
        "$MACOS_VERSION"
        "$LOG_TO_VIEW"
        "$LOG_LENGTH"
    )

    escaped_fields=()

    for field in "${raw_fields[@]}"; do

        escaped_field=$(print -rn -- "$field" | /usr/bin/perl -pe 's/&/&amp;/g;s/</&lt;/g;s/>/&gt;/g;s/"/&quot;/g;s/\x27/&#39;/g;')
        if (( $? != 0 )); then
            logMe "ERROR: HTML escaping failed."
            return 1
        fi
        escaped_fields+=("$escaped_field")
    done

    # ------------------------------------------------------------
    # Build inline log or prepare attachment
    # ------------------------------------------------------------

    if [[ "$email_method" == "Inline HTML" ]]; then

        logMe "Preparing inline HTML log..."
        escaped_log=$(/usr/bin/perl -0777 -pe 's/&/&amp;/g;s/</&lt;/g;s/>/&gt;/g;s/"/&quot;/g;s/\x27/&#39;/g;' "$TMP_FILE_STORAGE")
        if (( $? != 0 )) || [[ -z "$escaped_log" ]]; then
            logMe "ERROR: Unable to prepare inline log."
            return 1
        fi

    else

        logMe "Preparing log attachment..."

        # Create a unique private staging directory.
        # The original imported log remains untouched.
        #
        # Stage as root first, then transfer ownership to the
        # logged-in user so Outlook can read the attachment.
        #
        # The staged file is deliberately retained because
        # Outlook may still need it after AppleScript returns.

        attachment_dir=$(/usr/bin/mktemp -d "/var/tmp/ViewLogsAttachment.XXXXXXXX")

        if [[ -z "$attachment_dir" || ! -d "$attachment_dir" || -L "$attachment_dir" ]]; then
            logMe "ERROR: Unable to create attachment directory."
            return 1
        fi

        if ! /bin/chmod 700 "$attachment_dir"; then
            logMe "ERROR: Unable to secure attachment directory."
            /bin/rm -rf -- "$attachment_dir"
            return 1
        fi

        attachment_name="ViewLogs_${serial_number}.log"
        attachment_name="${attachment_name//\//_}"
        attachment_path="${attachment_dir}/${attachment_name}"

        if ! /bin/cp "$TMP_FILE_STORAGE" "$attachment_path"; then
            logMe "ERROR: Unable to stage log attachment."
            /bin/rm -rf -- "$attachment_dir"
            return 1
        fi

        if ! /bin/chmod 600 "$attachment_path"; then
            logMe "ERROR: Unable to secure log attachment."
            /bin/rm -rf -- "$attachment_dir"
            return 1
        fi

        if ! /usr/sbin/chown "$LOGGED_IN_USER" "$attachment_path" ||
           ! /usr/sbin/chown "$LOGGED_IN_USER" "$attachment_dir"; then

            logMe "ERROR: Unable to assign attachment ownership."
            /bin/rm -rf -- "$attachment_dir"
            return 1
        fi

        logMe "Attachment staged successfully."
        logMe "Attachment size: ${body_bytes} bytes"
        logMe "Attachment path: ${attachment_path}"
    fi

    # ------------------------------------------------------------
    # Build HTML message
    # ------------------------------------------------------------

    local log_section=""

    if [[ "$email_method" == "Inline HTML" ]]; then

        log_section="<h3 style=\"color:#1769aa;\">Log Contents</h3>

<pre style=\"font-family:Menlo,Monaco,monospace;
            font-size:11px;
            line-height:1.5;
            white-space:pre-wrap;
            overflow-wrap:anywhere;
            word-wrap:break-word;
            color:#242424;
            background-color:#f5f5f5;
            padding:12px;
            border:1px solid #dddddd;\">${escaped_log}</pre>"

    else

        log_section="<h3 style=\"color:#1769aa;\">Log Attachment</h3>

<p>The requested diagnostic log is included as a file attachment.</p>

<p><b>Attachment:</b> ${attachment_name}</p>

<p>The attachment contains the selected log entries in their original text format.</p>"

    fi

    email_body=$(cat <<EOF
<html>
<body style="font-family:Arial,Helvetica,sans-serif;
             font-size:13px;
             color:#242424;">

<h2 style="color:#1769aa;">
ViewLogs Diagnostic Report
</h2>

<p>
The following diagnostic log was collected using ViewLogs.
</p>

<h3 style="color:#1769aa;">
Computer Information
</h3>

<table style="border-collapse:collapse;font-size:13px;">

<tr>
<td style="padding:4px 16px 4px 0;"><b>Computer Name:</b></td>
<td>${escaped_fields[1]}</td>
</tr>

<tr>
<td style="padding:4px 16px 4px 0;"><b>Serial Number:</b></td>
<td>${escaped_fields[2]}</td>
</tr>

<tr>
<td style="padding:4px 16px 4px 0;"><b>Logged-in User:</b></td>
<td>${escaped_fields[3]}</td>
</tr>

<tr>
<td style="padding:4px 16px 4px 0;"><b>macOS Version:</b></td>
<td>${escaped_fields[4]}</td>
</tr>

<tr>
<td style="padding:4px 16px 4px 0;"><b>Log File:</b></td>
<td>${escaped_fields[5]}</td>
</tr>

<tr>
<td style="padding:4px 16px 4px 0;"><b>Requested Lines:</b></td>
<td>${escaped_fields[6]}</td>
</tr>

</table>

<hr style="border:0;border-top:1px solid #cccccc;">

${log_section}

<hr style="border:0;border-top:1px solid #cccccc;">

<p style="font-size:11px;color:#666666;">
Generated by ViewLogs.<br>
Please review the diagnostic information before sending.
</p>

</body>
</html>
EOF
    )

    if [[ -z "$email_body" ]]; then
        logMe "ERROR: Unable to construct email body."
        return 1
    fi

    # ------------------------------------------------------------
    # Create Outlook message
    # ------------------------------------------------------------

    logMe "Creating Outlook email..."
    logMe "Recipient: ${email_address}"
    logMe "Delivery method: ${email_method}"

    applescript_output=$(
        /bin/launchctl asuser "$USER_UID" \
            /usr/bin/sudo -u "$LOGGED_IN_USER" \
            /usr/bin/osascript - \
            "$email_address" \
            "$email_subject" \
            "$email_body" \
            "$email_method" \
            "$attachment_path" 2>&1 <<'APPLESCRIPT'

on run argv

    set recipientAddress to item 1 of argv
    set messageSubject to item 2 of argv
    set messageBody to item 3 of argv
    set deliveryMethod to item 4 of argv
    set attachmentPath to item 5 of argv

    tell application id "com.microsoft.outlook"

        activate

        set newMessage to make new outgoing message with properties ¬
            {subject:messageSubject, content:messageBody}

        make new recipient at newMessage with properties ¬
            {email address:{address:recipientAddress}}

            if deliveryMethod is "File Attachment" then

                try
                    set attachmentFile to (POSIX file attachmentPath) as alias

                    tell newMessage
                        make new attachment with properties ¬
                            {file:attachmentFile}
                    end tell

                on error errorMessage number errorNumber
                    error "Unable to attach ViewLogs file: " & ¬
                        errorMessage number errorNumber
                end try

            end if

        open newMessage

    end tell

    return "Outlook message opened successfully."

end run

APPLESCRIPT
    )

    applescript_exit_code=$?

    if (( applescript_exit_code != 0 )); then

        logMe "ERROR: Outlook AppleScript failed."
        logMe "ERROR: Exit code: ${applescript_exit_code}"
        logMe "ERROR: ${applescript_output}"

        # Do not delete staged attachments after an Outlook error.
        # Outlook may have partially created the message.

        if [[ -n "$attachment_path" ]]; then
            logMe "WARNING: Staged attachment retained: ${attachment_path}"
        fi

        return 1
    fi

    logMe "Outlook message created successfully."
    logMe "Delivery method: ${email_method}"
    logMe "Message opened for user review."
    logMe "No email was sent automatically."

    # ------------------------------------------------------------
    # Clean up staged attachment after successful Outlook import
    # ------------------------------------------------------------

    if [[ "$email_method" == "File Attachment" ]]; then

        logMe "Outlook accepted the attachment."
        logMe "Cleaning temporary attachment storage..."

        if ! cleanup_mail_attachment "$attachment_dir"; then

            logMe "WARNING: Attachment cleanup failed."
            logMe "WARNING: Temporary attachment retained: ${attachment_dir}"

            # Email creation succeeded.
            # Cleanup failure is logged separately.
            return 0
        fi

        logMe "Temporary attachment cleanup completed."

    fi

    return 0

}

function welcomemsg ()
{
    # PURPOSE:
    # Display imported log contents using SwiftDialog.
    # Allow the user to close the window or email the log.
    #
    # EXPECTED:
    # TMP_FILE_STORAGE
    # SW_DIALOG
    # SD_ICON
    # SD_BANNER_IMAGE
    # SD_WINDOW_TITLE
    # BANNER_SUBTITLE
    # SD_INFO_BOX_MSG
    # BANNER_TEXT_COLOR
    # BANNER_TEXT_PADDING
    #
    # RETURN:
    # 0 = Dialog closed normally or email workflow completed
    # 1 = Dialog error

    local buttonpress=0
    local -a MainDialogBody

    logMe "Preparing ViewLogs dialog..."

    # Verify SwiftDialog is available
    if [[ ! -x "$SW_DIALOG" ]]; then
        logMe "ERROR: SwiftDialog executable is unavailable."
        return 1
    fi

    # Verify imported log contents exist
    if [[ -z "$TMP_FILE_STORAGE" ||
          ! -f "$TMP_FILE_STORAGE" ||
          -L "$TMP_FILE_STORAGE" ||
          ! -s "$TMP_FILE_STORAGE" ]]; then

        logMe "ERROR: Imported log contents are unavailable."
        return 1
    fi

    # Construct SwiftDialog arguments
    # Read imported log contents
    local log_contents=""
    local formatted_log_contents=""

    log_contents=$(/bin/cat "$TMP_FILE_STORAGE") || {
        logMe "ERROR: Unable to read imported log contents."
        return 1
    }

    if [[ -z "$log_contents" ]]; then
        logMe "ERROR: Imported log contents are empty."
        return 1
    fi

    # Escape Markdown-sensitive characters by presenting the log
    # as a fenced code block, preserving the original line breaks.
    formatted_log_contents=$'```\n'
    formatted_log_contents+="$log_contents"
    formatted_log_contents+=$'\n```'

    # Construct SwiftDialog arguments
    MainDialogBody=(
        --message "$formatted_log_contents"
        --messagefont "size=14"
        --ontop
        --icon "$SD_ICON"
        --bannertitle "$SD_WINDOW_TITLE"
        --subtitle "$BANNER_SUBTITLE"
        --infobox "$SD_INFO_BOX_MSG"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --width 75%
        --height 700
        --moveable
        --quitkey "esc"
        --button2text "OK"
        --button1text "Create Email"
    )

    # Add banner only when available
    if [[ -f "$SD_BANNER_IMAGE" ]]; then
        MainDialogBody+=(--bannerimage "$SD_BANNER_IMAGE")
    fi

    logMe "Displaying log contents..."

    "$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null

    dialog_exit_code=$?

    # Handle user selection
    case "$dialog_exit_code" in

        0)
            logMe "User selected Create Email."

            if ! mail_logs; then
                logMe "ERROR: Email workflow failed."
                return 1
            fi

            return 0
            ;;

        2)
            logMe "User selected Close or pressed Escape."
            return 0
            ;;

        10|4)
            logMe "User cancelled ViewLogs."
            return 0
            ;;

        *)
            logMe "ERROR: Unexpected SwiftDialog exit code: ${dialog_exit_code}"
            return 1
            ;;

    esac

}

####################################################################################################
#
# Main Script
#
####################################################################################################
autoload 'is-at-least'

check_for_sudo || cleanup_and_exit 1
create_log_directory || cleanup_and_exit 1
check_logged_in_user || cleanup_and_exit 1
check_swift_dialog_install || cleanup_and_exit 1
check_support_files || cleanup_and_exit 1
create_infobox_message

if ! import_log_contents; then
    logMe "ERROR: Unable to import log contents."
    cleanup_and_exit 1
fi

if ! welcomemsg; then
    logMe "ERROR: ViewLogs dialog workflow failed."
    cleanup_and_exit 1
fi

cleanup_and_exit 0
