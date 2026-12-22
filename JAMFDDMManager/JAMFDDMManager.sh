#!/bin/zsh --no-rcs
#
# by: Scott Kendall
#
# Written: 12/14/2023
# Last updated: 12/22/2026
#
# JAMFDDMManager.sh
#
# Script Purpose: Unified Jamf DDM reporting and Blueprint deployment management.
#
# Version History:
#
# 1.0 - Initial Jamf DDM Manager integration
#       Combined DDM reporting and Blueprint deployment monitoring
#       Added Blueprint deployment dashboard
#       Added Platform API reporting with parallel retrieval
#       Added CSV export, filtering, and searching
#       Added historical snapshots and comparisons
#       Integrated dashboard navigation and cleanup
# 1.1 - Enhanced Blueprint deployment progress reporting.
#       Added total deployed Blueprint counts to live progress updates.
#       Improved report completion status messaging.
#       Fixed historical comparisons to display newly added and
#       removed Blueprints alongside existing deployment changes.
#       Refined historical comparison status descriptions.
# 1.2 - Changed display of blueprints in Single System function to show Blueprint name (Blueprint ID) and sort in alphabetical order by name

######################################################################################################
#
# Global "Common" variables
#
######################################################################################################
#set -x
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
LOGGED_IN_USER=$( scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }' )
USER_DIR=$( dscl . -read /Users/${LOGGED_IN_USER} NFSHomeDirectory | awk '{ print $2 }' )
USER_UID=$(id -u "$LOGGED_IN_USER")

MAIN_PID=$$
SCRIPT_NAME="JAMFDDMManager"
SCRIPT_VERSION="1.1"

FREE_DISK_SPACE=$(($( /usr/sbin/diskutil info / | grep "Free Space" | awk '{print $6}' | cut -c 2- ) / 1024 / 1024 / 1024 ))
MACOS_NAME=$(sw_vers -productName)
MACOS_VERSION=$(sw_vers -productVersion)
MAC_RAM=$(($(sysctl -n hw.memsize) / 1024**3))" GB"
MAC_CPU=$(sysctl -n machdep.cpu.brand_string)

ICON_FILES="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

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

[[ -e $SUPPORT_DIR/$SD_BANNER_IMAGE ]] && SD_BANNER_IMAGE="$SUPPORT_DIR/$SD_BANNER_IMAGE"

# Log files location

LOG_FILE="${SUPPORT_DIR}/logs/${SCRIPT_NAME}.log"

# Display items (banner / icon)

SD_WINDOW_TITLE="Jamf DDM Manager"
SD_ICON_FILE="https://images.crunchbase.com/image/upload/c_pad,h_170,w_170,f_auto,b_white,q_auto:eco,dpr_1/vhthjpy7kqryjxorozdk"
OVERLAY_ICON="SF=list.bullet.circle,color=orange,weight=heavy,bgcolor=none"

SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
DIALOG_INSTALL_POLICY="install_SwiftDialog"
JQ_INSTALL_POLICY="install_jq"

# Multitasking items

BACKGROUND_TASKS=10                 # Number of background tasks to run in parallel
JAMF_INVENTORY_PAGE_SIZE=100        # Jamf records to return at once from the API inventory lookup

##################################################
#
# Blueprint Deployment Dashboard configuration
#
##################################################

BP_MAX_CONCURRENT=4                 # Maximum simultaneous Blueprint report requests
BP_WINDOW_WIDTH=1100                # Dashboard display settings
BLUEPRINT_FILTER="All Blueprints"   # Deployment filtering
BLUEPRINT_SEARCH=""                 # Deployment filtering
REPORT_READY=false                  # Reporting state

# Historical Blueprint deployment snapshots
BP_HISTORY_DIR="${SUPPORT_DIR}/BlueprintDeployments/History"    
BP_HISTORY_LIMIT=30                 # How many historical snapshots to keep
BP_RETENTION_DRY_RUN=false          # Set to true to preview retention without deleting snapshots.

### Do not change these following variables
BP_TEMP_DIR=""                      # Deployment temporary storage
BP_DIALOG_COMMAND_FILE=""           # Deployment SwiftDialog command file
BP_DIALOG_PID=""                    # Deployment SwiftDialog process

##################################################
#
# Passed in variables
# 
#################################################               

JAMF_PARAMETER_USER="${3:-}"    #If run from JAMF, this will be the logged in user. If run from terminal, this will be empty (and will use the logged in user)
CLIENT_ID="${4:-}"              #Client ID for JAMF API authentication (if using Client ID/Secret)
CLIENT_SECRET="${5:-}"          #Client Secret for JAMF API authentication (if using Client ID/Secret)
JAMF_SERVER="${6:-}"            #Override the JAMF server URL if needed (if not passed, will use the defaults file or the local JAMF binary to determine the server URL)

# Jamf Platform API configuration
PLATFORM_REGION="${JAMF_REGION:-${7:-us}}"
PLATFORM_ENVIRONMENT_ID="${JAMF_ENVIRONMENT_ID:-${8:-}}"
PLATFORM_CLIENT_ID="${JAMF_PLATFORM_CLIENT_ID:-${9:-}}"
PLATFORM_CLIENT_SECRET="${JAMF_PLATFORM_CLIENT_SECRET:-${10:-}}"

PLATFORM_BASE_URL="https://${PLATFORM_REGION}.api.jamfcloud.com"

typeset -g platform_api_token=""

# Determine which Jamf API authentication method is being used.
CLIENT_ID_REGEX='^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$'
[[ "$CLIENT_ID" =~ ${CLIENT_ID_REGEX} ]] && JAMF_TOKEN="new" || JAMF_TOKEN="classic" 

####################################################################################################
#
# Functions
#
####################################################################################################

function admin_user ()
{
    [[ $UID -eq 0 ]] && return 0 || return 1
}

function create_log_directory ()
{
    local LOG_DIR="${LOG_FILE%/*}"

    admin_user || return 0

    if [[ ! -d "$LOG_DIR" ]]; then
        mkdir -p "$LOG_DIR" || {
            print -u2 "ERROR: Unable to create log directory: ${LOG_DIR}"
            return 1
        }
    fi

    chmod 755 "$LOG_DIR" || {
        print -u2 "ERROR: Unable to set permissions on: ${LOG_DIR}"
        return 1
    }

    if [[ ! -f "$LOG_FILE" ]]; then
        touch "$LOG_FILE" || {
            print -u2 "ERROR: Unable to create log file: ${LOG_FILE}"
            return 1
        }
    fi

    chmod 640 "$LOG_FILE" || {
        print -u2 "ERROR: Unable to secure log file: ${LOG_FILE}"
        return 1
    }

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
    # Install Swift dialog From Jamf
    # PARMS Expected: DIALOG_INSTALL_POLICY - policy trigger from Jamf
    #
    # RETURN: None

	/usr/local/bin/jamf policy -event "${DIALOG_INSTALL_POLICY}"
}

function check_support_files ()
{
    if [[ ! -e "$SD_BANNER_IMAGE" ]] && [[ "$SD_BANNER_IMAGE" =~ \.(jpg|png|heic)$ ]]; then
        if ! /usr/local/bin/jamf policy -event "$SUPPORT_FILE_INSTALL_POLICY"
        then
            logMe "WARNING: Support-file installation failed." >&2
        fi
    fi

    if ! command -v jq >/dev/null 2>&1; then
        if ! /usr/local/bin/jamf policy -event "$JQ_INSTALL_POLICY"; then
            logMe "ERROR: jq installation policy failed." >&2
            return 1
        fi
    fi

    if ! command -v jq >/dev/null 2>&1; then
        logMe "ERROR: jq remains unavailable after installation." >&2
        return 1
    fi

    return 0
}

function make_temp_files ()
{
    
    JSON_DIALOG_BLOB=$(mktemp "/var/tmp/${SCRIPT_NAME}_json.XXXXX") || {
        logMe "ERROR: Unable to create SwiftDialog JSON file" >&2
        return 1
    }

    DIALOG_COMMAND_FILE=$(mktemp "/var/tmp/${SCRIPT_NAME}_cmd.XXXXX") || {
        logMe "ERROR: Unable to create SwiftDialog command file" >&2
        return 1
    }

    TMP_FILE_STORAGE=$(mktemp "/var/tmp/${SCRIPT_NAME}_storage.XXXXX") || {
        logMe "ERROR: Unable to create temporary storage file" >&2
        return 1
    }

    RESULTS_DIR=$(mktemp -d "/var/tmp/${SCRIPT_NAME}_results.XXXXX") || {
        logMe "ERROR: Unable to create results counter directory" >&2
        return 1
    }

    chmod 700 "$RESULTS_DIR" || {
    logMe "ERROR: Unable to secure results counter directory" >&2
    return 1
    }

    CSV_LOCK_DIR="/var/tmp/${SCRIPT_NAME}.${MAIN_PID}.csv.lock"
    DIALOG_LOCK_DIR="/var/tmp/${SCRIPT_NAME}.${MAIN_PID}.dialog.lock"

    if ! /usr/sbin/chown "$USER_UID" \
        "$JSON_DIALOG_BLOB" \
        "$DIALOG_COMMAND_FILE"
    then
        logMe "ERROR: Unable to set temporary dialog-file ownership" >&2
        return 1
    fi

    if ! chmod 600 \
        "$JSON_DIALOG_BLOB" \
        "$DIALOG_COMMAND_FILE"
    then
        logMe "ERROR: Unable to secure temporary dialog files" >&2
        return 1
    fi

    if ! /usr/sbin/chown root:wheel "$TMP_FILE_STORAGE"; then
        logMe "ERROR: Unable to set temporary storage ownership" >&2
        return 1
    fi

    if ! chmod 600 "$TMP_FILE_STORAGE"; then
        logMe "ERROR: Unable to secure temporary storage file" >&2
        return 1
    fi

    return 0
}

function initialize_blueprint_deployment ()
{
    logMe "INFO: Initializing Blueprint Deployment Dashboard."

    # Create a private temporary directory
    BP_TEMP_DIR=$(/usr/bin/mktemp -d \
        "/private/tmp/JAMFDDMManager_BP.XXXXXXXX") || {
        logMe "ERROR: Unable to create Blueprint working directory."
        return 1
    }

    /bin/chmod 700 "$BP_TEMP_DIR" || return 1

    # Create a separate SwiftDialog command file
    BP_DIALOG_COMMAND_FILE=$(/usr/bin/mktemp \
        "/var/tmp/JAMFDDMManager_BP_cmd.XXXXX") || {
        logMe "ERROR: Unable to create Blueprint command file."
        return 1
    }

    # Allow SwiftDialog to access its command file
    /usr/sbin/chown "$USER_UID" "$BP_DIALOG_COMMAND_FILE" || return 1
    /bin/chmod 600 "$BP_DIALOG_COMMAND_FILE" || return 1

    # Initialize reporting state
    BLUEPRINT_FILTER="All Blueprints"
    BLUEPRINT_SEARCH=""
    REPORT_READY=false

    logMe "SUCCESS: Blueprint deployment environment initialized."

    return 0
}

function cleanup_blueprint_deployment ()
{
    # Only the main application may remove shared resources.
    (( ZSH_SUBSHELL == 0 )) || return 0
    [[ "$$" == "$MAIN_PID" ]] || return 0

    # Nothing remains from the Blueprint dashboard session.
    if [[ -z "$BP_TEMP_DIR" &&
        -z "$BP_DIALOG_COMMAND_FILE" &&
        -z "$BP_DIALOG_PID" ]]; then
        return 0
    fi

    logMe "INFO: Cleaning up Blueprint deployment resources."

    # Close the Blueprint dashboard if it is still running.
    if [[ -n "$BP_DIALOG_PID" ]] && /bin/kill -0 "$BP_DIALOG_PID" 2>/dev/null; then
        logMe "INFO: Closing active Blueprint dashboard."

        # Request graceful termination.
        /bin/kill -TERM "$BP_DIALOG_PID" 2>/dev/null

        # Allow SwiftDialog a moment to exit.
        /bin/sleep 0.5
    fi

    # Remove deployment-specific command file
    if [[ -n "$BP_DIALOG_COMMAND_FILE" && -f "$BP_DIALOG_COMMAND_FILE" ]]; then
        /bin/rm -f -- "$BP_DIALOG_COMMAND_FILE"
    fi

    # Remove deployment temporary directory
    if [[ -n "$BP_TEMP_DIR" && -d "$BP_TEMP_DIR" ]]; then
        /bin/rm -rf -- "$BP_TEMP_DIR"
    fi

    BP_TEMP_DIR=""
    BP_DIALOG_COMMAND_FILE=""
    BP_DIALOG_PID=""
    platform_api_token=""

    logMe "INFO: Blueprint deployment cleanup completed."
    return 0
}

function initialize_user_context ()
{
    LOGGED_IN_USER=$(/usr/sbin/scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ {print $3}')

    if [[ -z "$LOGGED_IN_USER" || "$LOGGED_IN_USER" == "loginwindow" ]]; then
        printf '%s\n' "INFO: No interactive user is logged in."
        return 1
    fi

    if ! USER_UID=$(id -u "$LOGGED_IN_USER"); then
        printf '%s\n' "ERROR: Unable to resolve UID for ${LOGGED_IN_USER}." >&2
        return 1
    fi

    if ! USER_DIR=$(dscl . -read "/Users/${LOGGED_IN_USER}" NFSHomeDirectory | awk '{ print $2 }'); then
        printf '%s\n' "ERROR: Unable to resolve home directory for ${LOGGED_IN_USER}." >&2
        return 1
    fi

    if [[ -z "$USER_DIR" || ! -d "$USER_DIR" ]]; then
        printf '%s\n' "ERROR: Invalid home directory for ${LOGGED_IN_USER}: ${USER_DIR}" >&2
        return 1
    fi

    JAMF_LOGGED_IN_USER="${JAMF_PARAMETER_USER:-$LOGGED_IN_USER}"
    SD_FIRST_NAME="${(C)${JAMF_LOGGED_IN_USER%%.*}}"

    CSV_PATH="${USER_DIR}/Desktop/DDM Data Dump for "
    DDM_CROSS_REF_FILE="${USER_DIR}/Documents/DDMCrossRef.csv"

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
	SD_INFO_BOX_MSG+="{serialnumber}<br>"
	SD_INFO_BOX_MSG+="${MAC_RAM} RAM<br>"
	SD_INFO_BOX_MSG+="${FREE_DISK_SPACE}GB Available<br>"
	SD_INFO_BOX_MSG+="${MACOS_NAME} ${MACOS_VERSION}<br>"
}

function cleanup_files ()
{
    # Perform a clean-up on all of the temp files that were created at run-time
    (( ZSH_SUBSHELL == 0 )) || return 0
    [[ "$$" == "$MAIN_PID" ]] || return 0
    local file

    for file in \
        "$JSON_DIALOG_BLOB" \
        "$DIALOG_COMMAND_FILE" \
        "$TMP_FILE_STORAGE"
    do
        [[ -n "$file" && -e "$file" ]] && rm -f -- "$file"
    done

    [[ -n "$RESULTS_DIR" && -d "$RESULTS_DIR" ]] && rm -rf -- "$RESULTS_DIR"
    [[ -n "$CSV_LOCK_DIR" && -d "$CSV_LOCK_DIR" ]] && rmdir "$CSV_LOCK_DIR" 2>/dev/null
    [[ -n "$DIALOG_LOCK_DIR" && -d "$DIALOG_LOCK_DIR" ]] && rmdir "$DIALOG_LOCK_DIR" 2>/dev/null
}

function cleanup_and_exit ()
{
    local exit_code="${1:-0}"

    trap - INT TERM EXIT

    if [[ -n "$api_token" && -n "$jamfpro_url" ]]; then
        Jamf_invalidate_token >/dev/null 2>&1
    fi
    cleanup_blueprint_deployment
    cleanup_files
    exit "$exit_code"
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM
trap 'cleanup_on_exit' EXIT

function cleanup_on_exit ()
{
    # Only the main application performs final cleanup.
    (( ZSH_SUBSHELL == 0 )) || return 0
    [[ "$$" == "$MAIN_PID" ]] || return 0

    # Prevent recursive cleanup.
    trap - EXIT

    cleanup_blueprint_deployment
    cleanup_files

    return 0
}

function check_for_sudo ()
{
	# Ensures that script is run as ROOT
    if ! admin_user; then
        print -u2 "ERROR: ${SCRIPT_NAME} must be run as root."
		cleanup_and_exit 1
	fi
}

function update_display_list ()
{
    # setopt -s nocasematch
    # This function updates the Swift Dialog list display with easy to implement parameter passing...
    # The Swift Dialog native structure is very strict with the command structure...this routine makes
    # it easier to implement
    #
    # Param list
    #
    # $1 - Action to be done ("Create", "Add", "Change", "Clear", "Info", "Show", "Done", "Update")
    # ${2} - Affected item (2nd field in JSON Blob listitem entry)
    # ${3} - Icon status "wait, success, fail, error, pending or progress"
    # ${4} - Status Text
    # $5 - Progress Text (shown below progress bar)
    # $6 - Progress amount
            # increment - increments the progress by one
            # reset - resets the progress bar to 0
            # complete - maxes out the progress bar
            # If an integer value is sent, this will move the progress bar to that value of steps
    # the GLOB :l converts any incoming parameter into lowercase

    
    case "${1:l}" in
 
        "create" )
            # Remove commands from any previous progress dialog.
            if ! : > "$DIALOG_COMMAND_FILE"; then
                logMe "ERROR: Unable to reset SwiftDialog command file" >&2
                return 1
            fi

            DIALOG_PROCESS=""
            if ! jq -e . "$JSON_DIALOG_BLOB" >/dev/null 2>&1; then
                logMe "ERROR: Constructed SwiftDialog JSON is invalid" >&2
                return 1
            fi
            "$SW_DIALOG" --progress --jsonfile "$JSON_DIALOG_BLOB" --commandfile "$DIALOG_COMMAND_FILE" &

            DIALOG_PROCESS=$!

            if [[ -z "$DIALOG_PROCESS" ]]; then
                logMe "ERROR: Unable to capture the SwiftDialog process ID" >&2
                return 1
            fi

            return 0
            ;;
     
        "add" )
  
            # Add an item to the list
            #
            # $2 name of item
            # $3 Icon status "wait, success, fail, error, pending or progress"
            # $4 Optional status text
  
            dialog_cmd "listitem: add, title: ${2}, status: ${3}, statustext: ${4}" 
            ;;

        "buttonaction" )

            # Change button 1 action
            dialog_cmd 'button1action: "'${2}'"'
            ;;
  
        "buttonchange" )

            # change text of button 1
            dialog_cmd "button1text: ${2}"
            ;;

        "buttondisable" )

            # disable button 1
            dialog_cmd "button1: disable"
            ;;

        "buttonenable" )

            # Enable button 1
            dialog_cmd "button1: enable"
            ;;

        "update" | "change" )

            #
            # Increment the progress bar by ${2} amount
            #

            # change the list item status and increment the progress bar

            dialog_cmd "listitem: title: ${3}, status: ${5}, statustext: ${4}"
            [[ -n "$6" ]] && dialog_cmd "progress: ${6}"
            ;;

  
        "clear" )
  
            # Clear the list and show an optional message  
            dialog_cmd "list: clear"
            dialog_cmd "message: ${2}"
            ;;
  
        "delete" )
  
            # Delete item from list  
            dialog_cmd "listitem: delete, title: ${2}"
            ;;
 
        "destroy" )
     
            # Kill the progress bar and clean up
            dialog_cmd "quit:"
            ;;
 
        "done" )
          
            # Complete the progress bar and clean up  
            dialog_cmd "progress: complete"
            dialog_cmd "progresstext: $5"
            ;;
          
        "icon" )
  
            # set / clear the icon, pass <nil> if you want to clear the icon  
            [[ -z ${2} ]] && dialog_cmd "icon: none" || dialog_cmd "icon: ${2}"
            ;;
  
  
        "image" )
  
            # Display an image and show an optional message  
            dialog_cmd "image: ${2}"
            [[ -n ${3} ]] && dialog_cmd "progresstext: $5"
            ;;
  
        "infobox" )
  
            # Show text message  
            dialog_cmd "infobox: ${2}"
            ;;

        "infotext" )
  
            # Show text message  
            dialog_cmd "infotext: ${2}"
            ;;
  
        "show" )
  
            # Activate the dialog box
            dialog_cmd "activate:"
            ;;
  
        "title" )
  
            # Set / Clear the title, pass <nil> to clear the title
            [[ -z ${2} ]] && dialog_cmd "title: none:" || dialog_cmd "title: ${2}"
            ;;
  
        "progress" )
  
            # Increment the progress bar by static amount ($6)
            # Display the progress bar text ($5)
            dialog_cmd "progress: ${6}"
            dialog_cmd "progresstext: ${5}"
            ;;
  
    esac
}

function construct_dialog_header_settings ()
{
    # Construct the basic Swift Dialog screen info that is used on all messages
    #
    # RETURN: None
	# VARIABLES expected: All of the Window variables should be set
	# PARMS Passed: $1 is message to be displayed on the window

	echo '{
        "icon" : "'${SD_ICON_FILE}'",
        "message" : "'$1'",
        "bannerimage" : "'${SD_BANNER_IMAGE}'",
        "subtitledetail" : "'${BANNER_SUBTITLE}'",
        "infobox" : "'${SD_INFO_BOX_MSG}'",
        "overlayicon" : "'${OVERLAY_ICON}'",
        "ontop" : true,
        "bannertitle" : "'${SD_WINDOW_TITLE}'",
        "titlefont" : "shadow=1,color='${BANNER_TEXT_COLOR}',offset='${BANNER_TEXT_PADDING}'",
        "button1text" : "OK",
        "button2text" : "Cancel",
        "infotext": "'$jamfpro_url'",
        "height" : 700,
        "width" : 900,
        "moveable" : true,
        "resizeable" : true,
        "json" : true,
        "quitkey" : "0",
        "messageposition" : "top",'
}

function create_listitem_list ()
{
    # PURPOSE: Create the display list for the dialog box
    # RETURN: None
    # EXPECTED: JSON_DIALOG_BLOB should be defined

    local xml_blob
    local line

    if ! construct_dialog_header_settings "$1" > "$JSON_DIALOG_BLOB"; then
        logMe "ERROR: Unable to initialize SwiftDialog JSON" >&2
        return 1
    fi

    if ! create_listitem_message_body "" "" "" "" "first"; then
        return 1
    fi

    if [[ "${2:l}" == "json" ]]; then
        # Parse the JSON data using jq and extract the relevant information
        if ! xml_blob=$(printf '%s' "$4" | jq -r "$3"); then
            logMe "ERROR: Unable to parse list-item JSON" >&2
            return 1
        fi
    else
        # Parse the XML data using xmllint and extract the relevant information
        if ! xml_blob=$(printf '%s' "$4" | xmllint --xpath "//$3" - 2>/dev/null); then
            logMe "ERROR: Unable to parse list-item XML" >&2
            return 1
        fi
    fi

    while IFS= read -r line; do
        line="${${line#*<name>}%</name>*}"
        line="${line%%[[:space:]]#}"

        if ! create_listitem_message_body "$line" "$5" "pending" "Pending..."; then
            return 1
        fi
    done <<< "$xml_blob"

    if ! create_listitem_message_body "" "" "" "" "last"; then
        return 1
    fi

    if ! update_display_list "Create"; then
        return 1
    fi

    return 0
}

function create_listitem_message_body ()
{
    if [[ "${5:l}" == "first" ]]; then
        printf '%s\n' '"button1disabled":true,"listitem":[' >> "$JSON_DIALOG_BLOB"
        return 0
    fi

    if [[ "${5:l}" == "last" ]]; then
        sed -i '' -e '$ s/,$//' "$JSON_DIALOG_BLOB"
        printf '%s\n' ']}' >> "$JSON_DIALOG_BLOB"
        return 0
    fi

    [[ -z "$1" ]] && return 0

    if ! jq -cn --arg title "$1" --arg icon "$2" --arg status "$3" --arg statustext "$4" \
        '{
            title: $title,
            icon: $icon,
            status: $status,
            statustext: $statustext
        }' |
        sed '$s/$/,/' >> "$JSON_DIALOG_BLOB"
    then
        logMe "ERROR: Unable to append list item for ${1}" >&2
        return 1
    fi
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
    #        $3 - default option
    #        $4 - first or last - construct appropriate listitem headers / footers

    local line && line=""

    [[ "$4:l" == "first" ]] && line+=' "selectitems" : ['
    [[ ! -z $1 ]] && line+='{"title" : "'$1'", "values" : ['$2'], "default" : "'$3'"},'
    if [[ "${4:l}" == "last" ]]; then
        sed -i '' -e '$ s/,$//' "$JSON_DIALOG_BLOB"
        printf '%s\n' ']' >> "$JSON_DIALOG_BLOB"
        return 0
    fi
    printf '%s\n' "$line" >> "$JSON_DIALOG_BLOB"
}

function construct_dropdown_list_items ()
{

    local input_json="$1"
    local jq_path="$2"
    local line
    local output
    local -a values=()

    if ! output=$(printf '%s' "$input_json" | jq -r "${jq_path} | \"\\(.id) - \\(.name)\""); then
        logMe "ERROR: Unable to construct dropdown list items" >&2
        return 1
    fi

    for line in "${(@f)output}"; do
        [[ -z "$line" ]] && continue
        values+=("$(jq -Rn --arg value "$line" '$value')")
    done

    printf '%s' "${(j:,:)values}"
}

function create_checkbox_message_body ()
{
    # PURPOSE: Construct a checkbox style body of the dialog box
    #"checkbox" : [
	#			{"title" : "macOS Version:", "icon" : "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/FinderIcon.icns", "status" : "${macOS_version_icon}", "statustext" : "$sw_vers"},

    # RETURN: None
    # EXPECTED: message
    # PARMS: $1 - title (Display)
    #        $2 - name (internal reference)
    #        $3 - icon
    #        $4 - Default Checked (true/false)
    #        $5 - disabled (true/false)
    #        $6 - first or last - construct appropriate listitem headers / footers
    local line=""

    if [[ "${6:l}" == "first" ]]; then
        printf '%s\n' '"checkbox" : [' >> "$JSON_DIALOG_BLOB"
        return 0
    fi

    if [[ -n "$1" ]]; then
        printf '%s\n' '{"name":"'"$2"'","label":"'"$1"'","icon":"'"$3"'","checked":'"${4:-false}"',"disabled":'"${5:-false}"'},' >> "$JSON_DIALOG_BLOB"
    fi

    if [[ "${6:l}" == "last" ]]; then
        sed -i '' -e '$ s/,$//' "$JSON_DIALOG_BLOB"
        printf '%s\n' ']' >> "$JSON_DIALOG_BLOB"
    fi
}

function display_failure_message ()
{
     MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --message "**Problems retrieving Jamf Info**<br><br>Error Message: $1"
        --icon "${SD_ICON_FILE}"
        --overlayicon warning
        --iconsize 128
        --messagefont name=Arial,size=17
        --button1text "OK"
        --ontop
        --moveable
    )

    "$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null
    buttonpress=$?

}

function dialog_cmd ()
{
    # Serialize SwiftDialog command-file writes from background workers.
    local command="$1"
    local attempts=0

    while ! mkdir "$DIALOG_LOCK_DIR" 2>/dev/null; do
        sleep 0.02
        (( attempts++ ))

        if (( attempts >= 500 )); then
            logMe "ERROR: Timed out waiting for dialog command lock" >&2
            return 1
        fi
    done

    {
        if ! printf '%s\n' "$command" >> "$DIALOG_COMMAND_FILE"; then
            logMe "ERROR: Unable to write SwiftDialog command: $command" >&2
            return 1
        fi
    } always {
        rmdir "$DIALOG_LOCK_DIR" 2>/dev/null
    }

    return 0
}

###########################
#
# Jamf functions
#
###########################

function Jamf_build_curl_args ()
{
    # PURPOSE:
    #   Build the shared curl arguments for authenticated Jamf API requests.
    #
    # PARAMETERS:
    #   $1 = Optional response-file path
    #
    # RETURN:
    #   CURL_ARGS global array

    local responseFile="${1:-}"

    CURL_ARGS=(
        --silent
        --show-error
        --location
        --connect-timeout 15
        --max-time 120
    )

    [[ -n "$responseFile" ]] && CURL_ARGS+=(--output "$responseFile")
    return 0
}

function Jamf_check_credentials ()
{
    if [[ -z "$CLIENT_ID" || -z "$CLIENT_SECRET" ]]; then
        logMe "ERROR: Client ID or secret is missing." >&2
        return 1
    fi

    logMe "Valid credentials passed."
    return 0
}

function Jamf_check_connection ()
{
    # PURPOSE: Function to check connectivity to the Jamf Pro server
    # RETURN: None
    # EXPECTED: None

    if ! /usr/local/bin/jamf -checkjssconnection -retry 5; then
        logMe "Error: JSS connection not active."
        return 1
    fi
    logMe "JSS connection active!"
    return 0
}

function Jamf_get_server ()
{
    if [[ -z "$JAMF_SERVER" ]]; then
        if ! JAMF_SERVER=$(/usr/bin/defaults read /Library/Preferences/com.jamfsoftware.jamf.plist jss_url 2>/dev/null); then
            logMe "ERROR: Unable to read the Jamf Pro URL."
            return 1
        fi

        logMe "No server passed in, defaulting to: ${JAMF_SERVER}"
    fi

    JAMF_SERVER="${JAMF_SERVER#"${JAMF_SERVER%%[![:space:]]*}"}"
    JAMF_SERVER="${JAMF_SERVER%"${JAMF_SERVER##*[![:space:]]}"}"

    if [[ -z "$JAMF_SERVER" ]]; then
        logMe "ERROR: The Jamf Pro server URL is empty."
        return 1
    fi

    case "${JAMF_SERVER%%:*}" in
        http|https)
            ;;
        *)
            logMe "ERROR: The Jamf Pro server URL is invalid: ${JAMF_SERVER}"
            return 1
            ;;
    esac

    jamfpro_url="${JAMF_SERVER%/}"
    logMe "Jamf Pro server is: ${jamfpro_url}"
    return 0
}

function Jamf_get_classic_api_token ()
{
    local responseFile
    local http_status
    local curl_status
    local token

    responseFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.token.XXXXX") || {
        logMe "ERROR: Unable to create Classic token response file" >&2
        return 1
    }

    {
        http_status=$(curl -sS -L -o "$responseFile" -w '%{http_code}' -X POST -u "${CLIENT_ID}:${CLIENT_SECRET}" -H "Accept: application/json" "${jamfpro_url}/api/v1/auth/token")
        curl_status=$?

        if (( curl_status != 0 )); then
            logMe "ERROR: Classic token request failed, curl exit ${curl_status}" >&2
            return 1
        fi

        if [[ "$http_status" != "200" ]]; then
            logMe "ERROR: Classic token request returned HTTP ${http_status}" >&2
            return 1
        fi

        if ! jq -e . "$responseFile" >/dev/null 2>&1; then
            logMe "ERROR: Classic token response was not valid JSON" >&2
            return 1
        fi

        if ! token=$(jq -er '.token | strings | select(length > 0)' "$responseFile"); then
            logMe "ERROR: Classic response did not contain a bearer token" >&2
            return 1
        fi

        api_token="$token"
        logMe "Classic bearer token successfully obtained."
        return 0

    } always {
        rm -f -- "$responseFile"
    }
}

function Jamf_validate_token () 
{
     # Verify that API authentication is using a valid token by running an API command
     # which displays the authorization details associated with the current API user. 
     # The API call will only return the HTTP status code.

    local http_status
    http_status=$(curl -sS --write-out '%{http_code}' --output /dev/null --request GET --header "Authorization: Bearer ${api_token}" "${jamfpro_url}/api/v1/auth") || return 1
    [[ "$http_status" == "200" ]]
}

function Jamf_ensure_valid_token ()
{
   Jamf_validate_token && return 0

   logMe "Jamf token is invalid or expired. Requesting a new token."

    case "$JAMF_TOKEN" in
        new)
            Jamf_get_access_token
            ;;
        classic)
            Jamf_get_classic_api_token
            ;;
        *)
            logMe "ERROR: Unknown Jamf authentication mode: ${JAMF_TOKEN}"
            return 1
            ;;
    esac
}

function Jamf_get_access_token ()
{
    local responseFile
    local http_status
    local curl_status
    local token

    responseFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.token.XXXXX") || {
        logMe "ERROR: Unable to create OAuth response file" >&2
        return 1
    }

    {
        http_status=$(curl -s -S -L -o "$responseFile" -w '%{http_code}' -X POST -H "Content-Type: application/x-www-form-urlencoded" \
            --data-urlencode "client_id=${CLIENT_ID}" --data-urlencode "grant_type=client_credentials" --data-urlencode "client_secret=${CLIENT_SECRET}" "${jamfpro_url}/api/oauth/token")

        curl_status=$?

        if (( curl_status != 0 )); then
            logMe "ERROR: OAuth token request failed, curl exit ${curl_status}" >&2
            return 1
        fi

        if [[ "$http_status" != "200" ]]; then
            logMe "ERROR: OAuth token request returned HTTP ${http_status}" >&2
            return 1
        fi

        if ! jq -e . "$responseFile" >/dev/null 2>&1; then
            logMe "ERROR: OAuth token response was not valid JSON" >&2
            return 1
        fi

        if ! token=$(jq -er '.access_token | strings | select(length > 0)' "$responseFile"); then
            logMe "ERROR: OAuth response did not contain an access token" >&2
            return 1
        fi

        api_token="$token"
        logMe "OAuth access token successfully obtained."
        return 0
    } always {
        rm -f -- "$responseFile"
    }
}

function Jamf_get_platform_access_token ()
{
    local responseFile
    local http_status
    local curl_status
    local -a curlArgs

    [[ -n "$PLATFORM_CLIENT_ID" &&
       -n "$PLATFORM_CLIENT_SECRET" ]] || {
        logMe "ERROR: Missing Platform API credentials."
        return 1
    }

    responseFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.platform.XXXXX") || return 1

    chmod 600 "$responseFile" || {
        rm -f "$responseFile"
        return 1
    }


    Jamf_build_curl_args "$responseFile"
    curlArgs=("${CURL_ARGS[@]}")

    curlArgs+=(
        --write-out '%{http_code}'
        --request POST
        --header "Content-Type: application/x-www-form-urlencoded"
        --data-urlencode "grant_type=client_credentials"
        --data-urlencode "client_id=${PLATFORM_CLIENT_ID}"
        --data-urlencode "client_secret=${PLATFORM_CLIENT_SECRET}"
    )

    http_status=$(/usr/bin/curl "${curlArgs[@]}" "${PLATFORM_BASE_URL}/auth/token")

    curl_status=$?

    if (( curl_status != 0 )) || [[ "$http_status" != "200" ]]; then
        logMe "ERROR: Platform authentication failed. HTTP ${http_status}"
        rm -f "$responseFile"
        return 1
    fi

    platform_api_token=$(/usr/bin/jq -er '.access_token | strings | select(length > 0)' "$responseFile")
    local result=$?
    rm -f "$responseFile"

    if (( result != 0 )); then
        logMe "ERROR: Invalid Platform API token response."
        return 1
    fi

    logMe "SUCCESS: Platform API authentication completed."
    return 0
}

function JAMF_get_platform_bp ()
{
    local path="$1"
    local out="$2"
    local http_status=""
    local curl_status=0
    local attempt=1
    local max_attempts=3
    local retry_delay=0
    local retry_after=""
    local headers_file="${out}.headers"
    local -a curlArgs

    [[ -n "$platform_api_token" ]] || {
        logMe "ERROR: Platform API token is unavailable."
        return 1
    }

    [[ -n "$PLATFORM_ENVIRONMENT_ID" ]] || {
        logMe "ERROR: Platform environment ID is missing."
        return 1
    }

    while (( attempt <= max_attempts )); do

        : > "$headers_file" || return 1

        Jamf_build_curl_args "$out"
        curlArgs=("${CURL_ARGS[@]}")

        curlArgs+=(
            --max-time 60
            --dump-header "$headers_file"
            --write-out '%{http_code}'
            --header "Authorization: Bearer ${platform_api_token}"
            --header "X-Environment-Id: ${PLATFORM_ENVIRONMENT_ID}"
            --header "Accept: application/json"
        )

        http_status=$(/usr/bin/curl "${curlArgs[@]}" "${PLATFORM_BASE_URL}${path}")
        curl_status=$?

        if (( curl_status != 0 )); then
            logMe "ERROR: Blueprint API request failed: ${path} (curl ${curl_status})"
            return 1
        fi

        if [[ "$http_status" == "200" ]]; then
            if ! /usr/bin/jq empty "$out" 2>/dev/null; then
                logMe "ERROR: Invalid JSON returned by ${path}"
                return 1
            fi

            return 0
        fi

        if [[ "$http_status" == "429" ]]; then

            if (( attempt >= max_attempts )); then
                logMe "ERROR: Blueprint API returned HTTP 429 after ${max_attempts} attempts."
                return 1
            fi

            retry_delay=$(( 5 * (2 ** (attempt - 1)) ))

            retry_after=$(/usr/bin/awk '
                tolower($1) == "retry-after:" {
                    gsub("\r", "", $2)
                    print $2
                    exit
                }
            ' "$headers_file")

            if [[ "$retry_after" == <-> ]]; then
                retry_delay="$retry_after"
            fi

            (( retry_delay > 60 )) && retry_delay=60
            logMe "WARNING: Blueprint API throttled. Retrying in ${retry_delay}s."
            /bin/sleep "$retry_delay"
            (( attempt++ ))
            continue
        fi

        logMe "ERROR: Blueprint API returned HTTP ${http_status}: ${path}"
        return 1

    done

    return 1
}

function Jamf_invalidate_token ()
{
    local returnval
    local curl_status

    if [[ -z "$api_token" ]]; then
        logMe "INFO: No Jamf token is available to invalidate."
        return 0
    fi
    returnval=$(curl -sS -o /dev/null -w "%{http_code}" -H "Authorization: Bearer ${api_token}" -X POST "${jamfpro_url}/api/v1/auth/invalidate-token")
    curl_status=$?

    if (( curl_status != 0 )); then
        logMe "ERROR: Token invalidation failed, curl exit ${curl_status}" >&2
        api_token=""
        return 1
    fi

    case "$returnval" in
        204)
            logMe "Token successfully invalidated"
            ;;

        401)
            logMe "Token already invalid"
            ;;

        *)
            logMe "ERROR: Unexpected token invalidation response: HTTP ${returnval}" >&2
            api_token=""
            return 1
            ;;
    esac

    api_token=""
    return 0
}

function Jamf_retrieve_data_blob ()
{
    local endpoint="$1"
    local format="${2:-xml}"
    local jq_filter="${3:-}"
    local responseFile
    local http_status
    local curl_status
    local curlArgs

    responseFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.response.XXXXX") || {
        logMe "ERROR: Unable to create temporary response file" >&2
        return 1
    }

    Jamf_build_curl_args "$responseFile"
    curlArgs=("${CURL_ARGS[@]}")
    curlArgs+=(
        --write-out "%{http_code}"
        --header "Accept: application/json"
        --header "Authorization: Bearer ${api_token}"
    )

    {
        http_status=$(curl "${curlArgs[@]}" "${jamfpro_url%/}/${endpoint}")
        curl_status=$?

        if (( curl_status != 0 )); then
            logMe "ERROR: curl failed retrieving ${endpoint}, exit code ${curl_status}" >&2
            return 1
        fi

        case "$http_status" in
            200)
                if [[ "$format" == "json" ]]; then
                    if ! jq -e . "$responseFile" >/dev/null 2>&1; then
                        logMe "ERROR: Invalid JSON returned by ${endpoint}" >&2
                        cat "$responseFile" >&2
                        return 1
                    fi

                    if [[ -n "$jq_filter" ]]; then
                        if ! jq "$jq_filter" "$responseFile"; then
                            logMe "ERROR: Unable to apply jq filter to ${endpoint}: ${jq_filter}" >&2
                            return 1
                        fi
                    else
                        cat "$responseFile"
                    fi
                else
                    cat "$responseFile"
                fi
                ;;

            401)
                logMe "ERROR: Authentication failed retrieving ${endpoint}, HTTP 401" >&2
                cat "$responseFile" >&2
                return 1
                ;;

            403)
                logMe "ERROR: Insufficient privilege retrieving ${endpoint}, HTTP 403" >&2
                cat "$responseFile" >&2
                return 1
                ;;

            404)
                logMe "ERROR: Resource not found: ${endpoint}, HTTP 404" >&2
                cat "$responseFile" >&2
                return 1
                ;;

            *)
                logMe "ERROR: Unexpected Jamf response for ${endpoint}, HTTP ${http_status}" >&2
                cat "$responseFile" >&2
                return 1
                ;;
        esac
    } always {
        rm -f -- "$responseFile"
        }
}

function Jamf_get_bulk_inventory_record ()
{
    local results
    local results_count
    local responseFile
    local http_status
    local curl_status
    local inventory_lines
    local inventory_line
    local JAMF_API_KEY="api/v4/computers-inventory"
    local page=0
    local first_item=true
    local -a curlArgs

    "$SW_DIALOG" --notification --style banner --identifier "inventory" --title "Retrieving Jamf Inventory Records" --message "Please be patient" --button1text "Dismiss" >/dev/null 2>&1

    printf '[\n' > "$TMP_FILE_STORAGE" || {
        logMe "ERROR: Unable to initialize inventory storage file" >&2
        return 1
    }

    while :; do
        responseFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.inventory.XXXXX") || {
            logMe "ERROR: Unable to create inventory response file" >&2
            return 1
        }

    Jamf_build_curl_args "$responseFile"
    curlArgs=("${CURL_ARGS[@]}")
    curlArgs+=(
        --write-out "%{http_code}"
        --header "Accept: application/json"
        --header "Authorization: Bearer ${api_token}"
    )

    {
        http_status=$(curl "${curlArgs[@]}" "${jamfpro_url}/${JAMF_API_KEY}?page=${page}&page-size=${JAMF_INVENTORY_PAGE_SIZE}")
        curl_status=$?

            if (( curl_status != 0 )); then
                logMe "ERROR: Inventory page ${page} failed, curl exit ${curl_status}" >&2
                return 1
            fi

            if [[ "$http_status" != "200" ]]; then
                logMe "ERROR: Inventory page ${page} returned HTTP ${http_status}" >&2
                cat "$responseFile" >&2
                return 1
            fi

            if ! jq -e '.results | arrays' "$responseFile" >/dev/null 2>&1; then
                logMe "ERROR: Invalid inventory response on page ${page}" >&2
                return 1
            fi

            results=$(<"$responseFile")
        } always {
            rm -f -- "$responseFile"
        }

        if ! results_count=$(jq -er '.results | arrays | length' <<< "$results"); then
            logMe "ERROR: Unable to count inventory page ${page}"
            return 1
        fi

        (( results_count == 0 )) && break

        if ! inventory_lines=$(jq -c '.results[] | {id: .id, name: .general.name, managementId: .general.managementId}' <<< "$results"); then
            logMe "ERROR: Unable to parse inventory records on page ${page}" >&2
            return 1
        fi

        for inventory_line in "${(@f)inventory_lines}"; do
            [[ -z "$inventory_line" ]] && continue

            if [[ "$first_item" == true ]]; then
                printf '  %s\n' "$inventory_line" >> "$TMP_FILE_STORAGE"
                first_item=false
            else
                printf '  ,%s\n' "$inventory_line" >> "$TMP_FILE_STORAGE"
            fi
        done

        (( page++ ))
    done

    printf ']\n' >> "$TMP_FILE_STORAGE"

    if ! jq -e 'arrays' "$TMP_FILE_STORAGE" >/dev/null 2>&1; then
        logMe "ERROR: Constructed inventory data is not valid JSON" >&2
        return 1
    fi

    cat "$TMP_FILE_STORAGE"
}

function Jamf_get_deviceID ()
{
    local search_type="$1"
    local search_value="$2"
    local jq_filter="$3"
    local type
    local responseFile
    local http_status
    local curl_status
    local curlArgs
    local total
    local id

    case "$search_type" in
        "Hostname")         type="general.name" ;;
        "Serial Number")    type="hardware.serialNumber" ;;
        *)
            display_failure_message "Unsupported search type: ${search_type}"
            logMe "ERROR: Unsupported device search type: ${search_type}" >&2
            return 1
            ;;
    esac

    if [[ -z "$search_value" ]]; then
        display_failure_message "A device name or serial number was not provided."
        return 1
    fi

    responseFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.device.XXXXX") || {
        logMe "ERROR: Unable to create device lookup response file" >&2
        return 1
        }

    local escaped_search_value

    escaped_search_value="${search_value//\\/\\\\}"
    escaped_search_value="${escaped_search_value//\'/\\\'}"

    Jamf_build_curl_args "$responseFile"
    curlArgs=("${CURL_ARGS[@]}")
    curlArgs+=(
        --write-out "%{http_code}"
        --get
        --header "Accept: application/json"
        --header "Authorization: Bearer ${api_token}"
        --data-urlencode "section=GENERAL"
        --data-urlencode "filter=${type}=='${escaped_search_value}'"
    )

    {
        http_status=$(curl "${curlArgs[@]}"  "${jamfpro_url%/}/api/v3/computers-inventory")
        curl_status=$?

        if (( curl_status != 0 )); then
            logMe "ERROR: Device lookup failed, curl exit ${curl_status}" >&2
            display_failure_message "Failed to contact Jamf Pro."
            return 1
        fi

        case "$http_status" in
            200)
                ;;

            400)
                logMe "ERROR: Jamf rejected the device lookup filter, HTTP 400" >&2
                cat "$responseFile" >&2
                display_failure_message "Jamf rejected the device search criteria."
                return 1
                ;;

            401)
                logMe "ERROR: Device lookup authentication failed, HTTP 401" >&2
                display_failure_message "Jamf authentication failed."
                return 1
                ;;

            403)
                logMe "ERROR: Insufficient privilege for device lookup, HTTP 403" >&2
                display_failure_message "The API client cannot read computer inventory."
                return 1
                ;;

            *)
                logMe "ERROR: Device lookup returned HTTP ${http_status}" >&2
                cat "$responseFile" >&2
                display_failure_message "Jamf returned HTTP ${http_status}."
                return 1
                ;;
        esac

        if ! jq -e '(.totalCount | numbers) and (.results | arrays)' "$responseFile" >/dev/null 2>&1; then
            logMe "ERROR: Invalid device lookup JSON structure" >&2
            display_failure_message "Jamf returned an invalid inventory response."
            return 1
        fi

        if ! total=$(jq -er '.totalCount' "$responseFile"); then
            logMe "ERROR: Unable to read totalCount from device lookup" >&2
            display_failure_message "Unable to parse the Jamf inventory response."
            return 1
        fi

        if (( total == 0 )); then
            logMe "INFO: No inventory record found for ${search_value}"
            display_failure_message "Inventory record '${search_value}' was not found."
            return 1
        fi

        if (( total > 1 )); then
            logMe "ERROR: Multiple inventory records matched ${search_value}" >&2
            display_failure_message "More than one inventory record matched '${search_value}'."
            return 1
        fi

        if ! id=$(jq -er "$jq_filter // empty" "$responseFile"); then
            logMe "ERROR: Matching device did not contain a management ID" >&2
            display_failure_message "The matching inventory record did not contain a management ID."
            return 1
        fi

        if [[ -z "$id" || "$id" == "null" ]]; then
            logMe "ERROR: Empty management ID returned for ${search_value}" >&2
            display_failure_message "The matching inventory record did not contain a management ID."
            return 1
        fi

        printf '%s\n' "$id"
        return 0

    } always {rm -f -- "$responseFile"
    }
}

function Jamf_get_DDM_info ()
{
    # PURPOSE: Retrieve DDM status items using the management ID.
    # RETURN:
    #   0 and JSON on stdout when successful
    #   1 on API, HTTP, or transport failure
    # PARMS:
    #   $1 - Management ID

    local management_id="$1"
    local responseFile
    local http_status
    local curl_status
    local curlArgs

    responseFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.response.XXXXX") || {
        logMe "ERROR: Unable to create temporary DDM response file" >&2
        return 1
    }

    Jamf_build_curl_args "$responseFile"
        curlArgs=("${CURL_ARGS[@]}")
        curlArgs+=(
            --write-out "%{http_code}"
            --header "Accept: application/json"
            --header "Authorization: Bearer ${api_token}"
    )

    {
        http_status=$(curl "${curlArgs[@]}" "${jamfpro_url%/}/api/v1/ddm/${management_id}/status-items")
        curl_status=$?

        if (( curl_status != 0 )); then
            logMe "ERROR: curl failed retrieving DDM data for management ID ${management_id}, exit code ${curl_status}" >&2
            return 1
        fi

        case "$http_status" in
            200)
                if ! jq -e . "$responseFile" >/dev/null 2>&1; then
                    logMe "ERROR: Jamf returned invalid JSON for management ID ${management_id}" >&2
                    cat "$responseFile" >&2
                    return 1
                fi

                cat "$responseFile"
                return 0
                ;;

            401)
                logMe "ERROR: Jamf authentication failed retrieving DDM data, HTTP 401" >&2
                cat "$responseFile" >&2
                return 41
                ;;

            403)
                logMe "ERROR: Insufficient privilege to retrieve DDM data, HTTP 403" >&2
                cat "$responseFile" >&2
                return 43
                ;;

            404)
                printf 'INFO: DDM %s not found. Is DDM enabled on that Mac?\n' "$management_id" >&2
                return 44
                ;;

            *)
                logMe "ERROR: Unexpected Jamf response, HTTP ${http_status}" >&2
                cat "$responseFile" >&2
                return 1
                ;;
        esac
        } always {
           rm -f "$responseFile"
        }
}

function Jamf_force_ddm_sync ()
{
    # PURPOSE: Request a DDM status sync for a management ID.
    # RETURN:
    #   0 for HTTP 204
    #   1 for transport or HTTP failure
    # PARMS:
    #   $1 - Management ID

    local management_id="$1"
    local responseFile
    local http_status
    local curl_status
    local curlArgs

    responseFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.response.XXXXX") || {
        logMe "ERROR: Unable to create temporary DDM sync response file" >&2
        return 1
    }

    Jamf_build_curl_args "$responseFile"
        curlArgs=("${CURL_ARGS[@]}")
        curlArgs+=(
            --write-out "%{http_code}"
            --header "accept: */*"
             -X 'POST' 
            --header "Authorization: Bearer ${api_token}"
    )

    {
        http_status=$(curl "${curlArgs[@]}" "${jamfpro_url%/}/api/v1/ddm/${management_id}/sync" -d '')
        curl_status=$?

        if (( curl_status != 0 )); then
            logMe "ERROR: curl failed sending DDM sync for management ID ${management_id}, exit code ${curl_status}" >&2
            return 1
        fi

        case "$http_status" in
            204)
                logMe "DDM sync successfully requested for management ID ${management_id}"
                return 0
                ;;

            400)
                logMe "ERROR: Jamf rejected the DDM sync request, HTTP 400" >&2
                cat "$responseFile" >&2
                return 1
                ;;

            401)
                logMe "ERROR: Jamf authentication failed sending DDM sync, HTTP 401" >&2
                cat "$responseFile" >&2
                return 1
                ;;

            403)
                logMe "ERROR: Insufficient privilege to send DDM sync, HTTP 403" >&2
                cat "$responseFile" >&2
                return 1
                ;;

            404)
                logMe "ERROR: DDM client ${management_id} was not found, HTTP 404" >&2
                return 1
                ;;

            500)
                logMe "ERROR: Jamf server error sending DDM sync, HTTP 500" >&2
                cat "$responseFile" >&2
                return 1
                ;;

            *)
                logMe "ERROR: Unexpected Jamf DDM sync response, HTTP ${http_status}" >&2
                cat "$responseFile" >&2
                return 1
                ;;
        esac
    } always {
        rm -f "$responseFile"
    }
}

function Jamf_retrieve_ddm_blueprint_statuses ()
{
    local json="$1"
    local value_str
    local blueprintID
    local record
    local records

    DDMBlueprintSuccess=()
    DDMBlueprintInactive=()
    DDMBlueprintInvalid=()
    DDMBlueprintFailed=()

    if ! jq -e . >/dev/null 2>&1 <<< "$json"; then
        logMe "WARNING: Invalid JSON while parsing Blueprint statuses" >&2
        return 1
    fi

    if ! value_str=$(jq -r '.value // empty' <<< "$json"); then
        logMe "WARNING: Unable to extract Blueprint configuration value" >&2
        return 1
    fi

    [[ -n "$value_str" ]] || return 0

    records=$(printf '%s' "$value_str" | tr '{}' '\n')

    for record in "${(@f)records}"; do
        [[ -z "$record" ]] && continue

        blueprintID=$(printf '%s\n' "$record" | grep -Eo '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}' | head -n 1)

        [[ -z "$blueprintID" ]] && continue
        blueprintID="${blueprintID:l}"

        [[ "$record" == *"status=failed"* ]] && DDMBlueprintFailed+=("$blueprintID")
        [[ "$record" == *"valid=invalid"* ]] && DDMBlueprintInvalid+=("$blueprintID")
        [[ "$record" == *"active=true"* ]] && DDMBlueprintSuccess+=("$blueprintID")
        if [[ "$record" == *"active=false"* ]] || [[ "$record" == *"valid=unknown"* ]]; then
            DDMBlueprintInactive+=("$blueprintID")
        fi
    done

    return 0
}

function Jamf_retrieve_ddm_softwareupdate_info ()
{
    local input_json="$1"
    local results

    DDMSoftwareUpdateActive=()

    if ! jq -e . >/dev/null 2>&1 <<< "$input_json"; then
        logMe "WARNING: Invalid DDM JSON while parsing software update information" >&2
        return 1
    fi

    if ! results=$(jq -r '[.statusItems[]?
            | select(
                (.key | type == "string")
                and (.key | startswith("softwareupdate.pending-version."))
                and (.value != null)
            )
            | (.key | ltrimstr("softwareupdate.pending-version."))
                + ":"
                + (.value | tostring)
        ]
        +
        [
            .statusItems[]?
            | select(
                (.key | type == "string")
                and (.key | startswith("softwareupdate.install-"))
                and (.value != null)
            )
            | (.value | tostring)
        ]
        | join("\n")' <<< "$input_json"); then
        logMe "WARNING: Unable to parse DDM software update information" >&2
        return 1
    fi

    [[ -n "$results" ]] && DDMSoftwareUpdateActive=("${(@f)results}")

    return 0
}

function Jamf_retrieve_ddm_softwareupdate_failures ()
{
    # PURPOSE: Extract the Software Updates failures from the system
    local input_json="$1"
    local results

    DDMSoftwareUpdateFailures=()

    if ! jq -e . >/dev/null 2>&1 <<< "$input_json"; then
        logMe "WARNING: Invalid DDM JSON while parsing software update failures" >&2
        return 1
    fi

    if ! results=$(jq -r '.statusItems[]? | select((.key | type == "string") and (.key | startswith("softwareupdate.failure-reason.")) and (.value != null))
        | "\(.key | ltrimstr("softwareupdate.failure-reason.")):\(.value)"' <<< "$input_json"); then
        logMe "WARNING: Unable to parse DDM software update failures" >&2
        return 1
    fi

    [[ -n "$results" ]] && DDMSoftwareUpdateFailures=("${(@f)results}")
    return 0
}

function Jamf_retrieve_ddm_blueprint_invalid_reason ()
{
    local json="$1"
    local value_str
    local results

    DDMBlueprintInvalidReason=()

    if ! jq -e . >/dev/null 2>&1 <<< "$json"; then
        logMe "WARNING: Invalid JSON while parsing Blueprint invalid reasons" >&2
        return 1
    fi

    if ! value_str=$(jq -r '.value // empty' <<< "$json"); then
        logMe "WARNING: Unable to extract Blueprint configuration value" >&2
        return 1
    fi

    [[ -n "$value_str" ]] || return 0

    results=$(printf '%s\n' "$value_str" | tr '{}' '\n' | sed -nE 's/.*Error=([^}]+).*/\1/p')
    [[ -n "$results" ]] && DDMBlueprintInvalidReason=("${(@f)results}")
    return 0
}

function show_blueprint_condition_misses()
{
    # PURPOSE:
    #   Display Blueprint condition activations whose predicates evaluated false.
    #
    # USAGE:
    #   show_blueprint_condition_misses "$json"
    #   show_blueprint_condition_misses /path/to/ddm-status.json
    #   curl ... | show_blueprint_condition_misses
    #
    # RETURN CODES:
    #   0 = One or more false condition evaluations found
    #   1 = No false condition evaluations found
    #   2 = Invalid input, missing dependency, or parsing failure

    emulate -L zsh
    setopt pipefail

    local input=""
    local activation_data=""
    local parsed_output=""

    # Accept:
    #   1. A JSON file
    #   2. A JSON string
    #   3. JSON through stdin
    if (( $# > 0 )); then
        if [[ -f "$1" ]]; then
            input="$(<"$1")"
        else
            input="$1"
        fi
    elif [[ ! -t 0 ]]; then
        input="$(cat)"
    else
        print -u2 -- "ERROR: No JSON input was provided."
        return 2
    fi

    if [[ -z "$input" ]]; then
        print -u2 -- "ERROR: JSON input is empty."
        return 2
    fi

    # Confirm the outer API response is valid JSON.
    if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
        print -u2 -- "ERROR: The supplied DDM status response is not valid JSON."
        print -u2 -- "Ensure the value comes directly from the API and does not contain HTML formatting."
        return 2
    fi

    # Extract only the activation status string.
    activation_data="$(printf '%s' "$input" | jq -er 'first(.statusItems[]?| select(.key == "management.declarations.activations")| .value) // empty' 2>/dev/null)"

    if [[ -z "$activation_data" ]]; then
        print -u2 -- "ERROR: management.declarations.activations was not found or contained no value."
        return 2
    fi

    # Parse false Info.Predicate activation records.
    #
    # Output fields:
    #   Blueprint UUID
    #   Section
    #   Condition
    #   Activation
    #   Predicate
    parsed_output="$(
        printf '%s' "$activation_data" |
            perl -0777 -ne '
                while (
                    /
                        \{
                            reasons=\[
                                \{
                                    details=\{
                                        Identifier=(Blueprint_[^,]+),
                                        \s*ServerToken=[^,]+,
                                        \s*Predicate=(.*?)
                                    \},
                                    \s*description=.*?
                                    evaluated\ to\ false\.
                                    ,\s*code=Info\.Predicate
                                \}
                            \],
                            \s*active=false,
                            \s*identifier=(Blueprint_[^,]+),
                            \s*valid=([^,}]+)
                        \}
                    /gsx
                ) {
                    my $detail_identifier = $1;
                    my $predicate         = $2;
                    my $identifier        = $3;

                    $identifier =~
                        /^Blueprint_([0-9a-fA-F-]+)_s([0-9]+)_c([0-9]+)_sys_act([0-9]+)$/;

                    my $blueprint_uuid = defined $1 ? $1 : "Unknown";
                    my $section        = defined $2 ? $2 : "Unknown";
                    my $condition      = defined $3 ? $3 : "Unknown";
                    my $activation     = defined $4 ? $4 : "Unknown";

                    $predicate =~ s/\s+/ /g;
                    $predicate =~ s/^\s+|\s+$//g;

                    print join(
                        "\t",
                        $blueprint_uuid,
                        $section,
                        $condition,
                        $activation,
                        $predicate
                    ), "\n";
                }
            '
    )"

    if [[ -z "$parsed_output" ]]; then
        print -- "No Blueprint predicates evaluated to false."
        return 1
    fi

    print -- "Blueprint predicates evaluated to false:"
    print
    printf '%-38s  %-7s  %-9s  %-10s  %s\n' "BLUEPRINT UUID" "SECTION" "CONDITION" "ACTIVATION" "PREDICATE"
    printf '%-38s  %-7s  %-9s  %-10s  %s\n' "------------------------------------" "-------" "---------" "----------" "---------"

    while IFS=$'\t' read -r \
        blueprint_uuid section condition activation predicate
    do
        printf '%-38s  %-7s  %-9s  %-10s  %s\n' "$blueprint_uuid" "$section" "$condition" "$activation" "$predicate"
    done <<< "$parsed_output"

    print
    print -- "Unique Blueprints that had at least one false predicate:"

    printf '%s\n' "$parsed_output" | cut -f1 | sort -u |
    while IFS= read -r blueprint_uuid; do
        print -- "  ${blueprint_uuid}"
    done

    return 0
}

function Jamf_retrieve_ddm_keys ()
{
    local input_json="$1"
    local requested_key="$2"

    if [[ -z "$input_json" || -z "$requested_key" ]]; then
        logMe "ERROR: Missing input JSON or requested DDM key" >&2
        return 1
    fi

    if ! jq -e . >/dev/null 2>&1 <<< "$input_json"; then
        logMe "ERROR: Invalid DDM JSON while retrieving key: ${requested_key}" >&2
        return 1
    fi

    if ! jq -c --arg requested_key "$requested_key" '.statusItems[]? | select(.key == $requested_key)' <<< "$input_json"; then
        logMe "ERROR: Unable to retrieve DDM key: ${requested_key}" >&2
        return 1
    fi

    return 0
}

function Jamf_which_self_service ()
{
    # PURPOSE: Function to see which Self service to use (SS / SS+)
    # RETURN: None
    # EXPECTED: None
    local retval=$(defaults read /Library/Preferences/com.jamfsoftware.jamf.plist self_service_app_path 2>&1)
    [[ $retval == *"does not exist"* || -z $retval ]] && retval=$(defaults read /Library/Preferences/com.jamfsoftware.jamf.plist self_service_plus_path)
    printf '%s\n' "$retval"
}

function Jamf_populate_blueprint_crossref ()
{
    local endpoint="/blueprints/v1/blueprints"
    local page=0
    local page_size=100
    local total=0
    local retrieved=0
    local page_count=0
    local http_status
    local curl_status
    local responseFile
    local outputFile
    local csv_data

    [[ "$PLATFORM_REGION" == (us|eu|apac) ]] || {
        logMe "ERROR: Invalid Platform API region."
        return 1
    }

    [[ -n "$PLATFORM_ENVIRONMENT_ID" ]] || {
        logMe "ERROR: Missing Platform environment ID."
        return 1
    }

    Jamf_get_platform_access_token || return 1

    responseFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.bpresponse.XXXXX") || return 1
    outputFile=$(mktemp "/var/tmp/${SCRIPT_NAME}.bpcrossref.XXXXX") || {
        rm -f "$responseFile"
        return 1
    }

    chmod 600 "$responseFile" "$outputFile" || {
        rm -f "$responseFile" "$outputFile"
        return 1
    }

    while true; do

        local -a curlArgs

        Jamf_build_curl_args "$responseFile"
        curlArgs=("${CURL_ARGS[@]}")

        curlArgs+=(
            --write-out '%{http_code}'
            --request GET
            --header "Authorization: Bearer ${platform_api_token}"
            --header "X-Environment-Id: ${PLATFORM_ENVIRONMENT_ID}"
            --header "Accept: application/json"
        )

        http_status=$(/usr/bin/curl "${curlArgs[@]}" "${PLATFORM_BASE_URL}${endpoint}?page=${page}&page-size=${page_size}")
        curl_status=$?

        if (( curl_status != 0 )) || [[ "$http_status" != "200" ]]; then
            logMe "ERROR: Blueprint retrieval failed. HTTP ${http_status}"
            rm -f "$responseFile" "$outputFile"
            platform_api_token=""
            return 1
        fi

        # Validate the complete page before processing.
        if ! /usr/bin/jq -e '
            (.results | type == "array") and
            (.totalCount | type == "number") and
            (.totalCount >= 0) and
            (.totalCount == (.totalCount | floor)) and
            all(.results[];
                (.id | type == "string" and length > 0) and
                (.name | type == "string" and length > 0) and
                (.name | contains("\n") | not) and
                (.name | contains("\r") | not)
            )
        ' "$responseFile" >/dev/null 2>&1; then

            logMe "ERROR: Invalid Blueprint response structure."
            rm -f "$responseFile" "$outputFile"
            platform_api_token=""
            return 1
        fi

        local reported_total
        reported_total=$(/usr/bin/jq -r '.totalCount' "$responseFile")

        if (( page == 0 )); then
            total=$reported_total
        elif (( reported_total != total )); then
            logMe "ERROR: Blueprint inventory changed during pagination."
            rm -f "$responseFile" "$outputFile"
            platform_api_token=""
            return 1
        fi

        page_count=$(/usr/bin/jq -r '.results | length' "$responseFile")

        if (( page_count == 0 && retrieved < total )); then
            logMe "ERROR: Blueprint pagination ended prematurely."
            rm -f "$responseFile" "$outputFile"
            platform_api_token=""
            return 1
        fi

        # Preserve the existing UUID,name cross-reference format.
        if ! /usr/bin/jq -r '.results[] | "\(.id),\(.name)"' "$responseFile" >> "$outputFile"; then
            logMe "ERROR: Unable to generate Blueprint mappings."
            rm -f "$responseFile" "$outputFile"
            platform_api_token=""
            return 1
        fi

        (( retrieved += page_count ))

        logMe "INFO: Retrieved ${retrieved}/${total} Blueprints."
        (( retrieved >= total )) && break
        (( page++ ))
    done

    # Verify the expected number of unique Blueprint IDs.
    local unique_count
    unique_count=$(/usr/bin/awk -F, '{print $1}' "$outputFile" |
        /usr/bin/sort -u |
        /usr/bin/wc -l)

    if (( retrieved != total || unique_count != total || total == 0 )); then
        logMe "ERROR: Blueprint inventory validation failed."
        rm -f "$responseFile" "$outputFile"
        platform_api_token=""
        return 1
    fi

    csv_data=$(cat "$outputFile")
    rm -f "$responseFile" "$outputFile"
    platform_api_token=""

    logMe "SUCCESS: Retrieved ${total} Blueprint mappings."

    printf '%s\n' "$csv_data"
    return 0
}

function Jamf_refresh_blueprint_crossref ()
{
    local crossref_data
    local temp_file

    # Platform API is optional.
    if [[ -z "$PLATFORM_CLIENT_ID" ||
          -z "$PLATFORM_CLIENT_SECRET" ||
          -z "$PLATFORM_ENVIRONMENT_ID" ]]; then

        logMe "INFO: Platform API not configured. Skipping automatic Blueprint refresh."
        return 0
    fi

    logMe "INFO: Automatically refreshing Blueprint cross-reference."

    # Retrieve the complete Blueprint inventory.
    if ! crossref_data=$(Jamf_populate_blueprint_crossref); then
        logMe "WARNING: Unable to refresh Blueprint cross-reference. Existing file preserved."
        return 0
    fi

    # Never replace an existing file with empty results.
    if [[ -z "$crossref_data" ]]; then
        logMe "WARNING: Blueprint API returned no mappings. Existing file preserved."
        return 0
    fi

    # Create a temporary file alongside the destination.
    temp_file=$(mktemp "${DDM_CROSS_REF_FILE}.XXXXXX") || {
        logMe "ERROR: Unable to create temporary cross-reference file."
        return 1
    }

    # Write the retrieved mappings.
    if ! printf '%s\n' "$crossref_data" > "$temp_file"; then
        rm -f "$temp_file"
        logMe "ERROR: Unable to write temporary cross-reference file."
        return 1
    fi

    # Secure ownership and permissions.
    if ! /usr/sbin/chown "$USER_UID" "$temp_file" || ! chmod 600 "$temp_file"; then
        rm -f "$temp_file"
        logMe "ERROR: Unable to secure cross-reference file."
        return 1
    fi

    # Atomically replace the existing file.
    if ! mv -f "$temp_file" "$DDM_CROSS_REF_FILE"; then
        rm -f "$temp_file"
        logMe "ERROR: Unable to update cross-reference file."
        return 1
    fi
    logMe "SUCCESS: Blueprint cross-reference automatically updated."
    return 0
}

###########################
#
# Application functions
#
###########################


function welcomemsg ()
{

    message="${SD_DIALOG_GREETING} ${SD_FIRST_NAME}, "
    message+="Welcome to Jamf DDM Manager.<br><br>"
    message+="Select an option below to view Blueprint deployment "
    message+="statistics, investigate DDM status, scan computer groups, "
    message+="or manage Blueprint configurations.<br><br>"
    message+="Additional options will be available based on your selection."

    helpmessageurl="https://support.apple.com/guide/deployment/intro-to-declarative-device-management-depb1bab77f8/web"
    helpmessage="## About Jamf DDM Manager  v$SCRIPT_VERSION ##<br>"
    helpmessage+="Monitor Blueprint deployments, troubleshoot DDM status, and manage macOS devices through Jamf Pro.<br><br>"
    helpmessage+="**Available Actions**<br><br>"
    helpmessage+="**Blueprint Deployment Dashboard**<br>"
    helpmessage+="Monitor deployment health, filter results, export CSV reports, and compare historical snapshots.<br><br>"
    helpmessage+="**Scan Blueprint ID**<br>"
    helpmessage+="Identify computers with a specific Blueprint and review their deployment states.<br><br>"
    helpmessage+="**View Single System**<br>"
    helpmessage+="Retrieve DDM status, software update information, and Blueprint errors for an individual Mac.<br><br>"
    helpmessage+="**Scan Smart/Static Group**<br>"
    helpmessage+="Review DDM status across computers in a selected Jamf Pro group.<br><br>"
    helpmessage+="**Force Sync Single System**<br>"
    helpmessage+="Request a DDM synchronization for an individual managed Mac.<br><br>"
    helpmessage+="**Manage Cross Reference File**<br>"
    helpmessage+="Maintain Blueprint ID and name mappings, automatically or manually.<br><br>"
    helpmessage+="**API Requirements**<br>"
    helpmessage+="- **Jamf Pro API:** Device inventory, DDM reporting, and synchronization.<br>"
    helpmessage+="- **Jamf Platform API:** Blueprint deployment reporting and automatic Blueprint discovery.<br><br>"
    helpmessage+="**Apple DDM Documentation**<br>"
    helpmessage+="Apple's Declarative Device Management documentation is available through the QR code or this link.<br>"
    helpmessage+="${helpmessageurl}"

    MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --icon "${SD_ICON_FILE}"
        --infobox "${SD_INFO_BOX_MSG}"
        --overlayicon "${OVERLAY_ICON}"
        --iconsize 128
        --infotext "$jamfpro_url"
        --message "$message"
        --messagefont name=Arial,size=17
        --selecttitle "Jamf Management Action:",radio \
        --selectvalues "Blueprint Deployment Dashboard, Scan Blueprint ID, View Single System, Scan Smart/Static Group, Force Sync Single System, Manage Cross Reference File"
        --helpmessage "$helpmessage"
        --helpimage "qr="$helpmessageurl
        --button1text "Continue"
        --button2text "Quit"
        --ontop
        --height 480
        --json
        --moveable
    )

    message=$("$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null )

    buttonpress=$?
    case "$buttonpress" in
        0)
            if ! DDMOption=$(printf '%s' "$message" | plutil -extract SelectedOption raw - 2>/dev/null); then
                logMe "ERROR: Unable to parse the selected DDM action" >&2
                DDMOption="quit"
            fi
            ;;

        2)
            DDMOption="quit"
            ;;

        *)
            logMe "WARNING: Welcome dialog exited with code ${buttonpress}" >&2
            DDMOption="quit"
            ;;
    esac
    logMe "${DDMOption} was chosen"
}

function execute_in_parallel ()
{
    # PURPOSE: Execute items in parallel for faster processing
    local process_type="$1"
    shift

    local -a ids=("$@")
    local -a worker_pids=()
    local ID
    local pid
    local completed_pid
    local numberOfComputers=${#ids[@]}
    local completed_count=0
    local progress=0
    local worker_failures=0

    (( numberOfComputers == 0 )) && return 0

    for ID in "${ids[@]}"; do
        if [[ "$process_type" == "blueprint" ]]; then
            process_blueprint_computer "$ID" &
        else
            process_group_computer "$ID" &
        fi

        worker_pids+=("$!")
        # Record the worker PIDs so we know when everything is done
        if (( ${#worker_pids[@]} >= BACKGROUND_TASKS )); then
            completed_pid="${worker_pids[1]}"

            if ! wait "$completed_pid"; then
                (( worker_failures++ ))
            fi

            worker_pids[1]=()

            (( completed_count++ ))
            progress=$(( completed_count * 100 / numberOfComputers ))

            update_display_list "progress" "" "" "" "Processed ${completed_count} of ${numberOfComputers}" "$progress"
        fi
    done

    # Wait for all of the work PIDs to finish
    for pid in "${worker_pids[@]}"; do
        if ! wait "$pid"; then
            (( worker_failures++ ))
        fi

        (( completed_count++ ))
        progress=$(( completed_count * 100 / numberOfComputers ))

        update_display_list "progress" "" "" "" "Processed ${completed_count} of ${numberOfComputers}" "$progress"
    done

    # If something failed, then record it
    if (( worker_failures > 0 )); then
        logMe "WARNING: ${worker_failures} background worker(s) failed" >&2
        return 1
    fi

    return 0
}

function initialize_csv_file ()
{
    local file="$1"

    if ! : > "$file"; then
        logMe "ERROR: Unable to create CSV file: ${file}" >&2
        return 1
    fi

    if ! /usr/sbin/chown root:wheel "$file"; then
        logMe "ERROR: Unable to set temporary CSV ownership: ${file}" >&2
        return 1
    fi

    if ! chmod 600 "$file"; then
        logMe "ERROR: Unable to secure CSV file: ${file}" >&2
        return 1
    fi

    if ! printf '%s\n' "$CSV_HEADER" > "$file"; then
        logMe "ERROR: Unable to write CSV header: ${file}" >&2
        return 1
    fi

    return 0
}

function csv_escape ()
{
    local value="$1"

    value=${value//$'\r'/ }
    value=${value//$'\n'/\\n}
    value=${value//\"/\"\"}

    printf '"%s"' "$value"
}

function append_csv_row ()
{
    # PURPOSE:
    #   Construct, escape, lock, and append one CSV record.
    #
    # PARAMETERS:
    #   $1  - System name
    #   $2  - Management ID
    #   $3  - Current OS
    #   $4  - Last update
    #   $5  - Status
    #   $6  - Failed Blueprint IDs
    #   $7  - Inactive Blueprint IDs
    #   $8 - Mixed Blueprint IDs
    #   $9 - Inactive reason
    #   $10 - Invalid Blueprint IDs
    #   $11 - Invalid reason
    #   $12 - Software update failures
    #
    # RETURN:
    #   0 - Record written
    #   1 - Lock or write failure

    local attempts=0
    local csv_line

    if (( $# != 12 )); then
        logMe "ERROR: append_csv_row expected 12 fields but received $#" >&2
        return 1
    fi

    csv_line="$(printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s' \
        "$(csv_escape "$1")" \
        "$(csv_escape "$2")" \
        "$(csv_escape "$3")" \
        "$(csv_escape "$4")" \
        "$(csv_escape "$5")" \
        "$(csv_escape "$6")" \
        "$(csv_escape "$7")" \
        "$(csv_escape "$8")" \
        "$(csv_escape "$9")" \
        "$(csv_escape "${10}")" \
        "$(csv_escape "${11}")" \
        "$(csv_escape "${12}")")"

    while ! mkdir "$CSV_LOCK_DIR" 2>/dev/null; do
        sleep 0.02
        (( attempts++ ))

        if (( attempts >= 500 )); then
            logMe "ERROR: Timed out waiting for CSV lock" >&2
            return 1
        fi
    done

    {
        if ! printf '%s\n' "$csv_line" >> "$CSV_OUTPUT"; then
            logMe "ERROR: Unable to append CSV record for: $1" >&2
            return 1
        fi
    } always {
        rmdir "$CSV_LOCK_DIR" 2>/dev/null
    }

    return 0
}

function sanitize_filenames ()
{
    local value="$1"

    value="${value//$'\r'/ }"
    value="${value//$'\n'/ }"
    value="${value//\//-}"
    value="${value//:/-}"
    value="${value//../.}"
    value="${value##[[:space:]]#}"
    value="${value%%[[:space:]]#}"

    [[ -n "$value" ]] || value="Unnamed"

    printf '%s' "${value[1,150]}"
}

function set_file_ownership ()
{
    local file="$1"

    [[ -f "$file" ]] || {
        logMe "ERROR: Output file does not exist: ${file}" >&2
        return 1
    }

    /usr/sbin/chown "$USER_UID" "$file" || {
        logMe "ERROR: Unable to assign ${file} to ${LOGGED_IN_USER}" >&2
        return 1
    }

    chmod 600 "$file" || {
        logMe "ERROR: Unable to secure ${file}" >&2
        return 1
    }

    return 0
}

function get_result_count ()
{
    local -a result_files

    [[ -d "$RESULTS_DIR" ]] || {
        printf '0'
        return 0
    }

    result_files=("$RESULTS_DIR"/*(N))
    printf '%d' "${#result_files[@]}"
}

function reset_result_count ()
{
    local -a result_files

    if [[ ! -d "$RESULTS_DIR" ]]; then
        logMe "ERROR: Results directory is unavailable" >&2
        return 1
    fi

    result_files=("$RESULTS_DIR"/*(N))

    if (( ${#result_files[@]} > 0 )); then
        rm -f -- "${result_files[@]}" || {
            logMe "ERROR: Unable to reset result counter" >&2
            return 1
        }
    fi

    return 0
}

#################################################################
#
# Blueprint Deployment Dashboard
##
#################################################################

function welcomemsg_blueprint_dashboard ()
{
    local reporting_status=0
    logMe "INFO: Blueprint Deployment Dashboard selected."
    if ! initialize_blueprint_deployment; then
        display_failure_message "Unable to initialize Blueprint deployment resources."
        cleanup_blueprint_deployment
        return 1
    fi

    run_blueprint_deployment_dashboard || reporting_status=$?

    if (( reporting_status != 0 )); then
        display_failure_message "Blueprint deployment reporting failed. Check the application log."
    fi

    cleanup_blueprint_deployment

    return "$reporting_status"
}

function run_blueprint_deployment_dashboard ()
{
    local row
    local local_count
    local expected_count

    local count=0
    local processed=0
    local errors=0

    local -a batch=()

    logMe "INFO: Starting Blueprint deployment reporting."

    # Authenticate using the manager's Platform API function.
    if ! Jamf_get_platform_access_token; then
        logMe "ERROR: Platform API authentication failed."
        return 1
    fi

    # Retrieve Blueprint inventory.
    if ! JAMF_get_platform_bp "/blueprints/v1/blueprints" "$BP_TEMP_DIR/list.json"; then
        logMe "ERROR: Unable to retrieve Blueprint inventory."
        return 1
    fi

    # Validate response structure.
    if ! /usr/bin/jq -e '
        type == "object" and
        (.results | type == "array") and
        (.totalCount | type == "number")
    ' "$BP_TEMP_DIR/list.json" >/dev/null
    then
        logMe "ERROR: Unexpected Blueprint inventory response."
        return 1
    fi

    local_count=$(/usr/bin/jq '.results | length' "$BP_TEMP_DIR/list.json")
    expected_count=$(/usr/bin/jq '.totalCount' "$BP_TEMP_DIR/list.json")

    # Keep the original application's pagination safeguard.
    if (( local_count != expected_count )); then
        logMe "ERROR: Received ${local_count}/${expected_count} Blueprints. Pagination is not yet integrated."
        return 1
    fi

    # Select deployed Blueprints.
    if ! /usr/bin/jq -c '.results[] | select(.deploymentState.state == "DEPLOYED")' "$BP_TEMP_DIR/list.json" > "$BP_TEMP_DIR/deployed.jsonl"
    then
        logMe "ERROR: Unable to filter deployed Blueprints."
        return 1
    fi

    count=$(/usr/bin/wc -l < "$BP_TEMP_DIR/deployed.jsonl")
    count="${count//[[:space:]]/}"

    : > "$BP_TEMP_DIR/display.jsonl" || return 1
    # Record the total number of discovered Blueprints.
    local discovered_count="$expected_count"

    logMe "INFO: Discovered ${discovered_count} Blueprints; ${count} are deployed."

    logMe "INFO: Found ${count} deployed Blueprints."
    logMe "INFO: Beginning Blueprint deployment report retrieval."
    # Open the Blueprint Deployment Dashboard.
    if ! show_results; then
        logMe "ERROR: Unable to open Blueprint Deployment Dashboard."
        return 1
    fi

    # Display the inventory totals before report retrieval begins.
    print -r -- "progresstext: Discovered ${discovered_count} Blueprints. Processing ${count} deployed Blueprints." >> "$BP_DIALOG_COMMAND_FILE"
    logMe "INFO: Blueprint Deployment Dashboard opened."

    while IFS= read -r row; do
        batch+=("$row")
        if (( ${#batch[@]} >= BP_MAX_CONCURRENT )); then
            logMe "INFO: Starting parallel batch of ${#batch[@]} Blueprints."
            process_blueprint_batch || return 1
        fi

    done < "$BP_TEMP_DIR/deployed.jsonl"

    if (( ${#batch[@]} > 0 )); then
        logMe "INFO: Processing final batch of ${#batch[@]} Blueprints."
        process_blueprint_batch || return 1
    fi

    logMe "INFO: Blueprint processing completed."
    logMe "INFO: Processed ${processed}/${count} Blueprints with ${errors} errors."

    # Verify that every deployed Blueprint produced a result.
    local result_count
    result_count=$(/usr/bin/jq -s 'length' "$BP_TEMP_DIR/display.jsonl") || return 1

    if (( result_count != count )); then
        logMe "ERROR: Expected ${count} reports, found ${result_count}."
        return 1
    fi

    if (( errors == 0 )); then
        logMe "SUCCESS: All ${count} Blueprint reports retrieved."
    else
        logMe "WARNING: Blueprint reporting completed with ${errors} failed requests."
    fi

    # Save a historical snapshot only when all Blueprint reports succeeded.
    if (( errors == 0 && processed == count )); then

        logMe "INFO: Saving historical Blueprint deployment snapshot."

        if save_blueprint_snapshot; then
            logMe "SUCCESS: Historical Blueprint snapshot completed."
        else
            logMe "WARNING: Historical Blueprint snapshot was not saved."
        fi

    else

        logMe "WARNING: Skipping historical snapshot because ${errors} Blueprint reports failed."

    fi

    REPORT_READY=true

    # Complete the progress indicator.
    print -r -- "progress: complete" >> "$BP_DIALOG_COMMAND_FILE"
    if (( errors == 0 )); then
        print -r -- "progresstext: Successfully retrieved ${processed} of ${count} Blueprint reports." >> "$BP_DIALOG_COMMAND_FILE"
    else
        print -r -- "progresstext: Retrieved $((processed - errors)) of ${count} Blueprint reports. ${errors} failed." >> "$BP_DIALOG_COMMAND_FILE"
    fi

    # Enable dashboard controls.
    print -r -- "button1: enable" >> "$BP_DIALOG_COMMAND_FILE"
    print -r -- "button2: enable" >> "$BP_DIALOG_COMMAND_FILE"

    logMe "INFO: Blueprint dashboard results are ready."

    # Wait until the administrator closes the dashboard.
    local dialog_exit=0

    while true; do

        dialog_exit=0

        wait "$BP_DIALOG_PID" || dialog_exit=$?

        case "$dialog_exit" in

            0)
                logMe "INFO: Blueprint dashboard closed normally."
                break
                ;;

            2)
                logMe "INFO: Export CSV selected."

                if export_blueprint_csv; then
                    logMe "SUCCESS: Blueprint CSV export completed."
                else
                    logMe "ERROR: Blueprint CSV export failed."
                fi

                # Reopen dashboard using existing results.
                logMe "INFO: Reopening Blueprint dashboard."

                REPORT_READY=true

                if ! show_results; then
                    logMe "ERROR: Unable to reopen Blueprint dashboard."
                    return 1
                fi
                ;;

            3)
                logMe "INFO: Blueprint dashboard Options selected."

                local options_status=0

                select_blueprint_filter || options_status=$?

                case "$options_status" in

                    0)
                        logMe "INFO: Blueprint filtering updated."
                        ;;

                    3)
                        logMe "INFO: Opening historical Blueprint comparison."

                        if ! show_blueprint_history; then
                            logMe "WARNING: Historical Blueprint comparison was not completed."
                        fi
                        ;;

                    *)
                        logMe "INFO: Blueprint Options cancelled."
                        ;;

                esac

                REPORT_READY=true

                logMe "INFO: Returning to Blueprint Deployment Dashboard."

                if ! show_results; then
                    logMe "ERROR: Unable to reopen Blueprint dashboard."
                    return 1
                fi
                ;;

            *)
                logMe "WARNING: Blueprint dashboard exited with status ${dialog_exit}."
                break
                ;;

        esac

    done

    return 0
}

function update_blueprint_dialog ()
{
    local dialog_commands

    # Generate the filtered dashboard dataset.
    if ! filter_blueprint_results; then
        logMe "ERROR: Unable to prepare filtered Blueprint results."
        return 1
    fi

    dialog_commands=$(/usr/bin/jq -rs \
        --argjson count "$count" \
        --argjson errors "$errors" \
        --arg filter "$BLUEPRINT_FILTER" \
        --arg search "$BLUEPRINT_SEARCH" '

    # Make Blueprint names safe for SwiftDialog.
    def safe_name:
        gsub("[\r\n\t]"; " ")
        | gsub(","; "，")
        | gsub("  +"; " ");

    # Normalize deployment statistics.
        map(
            . + {
                s: (.success | tonumber?),
                f: (.failed  | tonumber?),
                p: (.pending | tonumber?),
                t: (.total   | tonumber?)
            }
        )

        # Assign health status.
        | map(
            . + {
                health: (
                    if .s == null or
                       .f == null or
                       .p == null or
                       .t == null then
                        "error"
                    elif .f > 0 then
                        "fail"
                    elif .p > 0 then
                        "pending"
                    elif .t > 0 and .s == .t then
                        "success"
                    else
                        "pending"
                    end
                )
            }
        )

        | . as $items

        # Calculate mutually exclusive health totals.
        | {
            failed: (
                [$items[] | select(.health == "fail")] | length
            ),
            pending: (
                [$items[] | select(.health == "pending")] | length
            ),
            successful: (
                [$items[] | select(.health == "success")] | length
            ),
            unknown: (
                [$items[] | select(.health == "error")] | length
            )
        } as $health

        # Sort failures first, highest failure count first.
        | (
            $items
            | sort_by(
                (
                    if .health == "fail" then 0
                    elif .health == "pending" then 1
                    elif .health == "success" then 2
                    else 3
                    end
                ),
                 -(.f // 0),
                (.name | ascii_downcase)
            )
        ) as $sorted

        # Filtering was already performed by filter_blueprint_results().
        | $sorted as $filtered

        # Rebuild the SwiftDialog list.
        | (if ($filtered | length) == 0 then
              "list: clear"
          else
              "list: " + ($filtered | map(.name | safe_name) | join(", "))
          end),

        # Apply native SwiftDialog status indicators.
        (
            $filtered
            | to_entries[]
            | .key as $index
            | .value as $bp

            | (
                if $bp.health == "error" then
                    "Report unavailable"
                elif $bp.health == "fail" then
                    "\($bp.s) of \($bp.t) | \($bp.f) failed"
                elif $bp.health == "pending" then
                    "\($bp.s) of \($bp.t) | \($bp.p) pending"
                else
                    "\($bp.s) of \($bp.t)"
                end

            ) as $statustext

            | "listitem: index: \($index), status: \($bp.health), statustext: \($statustext)"
        ),

        # Build a compact deployment health summary.
        (
            "message: **Blueprint Deployment Health**<br><br>" +

            "**\($filtered | length) Blueprints** | " +
            "**\($health.failed) With Failures** | " +
            "**\($health.pending) Pending** | " +
            "**\($health.successful) Fully Deployed**<br><br>" +

            # Only show filter information when filtering or searching.
            (if $filter != "All Blueprints" or $search != "" then

                "<br><br>**Showing \($filtered | length) of \($count) Blueprints**" +

                (if $filter != "All Blueprints" then
                    " | " + $filter
                else
                    ""
                end) +

                (if $search != "" then
                    " | Search: " + $search
                else
                    ""
                end)

            else
                ""
            end) +

            (if $health.unknown > 0 or $errors > 0 then
                "<br>**Unknown:** \($health.unknown) | **Report Errors:** \($errors)"
            else
                ""
            end)
        )
    ' "$BP_TEMP_DIR/filtered.jsonl") || {
        logMe "ERROR: Unable to build Blueprint deployment health display."
        return 1
    }

    # Send the sorted list and summary to SwiftDialog.
    print -r -- "$dialog_commands" >> "$BP_DIALOG_COMMAND_FILE"

    # Advance the progress indicator.
    print -r -- "progress: $processed" >> "$BP_DIALOG_COMMAND_FILE"

    return 0
}

function select_blueprint_filter ()
{
    local dialog_output
    local dialog_status=0
    local selected_filter
    local selected_search

    logMe "INFO: Opening Blueprint filter options."

    dialog_output=$("$SW_DIALOG" \
        --bannerimage "${SD_BANNER_IMAGE}" \
        --bannertitle "${SD_WINDOW_TITLE}" \
        --icon "${SD_ICON_FILE}" \
        --overlayicon "SF=chart.bar.xaxis,colour=blue" \
        --title "Blueprint Options" \
        --message "Search Blueprints, filter deployment health, or view historical deployment changes." \
        --textfield "Blueprint Name",value="${BLUEPRINT_SEARCH}" \
        --selecttitle "Deployment Health" \
        --selectvalues "All Blueprints,With Failures,Pending,Fully Deployed" \
        --selectdefault "${BLUEPRINT_FILTER}" \
        --infobuttontext "View History" \
        --button1text "Apply" \
        --button2text "Cancel" \
        --width 750 \
        --height 500 \
        --json) || dialog_status=$?

    case "$dialog_status" in

        0)
            # Existing filter/search processing.
            ;;

        3)
            logMe "INFO: Historical Blueprint comparison requested."
            return 3
            ;;

        *)
            logMe "INFO: Blueprint Options cancelled."
            return 1
            ;;

    esac
    selected_filter=$(print -r -- "$dialog_output" | /usr/bin/jq -r '."Deployment Health".selectedValue // "All Blueprints"')
    selected_search=$(print -r -- "$dialog_output" | /usr/bin/jq -r '."Blueprint Name" // ""')
    BLUEPRINT_FILTER="$selected_filter"
    BLUEPRINT_SEARCH="$selected_search"
    logMe "INFO: Blueprint filter: ${BLUEPRINT_FILTER}"
    logMe "INFO: Blueprint search: ${BLUEPRINT_SEARCH}"

    return 0
}

function filter_blueprint_results ()
{
    local source_file="${BP_TEMP_DIR}/display.jsonl"
    local filtered_file="${BP_TEMP_DIR}/filtered.jsonl"

    [[ -f "$source_file" ]] || {
        logMe "ERROR: Blueprint results file missing."
        return 1
    }

    /usr/bin/jq -c \
        --arg filter "$BLUEPRINT_FILTER" \
        --arg search "$BLUEPRINT_SEARCH" '
        select(
            (
                $filter == "All Blueprints"
                or
                ($filter == "With Failures"
                    and ((.failed | tonumber?) // 0) > 0)
                or
                ($filter == "Pending"
                    and ((.failed | tonumber?) // -1) == 0
                    and ((.pending | tonumber?) // 0) > 0)
                or
                ($filter == "Fully Deployed"
                    and ((.failed | tonumber?) // -1) == 0
                    and ((.pending | tonumber?) // -1) == 0
                    and ((.total | tonumber?) // 0) > 0)
            )
            and
            (
                $search == ""
                or
                ((.name // "") | ascii_downcase |
                    contains($search | ascii_downcase))
            )
        )
    ' "$source_file" > "$filtered_file" || {
        logMe "ERROR: Unable to filter Blueprint results."
        return 1
    }

    local filtered_count

    filtered_count=$(/usr/bin/jq -s 'length' "$filtered_file") || return 1

    logMe "INFO: Blueprint filter matched ${filtered_count} records."

    return 0
}

function fetch_blueprint_report ()
{
    local id="$1"
    local output="$2"
    [[ -n "$id" ]] || return 1
    if ! JAMF_get_platform_bp "/blueprints/v1/blueprints/${id}/report" "$output"; then
        return 1
    fi
    # Validate deployment statistics.
    /usr/bin/jq -e '
        (.succeeded | type == "number" and . >= 0 and floor == .) and
        (.failed    | type == "number" and . >= 0 and floor == .) and
        (.pending   | type == "number" and . >= 0 and floor == .)
    ' "$output" >/dev/null 2>&1
}

function process_blueprint_batch ()
{
    local -a pids=()
    local -a ids=()
    local -a names=()
    local -a files=()

    local row id name status_file
    local success failed pending total
    local i pid worker_status

    for row in "${batch[@]}"; do

        id=$(print -r -- "$row" | /usr/bin/jq -r '.id // empty')
        name=$(print -r -- "$row" | /usr/bin/jq -r '.name // "Unnamed Blueprint"')
        ids+=("$id")
        names+=("$name")
        status_file="$BP_TEMP_DIR/status-${#ids}.json"
        files+=("$status_file")

        logMe "INFO: Starting Blueprint request: ${name}"

        (
            fetch_blueprint_report "$id" "$status_file"
        ) &

        pids+=("$!")

    done

    for (( i = 1; i <= ${#pids[@]}; i++ )); do

        pid="${pids[$i]}"
        id="${ids[$i]}"
        name="${names[$i]}"
        status_file="${files[$i]}"

        worker_status=0
        wait "$pid" || worker_status=$?

        success="Unknown"
        failed="Unknown"
        pending="Unknown"
        total="Unknown"

        if (( worker_status == 0 )); then

            success=$(/usr/bin/jq -r '.succeeded' "$status_file")
            failed=$(/usr/bin/jq -r '.failed' "$status_file")
            pending=$(/usr/bin/jq -r '.pending' "$status_file")
            total=$(( success + failed + pending ))
            logMe "SUCCESS: ${name} - ${success} succeeded, ${failed} failed, ${pending} pending, ${total} total."
        else
            (( errors++ ))
            logMe "WARNING: Unable to retrieve deployment statistics for ${name}."
        fi

        /usr/bin/jq -nc \
            --arg id "$id" \
            --arg name "$name" \
            --arg success "$success" \
            --arg failed "$failed" \
            --arg pending "$pending" \
            --arg total "$total" \
            '{
                id:$id,
                name:$name,
                success:$success,
                failed:$failed,
                pending:$pending,
                total:$total
            }' >> "$BP_TEMP_DIR/display.jsonl" || return 1

        (( processed++ ))

        logMe "INFO: Completed ${processed}/${count} Blueprint reports."
        print -r -- "progresstext: Processed ${processed} of ${count} deployed Blueprints." >> "$BP_DIALOG_COMMAND_FILE"

        # Update the live Blueprint dashboard.
        if ! update_blueprint_dialog; then
            logMe "WARNING: Unable to update Blueprint dashboard."
        fi

    done
    batch=()
    return 0
}

function export_blueprint_csv ()
{
    local output_dir
    local output_file
    local timestamp

    logMe "INFO: Exporting Blueprint deployment report."

    if [[ ! -s "$BP_TEMP_DIR/display.jsonl" ]]; then
        logMe "ERROR: No Blueprint deployment results available."
        return 1
    fi

    # Export to the logged-in administrator's Desktop.
    output_dir="${USER_DIR}/Desktop"

    if [[ ! -d "$output_dir" ]]; then
        logMe "ERROR: Export directory does not exist: ${output_dir}"
        return 1
    fi

    timestamp=$(/bin/date '+%Y-%m-%d_%H-%M-%S')

    output_file="${output_dir}/BlueprintDeployments_${timestamp}.csv"

    # Convert deployment JSON into CSV.
    if ! /usr/bin/jq -rs '
        (["Blueprint ID", "Blueprint Name",
          "Succeeded", "Failed", "Pending", "Total"] | @csv),
        (.[] |
            [
                .id,
                .name,
                .success,
                .failed,
                .pending,
                .total
            ] | @csv)
    ' "$BP_TEMP_DIR/display.jsonl" > "$output_file"; then

        logMe "ERROR: Unable to generate Blueprint CSV."
        return 1
    fi

    # Assign ownership to the logged-in administrator.
    if ! /usr/sbin/chown "$USER_UID" "$output_file"; then
        logMe "ERROR: Unable to assign Blueprint CSV ownership."
        return 1
    fi

    if ! /bin/chmod 600 "$output_file"; then
        logMe "ERROR: Unable to secure Blueprint CSV permissions."
        return 1
    fi

    logMe "SUCCESS: Blueprint CSV exported to ${output_file}"

    return 0
}

function prune_blueprint_snapshots ()
{
    local history_dir="$1"
    local retention_limit="${BP_HISTORY_LIMIT:-30}"
    local dry_run="${BP_RETENTION_DRY_RUN:-true}"

    local file timestamp
    local index=0
    local removed=0

    local -a snapshots=()
    local -a sorted_snapshots=()

    local sort_file

    # Only process the expected environment-specific directory.
    [[ -n "$PLATFORM_ENVIRONMENT_ID" ]] || {
        logMe "ERROR: Platform environment ID is missing."
        return 1
    }


    [[ "$history_dir" == "${BP_HISTORY_DIR}/${PLATFORM_ENVIRONMENT_ID}" ]] || {\
        logMe "ERROR: Invalid Blueprint history directory."
        return 1
    }
    

    [[ -d "$history_dir" ]] || {
        logMe "ERROR: Blueprint history directory does not exist."
        return 1
    }

    # Validate retention configuration.
    if [[ "$retention_limit" != <-> ]] || (( retention_limit < 1 )); then
        logMe "ERROR: Invalid Blueprint retention limit."
        return 1
    fi

    # Find snapshot files.
    snapshots=("$history_dir"/BlueprintDeployments_*.json(N))

    if (( ${#snapshots[@]} <= retention_limit )); then
        logMe "INFO: Blueprint retention: ${#snapshots[@]} snapshots; limit ${retention_limit}. Nothing to remove."
        return 0
    fi

    # Create a private temporary sorting file.
    sort_file=$(/usr/bin/mktemp "${BP_TEMP_DIR}/BlueprintRetention.XXXXXXXX") || {
        logMe "ERROR: Unable to create Blueprint retention file."
        return 1
    }

    : > "$sort_file"

    # Validate every snapshot before making retention decisions.
    for file in "${snapshots[@]}"; do

        timestamp=$(/usr/bin/jq -er '.timestamp | select(type == "string") | select(test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))' "$file" 2>/dev/null) || {
            logMe "ERROR: Invalid timestamp in ${file:t}. Retention aborted."
            /bin/rm -f "$sort_file"
            return 1
        }

        print -r -- "${timestamp}"$'\t'"${file}" >> "$sort_file"

    done

    # Sort by internal timestamp descending, then filename ascending.
    /usr/bin/sort -t $'\t' -k1,1r -k2,2 "$sort_file" > "${sort_file}.sorted" || {
        logMe "ERROR: Unable to sort Blueprint snapshots."
        /bin/rm -f "$sort_file" "${sort_file}.sorted"
        return 1
    }

    # Read the sorted paths.
    while IFS=$'\t' read -r timestamp file; do
        sorted_snapshots+=("$file")
    done < "${sort_file}.sorted"

    /bin/rm -f "$sort_file" "${sort_file}.sorted"

    # Verify that sorting preserved every snapshot.
    if (( ${#sorted_snapshots[@]} != ${#snapshots[@]} )); then
        logMe "ERROR: Blueprint retention snapshot count mismatch."
        return 1
    fi

    # Keep the newest snapshots and prune older ones.
    for file in "${sorted_snapshots[@]}"; do
        (( index++ ))
        if (( index <= retention_limit )); then
            continue
        fi
        if [[ "$dry_run" == true ]]; then
            logMe "INFO: [DRY RUN] Would remove ${file:t}"
        else
            if /bin/rm -f -- "$file"; then
                (( removed++ ))
                logMe "INFO: Removed old Blueprint snapshot: ${file:t}"
            else
                logMe "ERROR: Unable to remove Blueprint snapshot: ${file:t}"
                return 1
            fi
        fi
    done

    if [[ "$dry_run" == true ]]; then
        logMe "INFO: Blueprint retention dry run completed. No snapshots deleted."
    else
        logMe "SUCCESS: Blueprint retention completed. Removed ${removed} old snapshots."
    fi

    return 0
}

function save_blueprint_snapshot ()
{
    local environment_dir=""
    local snapshot_date=""
    local snapshot_time=""
    local snapshot_file=""
    local temp_snapshot=""

    # Only save complete reports.
    if (( errors != 0 || processed != count )); then
        logMe "WARNING: Snapshot skipped because Blueprint reporting was incomplete."
        return 1
    fi

    # Verify that the results file exists.
    if [[ ! -s "$BP_TEMP_DIR/display.jsonl" ]]; then
        logMe "ERROR: No Blueprint results available for snapshot."
        return 1
    fi

    if [[ -z "$PLATFORM_ENVIRONMENT_ID" ]]; then
        logMe "ERROR: Platform environment ID is empty. Snapshot not saved."
        return 1
    fi
    # Keep history separated by Jamf environment.
    environment_dir="${BP_HISTORY_DIR}/${PLATFORM_ENVIRONMENT_ID}"

    # Ensure the history root exists and is private.
    if ! /bin/mkdir -p "$BP_HISTORY_DIR"; then
        logMe "ERROR: Unable to create Blueprint history root."
        return 1
    fi

    /bin/chmod 700 "$BP_HISTORY_DIR" || return 1

    if ! /bin/mkdir -p "$environment_dir"; then
        logMe "ERROR: Unable to create Blueprint history directory."
        return 1
    fi

    # Restrict access to historical deployment information.
    /bin/chmod 700 "$environment_dir" || return 1

    snapshot_date=$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')
    snapshot_time=$(/bin/date -u '+%Y-%m-%d_%H%M%S')

    snapshot_file="${environment_dir}/BlueprintDeployments_${snapshot_time}.json"

    # Create the temporary file in the destination directory.
    temp_snapshot=$(/usr/bin/mktemp "${environment_dir}/.snapshot.XXXXXX") || {
        logMe "ERROR: Unable to create temporary snapshot."
        return 1
    }

    /bin/chmod 600 "$temp_snapshot" || {
        /bin/rm -f -- "$temp_snapshot"
        return 1
    }

    # Validate that every Blueprint has a usable ID and counts.
    if ! /usr/bin/jq -es --argjson expected "$count" '
        length == $expected and
        all(.[];
            (.id | type == "string" and length > 0) and
            (.success | tonumber? != null) and
            (.failed  | tonumber? != null) and
            (.pending | tonumber? != null) and
            (.total   | tonumber? != null)
        )
    ' "$BP_TEMP_DIR/display.jsonl" >/dev/null 2>&1; then

        logMe "ERROR: Blueprint snapshot validation failed."
        /bin/rm -f -- "$temp_snapshot"
        return 1
    fi

    # Generate the historical snapshot.
    if ! /usr/bin/jq -s \
        --arg timestamp "$snapshot_date" \
        --arg environmentId "$PLATFORM_ENVIRONMENT_ID" '
        {
            timestamp: $timestamp,
            environmentId: $environmentId,
            blueprintCount: length,
            blueprints: [
                .[] |
                {
                    id,
                    name,
                    succeeded: (.success | tonumber),
                    failed: (.failed | tonumber),
                    pending: (.pending | tonumber),
                    total: (.total | tonumber)
                }
            ]
        }
    ' "$BP_TEMP_DIR/display.jsonl" > "$temp_snapshot"; then

        logMe "ERROR: Unable to generate Blueprint snapshot."
        /bin/rm -f -- "$temp_snapshot"
        return 1
    fi

    if [[ -e "$snapshot_file" ]]; then
        logMe "ERROR: Blueprint snapshot already exists: $snapshot_file"
        /bin/rm -f -- "$temp_snapshot"
        return 1
    fi

    if ! /bin/mv -n "$temp_snapshot" "$snapshot_file"; then
        logMe "ERROR: Unable to save Blueprint snapshot."
        /bin/rm -f -- "$temp_snapshot"
        return 1
    fi

    # Verify the snapshot was actually published.
    if [[ ! -s "$snapshot_file" || -e "$temp_snapshot" ]]; then
        logMe "ERROR: Blueprint snapshot was not successfully published."
        return 1
    fi

    # Verify the saved JSON.
    if ! /usr/bin/jq -e '.blueprints | type == "array"' "$snapshot_file" >/dev/null 2>&1; then
        logMe "ERROR: Saved Blueprint snapshot failed JSON validation."
        return 1
    fi

    logMe "SUCCESS: Blueprint snapshot saved: $snapshot_file"

    # Apply timestamp-based snapshot retention.
    if ! prune_blueprint_snapshots "$environment_dir"; then
        logMe "WARNING: Blueprint snapshot saved, but retention failed."
    fi

    return 0
}

function compare_blueprint_snapshots ()
{
    local previous_snapshot="$1"
    local current_snapshot="$2"
    local comparison_file="$3"

    # Verify both snapshots exist.
    if [[ ! -f "$previous_snapshot" || ! -f "$current_snapshot" ]]; then
        logMe "ERROR: One or both Blueprint snapshots are missing."
        return 1
    fi

    # Require a destination for the comparison.
    if [[ -z "$comparison_file" ]]; then
        logMe "ERROR: No comparison output file specified."
        return 1
    fi

    # Generate the comparison.
    if ! /usr/bin/jq -n \
        --slurpfile previous "$previous_snapshot" \
        --slurpfile current "$current_snapshot" '

        # Verify snapshot structure.
        def valid_snapshot:
            if type != "object" then
                false
            elif (.timestamp | type) != "string" then
                false
            elif (.environmentId | type) != "string" then
                false
            elif (.blueprints | type) != "array" then
                false
            else
                . as $snapshot |

                ($snapshot.blueprintCount == ($snapshot.blueprints | length)) and

                all($snapshot.blueprints[];
                    (.id | type == "string" and length > 0) and
                    (.name | type == "string") and
                    all([.succeeded, .failed, .pending, .total][];
                        type == "number" and
                        . >= 0 and
                        floor == .
                    )
                ) and

                (
                    [$snapshot.blueprints[].id] | length
                ) == (
                    [$snapshot.blueprints[].id] | unique | length
                )
            end;

        # Check whether deployment counts are consistent.
        def counts_valid:
            .succeeded + .failed + .pending == .total;

        # Classify changes in successful deployments.
        def deployment_trend($old; $new):
            if ($old | counts_valid | not) or
               ($new | counts_valid | not) then
                "Data Warning"
            elif $new.succeeded > $old.succeeded then
                "Improving"
            elif $new.succeeded < $old.succeeded then
                "Declining"
            else
                "Unchanged"
            end;

        $previous[0] as $old |
        $current[0] as $new |

        # Reject invalid or incompatible snapshots.
        if ($old | valid_snapshot | not) or
           ($new | valid_snapshot | not) then
            error("Invalid Blueprint snapshot structure")

        elif $old.environmentId != $new.environmentId then
            error("Snapshots belong to different Jamf environments")

        elif ($old.timestamp | fromdateiso8601) >=
             ($new.timestamp | fromdateiso8601) then
            error("Snapshots must be in chronological order")

        else

            # Index Blueprints by UUID.
            (reduce $old.blueprints[] as $bp
                ({}; .[$bp.id] = $bp)) as $old_index |

            (reduce $new.blueprints[] as $bp
                ({}; .[$bp.id] = $bp)) as $new_index |

            # Compare every Blueprint present in both snapshots.
            [
                $new.blueprints[] as $current_bp |

                select($old_index[$current_bp.id] != null) |

                $old_index[$current_bp.id] as $previous_bp |

                {
                    id: $current_bp.id,
                    name: $current_bp.name,

                    previous: {
                        succeeded: $previous_bp.succeeded,
                        failed: $previous_bp.failed,
                        pending: $previous_bp.pending,
                        total: $previous_bp.total
                    },

                    current: {
                        succeeded: $current_bp.succeeded,
                        failed: $current_bp.failed,
                        pending: $current_bp.pending,
                        total: $current_bp.total
                    },

                    change: {
                        succeeded:
                            ($current_bp.succeeded - $previous_bp.succeeded),

                        failed:
                            ($current_bp.failed - $previous_bp.failed),

                        pending:
                            ($current_bp.pending - $previous_bp.pending),

                        total:
                            ($current_bp.total - $previous_bp.total)
                    },

                    previousCountsValid:
                        ($previous_bp | counts_valid),

                    currentCountsValid:
                        ($current_bp | counts_valid),

                    trend:
                        deployment_trend($previous_bp; $current_bp)
                }
            ] as $comparisons |

            # Identify added and removed Blueprints.
            [
                $new.blueprints[] |
                select($old_index[.id] == null) |
                {id, name}
            ] as $added |

            [
                $old.blueprints[] |
                select($new_index[.id] == null) |
                {id, name}
            ] as $removed |

            {
                environmentId: $new.environmentId,

                previousTimestamp: $old.timestamp,
                currentTimestamp: $new.timestamp,

                elapsedSeconds:
                    (($new.timestamp | fromdateiso8601) -
                     ($old.timestamp | fromdateiso8601)),

                summary: {
                    compared: ($comparisons | length),

                    improving:
                        ([$comparisons[] |
                          select(.trend == "Improving")] | length),

                    declining:
                        ([$comparisons[] |
                          select(.trend == "Declining")] | length),

                    unchanged:
                        ([$comparisons[] |
                          select(.trend == "Unchanged")] | length),

                    dataWarnings:
                        ([$comparisons[] |
                          select(.trend == "Data Warning")] | length),

                    added: ($added | length),
                    removed: ($removed | length)
                },

                comparisons: $comparisons,
                addedBlueprints: $added,
                removedBlueprints: $removed
            }
        end

    ' > "$comparison_file"; then

        logMe "ERROR: Unable to compare Blueprint snapshots."
        /bin/rm -f -- "$comparison_file"
        return 1
    fi

    logMe "SUCCESS: Blueprint snapshot comparison completed."

    return 0
}

function blueprint_snapshot_local_time ()
{
    local snapshot_file="$1"
    local timestamp=""
    local epoch=""

    # Read the authoritative UTC timestamp from the snapshot.
    timestamp=$(/usr/bin/jq -er '.timestamp' "$snapshot_file") || {
        logMe "ERROR: Unable to read snapshot timestamp: $snapshot_file"
        return 1
    }

    # Convert ISO 8601 UTC timestamp to epoch seconds.
    epoch=$(TZ=UTC /bin/date -j -f "%Y-%m-%dT%H:%M:%SZ" "$timestamp" "+%s" 2>/dev/null) || {
        logMe "ERROR: Invalid snapshot timestamp: $timestamp"
        return 1
    }

    # Display using the Mac's configured local time zone.
    /bin/date -r "$epoch" "+%b %d %Y at %I:%M %p %Z"
}

function sort_blueprint_snapshots ()
{
    local snapshot_file=""
    local timestamp=""

    local -a snapshot_entries
    snapshot_entries=()

    for snapshot_file in "$@"; do

        # Read the authoritative timestamp.
        timestamp=$(/usr/bin/jq -er '.timestamp | fromdateiso8601' "$snapshot_file" 2>/dev/null) || {
            logMe "ERROR: Invalid snapshot timestamp: $snapshot_file"
            return 1
        }

        # Pair the timestamp with its filename.
        snapshot_entries+=("${timestamp}"$'\t'"${snapshot_file}")

    done

    # Sort numerically by UTC epoch timestamp.
    printf '%s\n' "${snapshot_entries[@]}" | LC_ALL=C /usr/bin/sort -k1,1n -k2,2 | /usr/bin/cut -f2-
}

function select_blueprint_snapshots ()
{
    local history_dir="${BP_HISTORY_DIR}/${PLATFORM_ENVIRONMENT_ID}"
    local dialog_output=""
    local selected_index=""
    local previous_index=""
    local current_index=""
    local i

    local -a snapshots
    local -a labels
    local -a current_choices

    snapshots=("$history_dir"/BlueprintDeployments_*.json(N))

    if (( ${#snapshots[@]} < 2 )); then
        logMe "WARNING: At least two snapshots are required."
        return 1
    fi

    local sorted_snapshots=""

    sorted_snapshots=$(sort_blueprint_snapshots "${snapshots[@]}") || {
        logMe "ERROR: Unable to sort historical Blueprint snapshots."
        return 1
    }

    snapshots=("${(@f)sorted_snapshots}")

    if (( ${#snapshots[@]} < 2 )); then
        logMe "WARNING: At least two snapshots are required."
        return 1
    fi

    # Build local-time labels for the snapshot dropdowns.
    labels=()

    for (( i = 1; i <= ${#snapshots[@]}; i++ )); do
        local local_time=""

        local_time=$(blueprint_snapshot_local_time "${snapshots[$i]}") || {
            logMe "ERROR: Unable to convert snapshot timestamp."
            return 1
        }

        labels+=("$local_time")
    done

    # Select the earlier snapshot.
    dialog_output=$("$SW_DIALOG" \
        --title "Compare Blueprint Deployments" \
        --icon "$SD_ICON_FILE" \
        --overlayicon "SF=clock.arrow.circlepath" \
        --message "Select the earlier deployment snapshot." \
        --selecttitle "Previous Snapshot" \
        --selectvalues "${(j:,:)labels}" \
        --selectdefault "${labels[-2]}" \
        --button1text "Next" \
        --button2text "Cancel" \
        --width 750 \
        --height 350 \
        --json) || return 1

    selected_index=$(print -r -- "$dialog_output" | /usr/bin/jq -er '."Previous Snapshot".selectedIndex | numbers') || return 1
    (( selected_index >= 0 && selected_index < ${#snapshots[@]} )) || return 1
    previous_index=$(( selected_index + 1 ))

    # Build a list of snapshots newer than the selected one.
    current_choices=()

    for (( i = previous_index + 1; i <= ${#snapshots[@]}; i++ )); do
        current_choices+=("${labels[$i]}")
    done

    if (( ${#current_choices[@]} == 0 )); then
        logMe "WARNING: No newer snapshot is available."
        return 1
    fi

    # Select the later snapshot.
    dialog_output=$("$SW_DIALOG" \
        --title "Compare Blueprint Deployments" \
        --icon "$SD_ICON_FILE" \
        --overlayicon "SF=clock.arrow.circlepath" \
        --message "Select the later deployment snapshot." \
        --selecttitle "Current Snapshot" \
        --selectvalues "${(j:,:)current_choices}" \
        --selectdefault "${current_choices[-1]}" \
        --button1text "Compare" \
        --button2text "Cancel" \
        --width 750 \
        --height 350 \
        --json) || return 1

    selected_index=$(print -r -- "$dialog_output" | /usr/bin/jq -er '."Current Snapshot".selectedIndex | numbers') || return 1
    (( selected_index >= 0 && selected_index < ${#current_choices[@]} )) || return 1
    current_index=$(( previous_index + selected_index + 1 ))

    # Save the selections for the comparison function.
    SELECTED_PREVIOUS_SNAPSHOT="${snapshots[$previous_index]}"
    SELECTED_CURRENT_SNAPSHOT="${snapshots[$current_index]}"

    logMe "INFO: Previous snapshot: $SELECTED_PREVIOUS_SNAPSHOT"
    logMe "INFO: Current snapshot: $SELECTED_CURRENT_SNAPSHOT"

    return 0
}

function show_blueprint_history ()
{
    local history_dir="${BP_HISTORY_DIR}/${PLATFORM_ENVIRONMENT_ID}"
    local previous_snapshot=""
    local current_snapshot=""
    local comparison_file=""
    local dialog_json=""

    local -a snapshots

    # Find available snapshots for this environment.
    snapshots=("$history_dir"/BlueprintDeployments_*.json(N))

    if (( ${#snapshots[@]} < 2 )); then

        "$SW_DIALOG" \
            --title "Blueprint Deployment History" \
            --icon "$SD_ICON_FILE" \
            --message "At least two historical snapshots are required before deployment changes can be compared." \
            --button1text "OK" \
            --width 650

        return 1
    fi

    # Allow the administrator to select the comparison period.
    if ! select_blueprint_snapshots; then
        logMe "INFO: Historical snapshot selection cancelled."
        return 0
    fi

    previous_snapshot="$SELECTED_PREVIOUS_SNAPSHOT"
    current_snapshot="$SELECTED_CURRENT_SNAPSHOT"

    comparison_file="$BP_TEMP_DIR/BlueprintComparison.json"

    # Generate the historical comparison.
    if ! compare_blueprint_snapshots "$previous_snapshot" "$current_snapshot" "$comparison_file"; then
        logMe "ERROR: Historical Blueprint comparison failed."
        "$SW_DIALOG" \
            --title "Blueprint Deployment History" \
            --icon "$SD_ICON_FILE" \
            --message "Unable to compare the selected Blueprint snapshots. Check the application log." \
            --button1text "OK" \
            --width 650

        return 1
    fi

    local previous_local=""
    local current_local=""

    previous_local=$(blueprint_snapshot_local_time "$previous_snapshot") || return 1
    current_local=$(blueprint_snapshot_local_time "$current_snapshot") || return 1

    # Build the SwiftDialog configuration.
    dialog_json=$(/usr/bin/jq -cn \
        --slurpfile report "$comparison_file" \
        --arg previousLocal "$previous_local" \
        --arg currentLocal "$current_local" '

        $report[0] as $r |

        def priority:
            if .trend == "Data Warning" then 0
            elif .trend == "Declining" then 1
            elif .trend == "Improving" then 2
            else 3
            end;

        def status_icon:
            if .trend == "Data Warning" then "error"
            elif .trend == "Declining" then "fail"
            elif .trend == "Improving" then "success"
            else "wait"
            end;

        def signed:
            if . > 0 then "+\(.)"
            else tostring
            end;

        {
            title: "Blueprint Deployment History",

            message: (
                "**Historical Deployment Comparison**<br><br>" +

                "**Previous:** \($previousLocal)<br>" +
                "**Current:** \($currentLocal)<br>" +

                "**Elapsed:** \(
                    ($r.elapsedSeconds / 3600 | floor)
                )h \(
                    (($r.elapsedSeconds % 3600) / 60 | floor)
                )m<br><br>" +

                "**Improving:** \($r.summary.improving) | " +
                "**Declining:** \($r.summary.declining) | " +
                "**Unchanged:** \($r.summary.unchanged) | " +

                "**Data Warnings:** \($r.summary.dataWarnings) | " +
                "**Added:** \($r.summary.added) | " +
                "**Removed:** \($r.summary.removed)<br><br>" +

                "**Change in successful deployments**"
            ),

            listitem: (
                (
                    # Existing Blueprints with deployment changes.
                    (
                        $r.comparisons
                        | sort_by(priority, .name)
                        | map(
                            {
                                title: .name,
                                status: status_icon,
                                statustext: (
                                    (.change.succeeded | signed) +
                                    " successful | " +
                                    .trend
                                )
                            }
                        )
                    )

                    +

                    # Newly added Blueprints.
                    (
                        $r.addedBlueprints
                        | sort_by(.name)
                        | map(
                            {
                                title: .name,
                                status: "success",
                                statustext: "Added since previous snapshot"
                            }
                        )
                    )

                    +

                    # Blueprints removed since the previous snapshot.
                    (
                        $r.removedBlueprints
                        | sort_by(.name)
                        | map(
                            {
                                title: .name,
                                status: "fail",
                                statustext: "Removed since previous snapshot"
                            }
                        )
                    )
                )
            )
        }
    ') || {
        logMe "ERROR: Unable to build historical comparison dialog."
        return 1
    }

    logMe "INFO: Displaying historical Blueprint comparison."

    # Display the historical comparison.
    "$SW_DIALOG" \
        --jsonstring "$dialog_json" \
        --icon "$SD_ICON_FILE" \
        --bannerimage "$SD_BANNER_IMAGE" \
        --bannertitle "Blueprint Deployment History" \
        --infobox "$SD_INFO_BOX_MSG" \
        --width "$BP_WINDOW_WIDTH" \
        --height 850 \
        --moveable \
        --button1text "Back"

    return 0
}

function show_results ()
{
    # Clear previous SwiftDialog commands before reopening.
    : > "$BP_DIALOG_COMMAND_FILE"

    MainDialogBody=(
        --title "$SD_WINDOW_TITLE"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --ontop
        --icon "$SD_ICON_FILE"
        --overlayicon "SF=chart.bar.xaxis,colour=blue"
        --iconsize 110
        --bannerimage "$SD_BANNER_IMAGE"
        --subtitle "$BANNER_SUBTITLE"
        --bannertitle "$SD_WINDOW_TITLE"
        --infobox "$SD_INFO_BOX_MSG"
        --message "**Blueprint Deployment Health**<br><br>Retrieving deployment statistics..."
        --width "$BP_WINDOW_WIDTH"
        --height 850
        --ignorednd
        --resizable
        --quitkey 0
        --progress "$count"
        --progresstext "Preparing Blueprint deployment reports..."
        --listitem "Retrieving Blueprint reports..."
        --button1text "Close"
        --button2text "Export CSV"
        --infobuttontext "Options"
        --commandfile "$BP_DIALOG_COMMAND_FILE"

    )

    "$SW_DIALOG" "${MainDialogBody[@]}" &
    BP_DIALOG_PID=$!

    # Allow SwiftDialog to initialize.
    /bin/sleep 0.5
        if ! /bin/kill -0 "$BP_DIALOG_PID" 2>/dev/null; then
        logMe "ERROR: Blueprint dashboard exited during initialization."
        return 1
    fi


    # Prevent closing the window during retrieval.
    # Disable both buttons during retrieval.
    if [[ "$REPORT_READY" == true ]]; then

        # Results have already been retrieved.
        if ! update_blueprint_dialog; then
            logMe "ERROR: Unable to restore Blueprint dashboard results."
            return 1
        fi

        print -r -- "progress: complete" >> "$BP_DIALOG_COMMAND_FILE"
        if (( errors == 0 )); then
            print -r -- "progresstext: Successfully retrieved ${processed} of ${count} Blueprint reports." >> "$BP_DIALOG_COMMAND_FILE"
        else
            print -r -- "progresstext: Retrieved $((processed - errors)) of ${count} Blueprint reports. ${errors} failed." >> "$BP_DIALOG_COMMAND_FILE"
        fi

    else

        # Prevent actions during initial retrieval.
        print -r -- "button1: disable" >> "$BP_DIALOG_COMMAND_FILE"
        print -r -- "button2: disable" >> "$BP_DIALOG_COMMAND_FILE"

    fi
}

###########################
#
# Populate Cross Reference functions
#
##########################

function welcomemsg_crossreference ()
{
    local DDMCrossRef
    local message
    local retval
    local buttonpress

    logMe "INFO: Preparing Blueprint cross-reference editor"

    # Load the existing cross-reference file for manual editing.
    if ! DDMCrossRef=$(read_crossref_file); then
        logMe "ERROR: Unable to load Blueprint cross-reference file."
        display_failure_message "Unable to read the existing Blueprint cross-reference file."
        return 1
    fi

    message="**Manage Blueprint Cross Reference**<br><br>"
    message+="Review or modify the Blueprint ID-to-name mappings below.<br><br>"
    message+="Changes are saved to the local cross-reference file and "
    message+="will be used when displaying Blueprint names in DDM reports.<br><br>"
    message+="**Cross-reference file:** ${DDM_CROSS_REF_FILE}<br><br>"
    message+="**Note:** Automatic Blueprint discovery at application startup "
    message+="may replace manually customized names."

    MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --icon "${SD_ICON_FILE}"
        --infobox "${SD_INFO_BOX_MSG}"
        --overlayicon "${OVERLAY_ICON}"
        --iconsize 128
        --infotext "$jamfpro_url"
        --message "$message"
        --messagefont name=Arial,size=17
        --textfield "DDM Cross Reference,editor",value="$DDMCrossRef",name=crossref
        --json
        --button1text "Save"
        --button2text "Cancel"
        --width 970
        --height 850
        --resizable
    )

    retval=$("$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null)
    buttonpress=$?

    if (( buttonpress == 0 )); then
        if write_crossref_file "$retval"; then
            logMe "SUCCESS: Manual Blueprint cross-reference update completed."
        else
            logMe "ERROR: Manual Blueprint cross-reference update failed."
            return 1
        fi

    else
        logMe "INFO: Cross-reference update canceled."
    fi
    return 0
}

function read_crossref_file ()
{
    local CSV_CONTENT
    if [[ ! -f "$DDM_CROSS_REF_FILE" ]]; then
        logMe "INFO: Cross-reference file does not exist yet; starting with an empty editor." >&2
        printf ''
    return 0
    fi
    # Read file, replace newlines with spaces to maintain single-line# then remove trailing spaces.
    if ! CSV_CONTENT=$(cat "$DDM_CROSS_REF_FILE"); then
        logMe "ERROR: Unable to read cross-reference file: ${DDM_CROSS_REF_FILE}" >&2
        return 1
    fi 
    logMe "File '$DDM_CROSS_REF_FILE' loaded into the editor" 1>&2
    printf '%s\n' "$CSV_CONTENT"
}

function write_crossref_file ()
{
    local input_data="$1"
    local clean_string
    local clean_line
    local line
    local temp_file

    # Extract the cross-reference editor contents.
    if ! clean_string=$(printf '%s' "$input_data" |
        /usr/bin/jq -er '.crossref | strings'); then

        logMe "ERROR: Unable to extract Blueprint cross-reference editor contents."
        return 1
    fi

    # Do not overwrite the existing file with empty content.
    if [[ -z "${clean_string//[[:space:]]/}" ]]; then
        logMe "ERROR: Cross-reference data is empty. Existing file preserved."
        display_failure_message "No Blueprint mappings were provided."
        return 1
    fi

    # Create a temporary file alongside the destination.
    temp_file=$(/usr/bin/mktemp "${DDM_CROSS_REF_FILE}.XXXXXX") || {
        logMe "ERROR: Unable to create temporary cross-reference file."
        return 1
    }

    # Restrict access to the temporary file.
    if ! /bin/chmod 600 "$temp_file"; then
        logMe "ERROR: Unable to secure temporary cross-reference file."
        /bin/rm -f -- "$temp_file"
        return 1
    fi

    # Write each nonempty entry as an LF-terminated line.
    for line in "${(f)clean_string}"; do
        clean_line="$line"
        if [[ -n "$clean_line" ]]; then
            if ! printf '%s\n' "$clean_line" >> "$temp_file"; then
                logMe "ERROR: Unable to write Blueprint mapping."
                /bin/rm -f -- "$temp_file"
                return 1
            fi
        fi
    done

    # Verify the temporary file contains data.
    if [[ ! -s "$temp_file" ]]; then
        logMe "ERROR: Temporary cross-reference file is empty."
        /bin/rm -f -- "$temp_file"
        return 1
    fi


    # Validate every Blueprint mapping before replacing the existing file.
    if ! /usr/bin/awk -F, '
        NF < 2 {
            exit 1
        }

        $1 !~ /^[0-9a-fA-F-]+$/ {
            exit 1
        }

        length($1) != 36 {
            exit 1
        }

        length($2) == 0 {
            exit 1
        }' "$temp_file"; then
        logMe "ERROR: Invalid Blueprint cross-reference mapping. Existing file preserved."
        /bin/rm -f -- "$temp_file"
        display_failure_message "One or more Blueprint mappings are invalid. Existing mappings were preserved."
        return 1
    fi

    # Assign ownership to the logged-in administrator.
    if ! /usr/sbin/chown "$USER_UID" "$temp_file"; then
        logMe "ERROR: Unable to assign cross-reference file ownership."
        /bin/rm -f -- "$temp_file"
        return 1
    fi

    # Secure permissions.
    if ! /bin/chmod 600 "$temp_file"; then
        logMe "ERROR: Unable to secure cross-reference permissions."
        /bin/rm -f -- "$temp_file"
        return 1
    fi

    # Atomically replace the existing cross-reference file.
    if ! /bin/mv -f "$temp_file" "$DDM_CROSS_REF_FILE"; then
        logMe "ERROR: Unable to replace Blueprint cross-reference file."
        /bin/rm -f -- "$temp_file"
        return 1
    fi

    logMe "SUCCESS: Blueprint cross-reference updated: ${DDM_CROSS_REF_FILE}"

    return 0
}

function crossref_lookup ()
{
    local -a target_list=("$@")
    reply=()
    local uuid name rest item line
    local -A xref
    [[ -f "$DDM_CROSS_REF_FILE" ]] || { echo "File not found: $DDM_CROSS_REF_FILE"; return 1; }

    # Read CSV lines; split on first comma only
    while IFS= read -r line; do
        [[ -z $line ]] && continue

        uuid=${line%%,*}
        rest=${line#*,}
        #name=${rest%%,*}   # keep only field 2; ignore extra columns
        name="$rest"

        # trim leading/trailing whitespace
        uuid=${uuid##[[:space:]]#}; uuid=${uuid%%[[:space:]]#}
        name=${name##[[:space:]]#}; name=${name%%[[:space:]]#}

        [[ -n $uuid ]] && xref[$uuid]=$name
    done < "$DDM_CROSS_REF_FILE"

    # export results
    for item in "${target_list[@]}"; do
        if [[ -n ${xref[$item]-} ]]; then
            reply+=("**${xref[$item]}** ($item)")
        else
            reply+=("$item")
        fi
    done
}

###########################
#
# Blueprint functions
#
##########################

function welcomemsg_blueprint ()
{
    local blueprint_list
    local use_dropdown=false
    local selected_blueprint
    local blueprint_url
    local manual_result
    local buttonpress


    helpmessage="**Scanning Computers by Blueprint**<br><br>"
    helpmessage+="Scan Jamf Pro-managed computers to identify devices "
    helpmessage+="associated with a selected Blueprint and examine their "
    helpmessage+="DDM deployment status.<br><br>"
    helpmessage+="**Select Blueprint**<br>"
    helpmessage+="Choose an available Blueprint or enter a URL/ID manually.<br><br>"
    helpmessage+="**CSV Results**<br>"
    helpmessage+="Choose which deployment details are included in the CSV report.<br><br>"
    helpmessage+="**Export CSV File**<br>"
    helpmessage+="Save scan results for further analysis.<br><br>"
    helpmessage+="**Display Only Matching Systems**<br>"
    helpmessage+="Show only computers associated with the selected Blueprint.<br><br>"
    helpmessage+="**Deployment States**<br>"
    helpmessage+="Active, Inactive, Failed, Invalid, and Mixed.<br><br>"
    helpmessage+="**Tip:** For fleet-wide deployment statistics and historical "
    helpmessage+="comparisons, use the Blueprint Deployment Dashboard."

    # Check whether we have a usable cross-reference file.
    if blueprint_list=$(build_blueprint_dropdown); then
        use_dropdown=true
        logMe "INFO: Blueprint cross-reference file available. Using dropdown selection."
    else
        logMe "INFO: No usable Blueprint cross-reference file. Using manual entry."
    fi

    message="**View DDM info from Blueprints**<br><br>"
    if [[ "$use_dropdown" == true ]]; then
        message+="Select a Blueprint from the list below.<br>"
        message+="You can also choose Manual Blueprint URL/ID to enter a Blueprint not listed.<br><br>"
    else
        message+="Please enter the complete Blueprint URL or UUID.<br><br>"
    fi
    message+="All systems will be scanned for the selected Blueprint, regardless of deployment status.<br><br>"
    message+="*NOTE: CSV exports include additional deployment details.*"

    MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --helpmessage "$helpmessage"
        --icon "${SD_ICON_FILE}"
        --infobox "${SD_INFO_BOX_MSG}"
        --overlayicon "${OVERLAY_ICON}"
        --iconsize 128
        --infotext "$jamfpro_url"
        --message "$message"
        --messagefont name=Arial,size=17
    )

    # Choose the appropriate Blueprint input

    if [[ "$use_dropdown" == true ]]; then
        MainDialogBody+=(
            --vieworder "dropdown, checkbox"
            --selecttitle "Select Blueprint"
            --selectvalues "$blueprint_list"
            --selectdefault "Manual Blueprint URL/ID"
        )

    else

        MainDialogBody+=(
            --textfield "Blueprint URL",name=BPUrl,required
            --textfield "Blueprint Name (optional)",name=BPName
        )
    fi

    # Existing reporting options.
    MainDialogBody+=(
        --selecttitle "CSV results"
        --selectvalues "Everything,Failed Only,Invalid Only,Active Only,Inactive Only,Mixed Only,Not Found Only"
        --selectdefault "Everything"
        --checkbox "Export CSV file",name="exportCSV"
        --checkbox "Display only matching systems",name="filterDisplay"
        --checkboxstyle switch
        --button1text "Continue"
        --button2text "Cancel"
        --ontop
        --height 560
        --json
        --moveable
    )

    message=$("$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null)
    buttonpress=$?

    case "$buttonpress" in
        0)
            ;;
        2)
            logMe "Blueprint scan canceled by the user."
            return 0
            ;;
        *)
            logMe "WARNING: Blueprint dialog exited with code ${buttonpress}" >&2
            return 1
            ;;
    esac

    # Preserve existing reporting selections.
    writeCSVFile=$(printf '%s' "$message" | jq -r '.exportCSV // false')
    displayResults=$(printf '%s' "$message" | jq -r '."CSV results".selectedValue // "Everything"')
    filterDisplay=$(printf '%s' "$message" | jq -r '.filterDisplay // false')

    blueprintName=""

    # Resolve Blueprint selection.
    if [[ "$use_dropdown" == true ]]; then

        selected_blueprint=$(printf '%s' "$message" | jq -r '."Select Blueprint".selectedValue // empty')

        if [[ -z "$selected_blueprint" ]]; then
            display_failure_message "No Blueprint was selected."
            return 1
        fi

        if [[ "$selected_blueprint" == "Manual Blueprint URL/ID" ]]; then

            # Display a separate manual-entry dialog.
            local -a ManualDialogBody=(
                --bannerimage "${SD_BANNER_IMAGE}"
                --bannertitle "${SD_WINDOW_TITLE}"
                --subtitle "${BANNER_SUBTITLE}"
                --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
                --icon "${SD_ICON_FILE}"
                --infobox "${SD_INFO_BOX_MSG}"
                --overlayicon "${OVERLAY_ICON}"
                --message "Enter the Blueprint URL or UUID you wish to scan."
                --messagefont name=Arial,size=17
                --textfield "Blueprint URL",name=BPUrl,required
                --textfield "Blueprint Name (optional)",name=BPName
                --button1text "Continue"
                --button2text "Cancel"
                --height 470
                --json
                --moveable
            )

            manual_result=$("$SW_DIALOG" "${ManualDialogBody[@]}" 2>/dev/null)
            buttonpress=$?

            case "$buttonpress" in
                0)
                    ;;
                2)
                    logMe "Manual Blueprint entry canceled."
                    return 0
                    ;;
                *)
                    logMe "WARNING: Manual Blueprint dialog failed." >&2
                    return 1
                    ;;
            esac

            blueprint_url=$(printf '%s' "$manual_result" | jq -r '.BPUrl // empty')
            blueprintName=$(printf '%s' "$manual_result" | jq -r '.BPName // empty')
        else
            # Extract UUID from the selected label.
            blueprintID="${selected_blueprint##*\(}"
            blueprintID="${blueprintID%\)}"

            # Extract friendly name for CSV naming.
            blueprintName="${selected_blueprint% \(*}"

            logMe "INFO: Selected Blueprint: ${blueprintName} (${blueprintID})"
        fi

    else

        # No cross-reference file: preserve original manual entry.
        blueprint_url=$(printf '%s' "$message" | jq -r '.BPUrl // empty')
        blueprintName=$(printf '%s' "$message" | jq -r '.BPName // empty')
    fi

    # Parse manually entered URLs or UUIDs.
    if [[ -n "$blueprint_url" ]]; then

        blueprint_url="${blueprint_url%%\?*}"
        blueprint_url="${blueprint_url%%\#*}"
        blueprint_url="${blueprint_url%/}"
        blueprintID="${blueprint_url##*/}"

    fi

    # Validate the resolved Blueprint UUID.
    if [[ ! "$blueprintID" =~ '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$' ]]; then
        display_failure_message "A valid Blueprint UUID was not provided."
        return 1

    fi

    blueprintID="${blueprintID:l}"
    logMe "INFO: Scanning Blueprint UUID: ${blueprintID}"
    process_blueprint "$blueprintID"
}

function array_contains ()
{
    # PURPOSE: Scan an array for a "key" match
    local match="$1"
    shift

    local item
    for item in "$@"; do
        [[ "$item" == "$match" ]] && return 0
    done
    return 1
}

function build_blueprint_dropdown ()
{
    local uuid
    local name
    local line
    local label
    local -a values=()

    [[ -s "$DDM_CROSS_REF_FILE" ]] || return 1

    # Always allow manual entry.
    values+=("Manual Blueprint URL/ID")

    while IFS= read -r line || [[ -n "$line" ]]; do

        [[ "$line" == *,* ]] || continue

        uuid="${line%%,*}"
        name="${line#*,}"
        uuid="${uuid:l}"

        # Ignore invalid UUIDs and empty names.
        [[ "$uuid" =~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' ]] || continue
        [[ -n "$name" ]] || continue

        # SwiftDialog --selectvalues uses commas as separators.
        # Replace commas in display labels only.
        name="${name//,/;}"
        label="${name} (${uuid})"
        values+=("$label")

    done < "$DDM_CROSS_REF_FILE"

    # Require at least one valid Blueprint mapping.
    (( ${#values[@]} > 1 )) || return 1

    # Sort Blueprint names, keeping manual entry first.
    local -a sorted_values
    sorted_values=("${(@on)values[2,-1]}")
    values=("Manual Blueprint URL/ID" "${sorted_values[@]}")
    printf '%s' "${(j:,:)values}"
}

function process_blueprint ()
{
    # PURPOSE: Display the blueprint screen and get options from the user
    # RETURN: None
    # EXPECTED: None

    # zsh uses dynamic scoping. This local blueprintID remains visible to
    # execute_in_parallel and the background worker functions called beneath it.
    local blueprintID="$1"
    local computerList
    local numberOfComputers
    local CSVfile
    local result_count
    local -a ids
    local ids_output

    if ! reset_result_count; then
        display_failure_message "Unable to initialize the results counter."
        return 1
    fi

    # Initialize CSV if needed    
    [[ -n $blueprintName ]] && CSVfile=$blueprintName || CSVfile=$blueprintID
    if [[ "$writeCSVFile" == true ]]; then
        local safe_csv_name
        safe_csv_name=$(sanitize_filenames "$CSVfile") || return 1
        CSV_OUTPUT="${CSV_PATH}${safe_csv_name} ($(sanitize_filenames "$displayResults")).csv"
        if ! initialize_csv_file "$CSV_OUTPUT"; then
            display_failure_message "Unable to create the CSV output file."
             return 1
        fi
        logMe "Creating file: $CSV_OUTPUT"
    fi

    logMe "Retrieving DDM Info for Blueprint: $CSVfile"

    # Read in the computer inventory for all systems, capture, the ID, name & managementID of each computer
    # by using the modern API with the inventory pagination method, we are going to use as little RAM as possible
    
    if ! computerList=$(Jamf_get_bulk_inventory_record); then
        display_failure_message "Unable to retrieve Jamf inventory records."
        return 1
    fi

    if ! numberOfComputers=$(jq -er 'arrays | length' <<< "$computerList"); then
        display_failure_message "Jamf returned an invalid computer list."
        return 1
    fi
    if (( numberOfComputers == 0 )); then
        logMe "INFO: Jamf returned no computers to scan."
        display_failure_message "Jamf returned no computers to scan."
        return 0
    fi
    logMe "INFO: There are $numberOfComputers Computers to scan for $CSVfile"

    if ! create_listitem_list "Displaying all systems that have Blueprint:<br>$CSVfile for ($displayResults)" "json" ".[].name" "$computerList" "SF=desktopcomputer.and.macbook"; then
        display_failure_message "Unable to create the Blueprint progress dialog."
        return 1
    fi
 
     # Get the list of IDs
     if ! ids_output=$(jq -er '.[] | .id | select(. != null)' <<< "$computerList"); then
        display_failure_message "Unable to extract computer IDs."
        return 1
    fi

    ids=("${(@f)ids_output}")

    if (( ${#ids[@]} != numberOfComputers )); then
        logMe "ERROR: Expected ${numberOfComputers} inventory IDs but extracted ${#ids[@]}" >&2
        display_failure_message "One or more inventory records did not contain a valid computer ID."
        return 1
    fi

    Jamf_ensure_valid_token || {
        logMe "ERROR: Unable to obtain a valid Jamf API token" >&2
        return 1
    }
    # Execute parallel tasks

    local parallel_status=0

    execute_in_parallel "blueprint" "${ids[@]}" || parallel_status=$?

    result_count=$(get_result_count)

    if (( parallel_status != 0 )); then
        logMe "WARNING: One or more blueprint workers failed" >&2

        update_display_list "progress" "" "" "" "Processed ${numberOfComputers} systems | Matching results: ${result_count} | Some workers failed" 100
    else
        update_display_list "progress" "" "" "" "Processed ${numberOfComputers} of ${numberOfComputers} | Matching results: ${result_count}" 100 
    fi

    # all done, so enable the button and wait for a keypress
    update_display_list "buttonenable"
    [[ -n "$DIALOG_PROCESS" ]] && wait "$DIALOG_PROCESS"
    if [[ "$writeCSVFile" == true && -n "$CSV_OUTPUT" && -f "$CSV_OUTPUT" ]]; then
        if ! set_file_ownership "$CSV_OUTPUT"; then
            logMe "WARNING: Unable to finalize ownership of ${CSV_OUTPUT}" >&2
        fi
    fi
    return "$parallel_status"
}

function process_blueprint_computer () 
{
    # PURPOSE: perform the actual processing of each system, show the blueprint status for the requested type
    # RETURN: None
    # EXPECTED: None

    local JAMF_API_KEY2="api/v4/computers-inventory"
    local ID="$1"
    local statusmessage="BP Installed (Active)"
    local DDMDeviceCurrentOSName
    local sanitized_clean_swu=""
    local sanitized_bpfailed=""
    local sanitized_bpinactive=""
    local sanitized_bpinactive_reason=""
    local sanitized_bpinvalid=""
    local sanitized_bpinvalid_reason=""
    local sanitized_bpmixed=""
    local DDMInfo DDMKeys
    local JSONblob
    local name managementId lastUpdateTime canWrite liststatus
    local blueprintIsActive=false
    local blueprintIsInactive=false
    local blueprintIsInvalid=false
    local blueprintHasErrors=false
    local DDMInactiveReason
    local -aU DDMBlueprintMixed=()
    local mixed_item
    local -aU inactiveOnlyBlueprints=()
    local item
    liststatus="success"

    # Extract info from Computer Inventory

    if ! JSONblob=$(Jamf_retrieve_data_blob "$JAMF_API_KEY2/$ID?section=GENERAL" "json"); then
        logMe "ERROR: Unable to retrieve inventory record for computer ID ${ID}" >&2
        return 1
    fi

    if [[ -z "$JSONblob" ]]; then
        logMe "ERROR: Empty inventory response for computer ID ${ID}" >&2
        return 1
    fi

    # DDM works by using the Management ID to retrieve the DDM info, so we need to extract that from the inventory record first
    name=$(printf "%s" "$JSONblob" | jq -r '.general.name // empty')
    [[ -n "$name" ]] || name="Computer ID ${ID}"

    managementId=$(printf '%s' "$JSONblob" | jq -r '.general.managementId // empty')
    if [[ -z "$managementId" ]]; then
        logMe "ERROR: No management ID returned for ${name}" >&2
        update_display_list "Update" "" "$name" "Management ID unavailable" "error"
        return 1
    fi

    # Retrieve the DDM info for this computer using the Management ID
    DDMInfo=$(Jamf_get_DDM_info "$managementId")
    local ddm_status=$?

    case "$ddm_status" in
        0)
            ;;

        41)
            logMe "ERROR: Jamf authentication failed while retrieving DDM information for ${name}" >&2
            update_display_list "Update" "" "$name" "Jamf authentication failed" "error"
            return 1
            ;;

        43)
            logMe "ERROR: Insufficient privilege to retrieve DDM information for ${name}" >&2
            update_display_list "Update" "" "$name" "Insufficient API privilege" "error"
            return 1
            ;;

        44)
            logMe "INFO: DDM information was not found for ${name}"
            update_display_list "Update" "" "$name" "DDM may not be active" "error"
            return 0
            ;;

        *)
            logMe "ERROR: Unable to Retrieve DDM information for ${name} status ${ddm_status}" >&2
            update_display_list "Update" "" "$name" "Unable to retrieve DDM info" "error"
            return 1
            ;;
    esac

    # Extract the relevant DDM keys and information
    if ! DDMKeys=$(Jamf_retrieve_ddm_keys "$DDMInfo" "management.declarations.configurations"); then
        logMe "ERROR: Unable to retrieve Blueprint configuration data for ${name}" >&2
        update_display_list "Update" "" "$name" "Unable to parse BP data" "error"
        return 1
    fi

    # A valid DDM response may contain no Blueprint configuration data.
    # Supply an empty value so the Blueprint parser can treat the requested
    # Blueprint as Not Found rather than treating the computer as failed.
    if [[ -z "$DDMKeys" ]]; then
        logMe "INFO: No Blueprint configuration data reported for ${name}"
        DDMKeys='{"value":""}'
    fi

    lastUpdateTime=$(jq -r 'first(.statusItems[]? | select(.key == "softwareupdate.failure-reason.reason") | .lastUpdateTime) // "N/A"' <<< "$DDMInfo")
    DDMDeviceCurrentOSName=$(jq -r 'first(.statusItems[]? | select(.key == "device.operating-system.marketing-name") | .value) // "N/A"' <<< "$DDMInfo")

    if ! Jamf_retrieve_ddm_blueprint_statuses "$DDMKeys"; then
        logMe "ERROR: Unable to parse Blueprint status for ${name}" >&2
        update_display_list "Update" "" "$name" "Unable to parse BP status" "error"
        return 1
    fi

    if ! Jamf_retrieve_ddm_softwareupdate_failures "$DDMInfo"; then
        logMe "WARNING: Unable to parse software update failures for ${name}" >&2
        DDMSoftwareUpdateFailures=("Parse Error")
    fi

    if ! Jamf_retrieve_ddm_blueprint_invalid_reason "$DDMKeys"; then
        logMe "WARNING: Unable to parse invalid Blueprint reasons for ${name}" >&2
        DDMBlueprintInvalidReason=("Parse Error")
    fi

    # Determine the requested Blueprint classification using the following
    # precedence: Invalid, Failed, Mixed, Active, Inactive, then Not Found.
    array_contains "$blueprintID" "${DDMBlueprintSuccess[@]}" && blueprintIsActive=true
    array_contains "$blueprintID" "${DDMBlueprintInactive[@]}" && blueprintIsInactive=true
    array_contains "$blueprintID" "${DDMBlueprintInvalid[@]}" && blueprintIsInvalid=true
    array_contains "$blueprintID" "${DDMBlueprintFailed[@]}" && blueprintHasErrors=true

    # Determine the displayed status.
    #
    # Precedence:
    #   1. Invalid
    #   2. Failed
    #   3. Active and Inactive
    #   4. Active
    #   5. Inactive
    #   6. Not found

    local blueprintClassification="BP Not Found"

    if [[ "$blueprintIsInvalid" == true ]]; then
        blueprintClassification="Invalid"
        liststatus="error"
        statusmessage="BP Installed (Invalid)"

    elif [[ "$blueprintHasErrors" == true ]]; then
        blueprintClassification="Failed"
        liststatus="fail"
        statusmessage="BP Installed (Failed)"

    elif [[ "$blueprintIsActive" == true && "$blueprintIsInactive" == true ]]; then
        blueprintClassification="Mixed"
        liststatus="pending"
        statusmessage="BP Installed (Mixed)"

    elif [[ "$blueprintIsActive" == true ]]; then
        blueprintClassification="Active"
        liststatus="success"
        statusmessage="BP Installed (Active)"

    elif [[ "$blueprintIsInactive" == true ]]; then
        blueprintClassification="Inactive"
        liststatus="fail"
        statusmessage="BP Installed (Inactive)"

    else
        blueprintClassification="Not Found"
        liststatus="fail"
        statusmessage="BP not found"
    fi

    # See if it is in both Inactive and active...if so, then add it to the "mixed" array

    for mixed_item in "${DDMBlueprintSuccess[@]}"; do
        if array_contains "$mixed_item" "${DDMBlueprintInactive[@]}"; then
            DDMBlueprintMixed+=("$mixed_item")
        fi
    done

    # Eval criteria

    canWrite=false

    case "$displayResults" in
        "Everything")           canWrite=true ;;
        "Failed Only")          [[ "$blueprintClassification" == "Failed" ]] && canWrite=true ;;
        "Invalid Only")         [[ "$blueprintClassification" == "Invalid" ]] && canWrite=true ;;
        "Active Only")          [[ "$blueprintClassification" == "Active" ]] && canWrite=true ;;
        "Inactive Only")        [[ "$blueprintClassification" == "Inactive" ]] && canWrite=true ;;
        "Mixed Only")           [[ "$blueprintClassification" == "Mixed" ]] && canWrite=true ;;
        "Not Found Only")       [[ "$blueprintClassification" == "Not Found" ]] && canWrite=true ;;
        *)                      logMe "WARNING: Unknown blueprint display filter: $displayResults" >&2 ;;
    esac

    # Either show or delete the item based on the mainmenu options
    if [[ "$filterDisplay" == true && "$canWrite" != true ]]; then
        update_display_list "delete" "$name"
    else
        update_display_list "Update" "" "$name" "$statusmessage" "$liststatus"
    fi

    # Count every matching result, regardless of CSV export.
    if [[ "$canWrite" == true ]]; then
        if ! : > "${RESULTS_DIR}/${ID}"; then
        logMe "ERROR: Unable to record matching result for ${name}" >&2
        return 1
        fi
    fi

    # Early exit if we don't need to write out the CSV file
    if [[ "$writeCSVFile" != true ]]; then
        logMe "System: $name - ManagementID: $managementId - Status: $statusmessage"
        return 0
    else
        logMe "$statusmessage on system: $name"
    fi
    
    # Sanitize the output to be CSV save and then write it out
    if [[ "$canWrite"  == true ]]; then

        for item in "${DDMBlueprintInactive[@]}"; do
            if ! array_contains "$item" "${DDMBlueprintMixed[@]}"; then
                inactiveOnlyBlueprints+=("$item")
            fi
        done

        sanitized_bpinactive="${(j: | :)inactiveOnlyBlueprints}"
        sanitized_clean_swu="${(j: | :)DDMSoftwareUpdateFailures}"
        sanitized_bpfailed="${(j: | :)DDMBlueprintFailed}"
        sanitized_bpinvalid="${(j: | :)DDMBlueprintInvalid}"
        sanitized_bpinvalid_reason="${(j: | :)DDMBlueprintInvalidReason}"
        sanitized_bpmixed="${(j: | :)DDMBlueprintMixed}"

        if (( ${#inactiveOnlyBlueprints[@]} > 0 )); then
            DDMInactiveReason=$(printf '%s' "$DDMKeys" | perl -ne 'print "$1\n" if /code=([^},]+)/')
            [[ -n "$DDMInactiveReason" ]] || DDMInactiveReason="None"
            sanitized_bpinactive_reason="${DDMInactiveReason//,/;}"
        fi

        # Write out this info to the CSV file
        if ! append_csv_row "$name" "$managementId" "$DDMDeviceCurrentOSName" "$lastUpdateTime" "$blueprintClassification" "$sanitized_bpfailed" "$sanitized_bpinactive" "$sanitized_bpmixed" "$sanitized_bpinactive_reason" "$sanitized_bpinvalid" \
            "$sanitized_bpinvalid_reason" "$sanitized_clean_swu"; then
                logMe "ERROR: Failed writing CSV row for $name" >&2
                return 1
        fi
    fi
}

###########################
#
# View Individual computer functions
#
##########################

function welcomemsg_individual ()
{
    message="**View Individual System**<br><br>Please enter the serial or hostname of the device you wish to see the DDM information for.  The results for Software Updates, Active & Failed Blueprints, as well as any error messages will be displayed.<br><br>"
    message+="*NOTE: If you choose to export the data, a TXT file will be created at your chosen location.  Leave the TXT Folder location empty if you do not want to export data*."
    MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --icon "${SD_ICON_FILE}"
        --infobox "${SD_INFO_BOX_MSG}"
        --overlayicon "${OVERLAY_ICON}"
        --iconsize 128
        --infotext "$jamfpro_url"
        --message "$message"
        --messagefont name=Arial,size=17
        --vieworder "dropdown,textfield"
        --textfield "Device,required"
        --selecttitle "Search By,required"
        --textfield "TXT folder location,fileselect,filetype=folder,prompt=$CSV_PATH,name=writeTXTFile"
        --checkboxstyle switch
        --selectvalues "Serial Number, Hostname"
        --selectdefault "Hostname"
        --button1text "Continue"
        --button2text "Cancel"
        --ontop
        --height 520
        --json
        --moveable
    )

    message=$("$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null )
    buttonpress=$?
    case "$buttonpress" in
        0)
            ;;

        2)
            logMe "Individual system lookup canceled by the user."
            return 0
            ;;

        *)
            logMe "WARNING: Individual-system dialog exited with code ${buttonpress}" >&2
            return 1
            ;;
    esac
    search_type=$(printf '%s' "$message" | jq -r '."Search By".selectedValue // empty')
    computer_id=$(printf '%s' "$message" | jq -r '.Device')
    writeTXTFile=$(printf '%s' "$message" | jq -r '.writeTXTFile // empty')
    process_individual "$search_type" "$computer_id" "View"
}

function process_individual ()
{
    local search_type=$1
    local computer_id=$2
    local action_type=$3
    local DDMInfo
    local DDMKeys
    local DDMDevicename
    local DDMDeviceModel
    local DDMDeviceCurrentOSBuild
    local DDMDeviceCurrentOSName
    local DDMDeviceSecurityCertificates
    local DDMBatteryHealth
    local DDMClientSupportedPayload
    local DDMClientSupportedVersions
    local message
    local logMessage
    local clean
    local active_display
    local failed_display
    local invalid_display
    local inactive_display
    local DDMInactiveReason="None"
    local ID

    # First we have to get the Jamf ManagementID of the machine
    echo "Searching for $search_type: $computer_id"

    if ! ID=$(Jamf_get_deviceID "$search_type" "$computer_id" 'first(.results[]?.general.managementId)'); then
        logMe "ERROR: Unable to resolve management ID for ${computer_id}" >&2
        return 1
    fi

    if [[ -z "$ID" ]]; then
        logMe "ERROR: Device lookup returned an empty management ID for ${computer_id}" >&2
        display_failure_message "No management ID was returned for ${computer_id}."
        return 1
    fi

    # Second is to extract the DDM info for the machine
    DDMInfo=$(Jamf_get_DDM_info "$ID")
    local ddm_status=$?

    case "$ddm_status" in
        0)
            ;;

        41)
            logMe "ERROR: Jamf authentication failed while retrieving DDM information for ${computer_id}" >&2
            display_failure_message "Jamf authentication failed."
            return 1
            ;;

        43)
            logMe "ERROR: Insufficient privilege to retrieve DDM information for ${computer_id}" >&2
            display_failure_message "The API client does not have permission to retrieve DDM information."
            return 1
            ;;

        44)
            logMe "INFO: DDM information was not found for ${computer_id}"
            display_failure_message "No DDM information was found for ${computer_id}.<br><br>DDM may not be enabled on this Mac."
            return 1
            ;;

        *)
            logMe "ERROR: Unable to retrieve DDM information for ${computer_id}, status ${ddm_status}" >&2
            display_failure_message "Unable to retrieve DDM information for ${computer_id}."
            return 1
            ;;
    esac

    # Third, extract all the DDM info from this JSON blob

    DDMDevicename=$(jq -r 'first(.statusItems[]?| select(.key == "device.model.marketing-name")| .value) // "N/A"' <<< "$DDMInfo")
    DDMDeviceModel=$(jq -r 'first(.statusItems[]?| select(.key == "device.model.identifier")| .value) // "N/A"' <<< "$DDMInfo")
    DDMDeviceCurrentOSName=$(jq -r 'first(.statusItems[]?| select(.key == "device.operating-system.marketing-name")| .value) // "N/A"' <<< "$DDMInfo")
    DDMDeviceCurrentOSBuild=$(jq -r 'first(.statusItems[]?| select(.key == "device.operating-system.build-version")| .value) // "N/A"' <<< "$DDMInfo")
    DDMBatteryHealth=$(jq -r 'first(.statusItems[]?| select(.key == "device.power.battery-health")| .value) // "N/A"' <<< "$DDMInfo")

    DDMClientSupportedPayload=$(printf '%s' "$DDMInfo" | jq -r '.statusItems[]? |  select(.key == "management.client-capabilities.supported-payloads.declarations.configurations").value' | tr ',' '\n')
    DDMDeviceSecurityCertificates=$(printf '%s' "$DDMInfo" | jq -r '.statusItems[]? |  select(.key == "security.certificate.list").value')
    [[ -z $DDMDeviceSecurityCertificates ]] && DDMDeviceSecurityCertificates="None"
    DDMClientSupportedVersions=$(printf '%s' "$DDMInfo" | jq -r '.statusItems[]? |  select(.key == "management.client-capabilities.supported-versions").value')

    logMe "INFO: Device Name: $DDMDevicename"
    logMe "INFO: Device Model: $DDMDeviceModel"
    logMe "INFO: Current OS Name: $DDMDeviceCurrentOSName"
    logMe "INFO: Current OS Build: $DDMDeviceCurrentOSBuild"
    logMe "INFO: Battery Health: $DDMBatteryHealth"
    logMe "INFO: Client Supported Payloads: $DDMClientSupportedPayload"
    logMe "INFO: Security Certificates: $DDMDeviceSecurityCertificates"
    logMe "INFO: Client Supported Versions: $DDMClientSupportedVersions"

    # Fourth, extract the DDM Software Update info for the machine

    if ! Jamf_retrieve_ddm_softwareupdate_info "$DDMInfo"; then
        logMe "WARNING: Unable to parse DDM software update information for ${computer_id}" >&2
        DDMSoftwareUpdateActive=("Parse Error")
    elif (( ${#DDMSoftwareUpdateActive[@]} == 0 )); then
        DDMSoftwareUpdateActive=("None")
    fi

    logMe "INFO: Software Update Info: ${(j:; :)DDMSoftwareUpdateActive}"


    # Fifth, see if there are any software update failures
    if ! Jamf_retrieve_ddm_softwareupdate_failures "$DDMInfo"; then
        logMe "WARNING: Unable to parse software update failures for ${computer_id}" >&2
        DDMSoftwareUpdateFailures=("Parse Error")
    elif (( ${#DDMSoftwareUpdateFailures[@]} == 0 )); then
        DDMSoftwareUpdateFailures=("None")
    fi

    logMe "INFO: Software Update Failures: ${(j:; :)DDMSoftwareUpdateFailures}"

    # Sixth, extract the DDM blueprint IDs assigned to the machine
    if ! DDMKeys=$(Jamf_retrieve_ddm_keys "$DDMInfo" "management.declarations.configurations"); then
        logMe "ERROR: Unable to retrieve Blueprint configuration data" >&2
        return 1
    fi
    if [[ -z "$DDMKeys" ]]; then
        logMe "INFO: No Blueprint configuration data reported for ${computer_id}"
        DDMKeys='{"value":""}'
    fi

    if ! Jamf_retrieve_ddm_blueprint_statuses "$DDMKeys"; then
        logMe "ERROR: Unable to parse blueprint status for $DDMDevicename" >&2
        return 1
    fi
    
    # For each of the following arrays, we will cross reference the blueprint ID with the cross reference file to get the name of the blueprint if it exists
    #
    # BlueprintSuccess
    # BlueprintFailed
    # BlueprintInvalid
    # BlueprintInactive
    if [[ -f "$DDM_CROSS_REF_FILE" ]]; then
        local item
        crossref_lookup "${DDMBlueprintSuccess[@]}"
        DDMBlueprintSuccess=("${reply[@]}")
        for item in "${DDMBlueprintSuccess[@]}"; do
            [[ -n "$item" ]] || continue
            logMe "INFO: Active Blueprint: $item"
        done

        crossref_lookup "${DDMBlueprintFailed[@]}"
        DDMBlueprintFailed=("${reply[@]}")
        for item in "${DDMBlueprintFailed[@]}"; do
            [[ -n "$item" ]] || continue
            logMe "INFO: Failed Blueprint: $item"
        done

        crossref_lookup "${DDMBlueprintInvalid[@]}"
        DDMBlueprintInvalid=("${reply[@]}")
        for item in "${DDMBlueprintInvalid[@]}"; do
            [[ -n "$item" ]] || continue
            logMe "INFO: Invalid Blueprint: $item"
        done

        crossref_lookup "${DDMBlueprintInactive[@]}"
        DDMBlueprintInactive=("${reply[@]}")
        for item in "${DDMBlueprintInactive[@]}"; do
            [[ -n "$item" ]] || continue
            logMe "INFO: Inactive Blueprint: $item"
        done
    fi

    if (( ${#DDMBlueprintSuccess[@]} > 0 )); then
        active_display="${(j:<br>:)${(@oi)DDMBlueprintSuccess}}"
    else
        active_display="None"
    fi

    if (( ${#DDMBlueprintFailed[@]} > 0 )); then
        failed_display="${(j:<br>:)${(@oi)DDMBlueprintFailed}}"
    else
        failed_display="None"
    fi

    if (( ${#DDMBlueprintInvalid[@]} > 0 )); then
        invalid_display="${(j:<br>:)${(@oi)DDMBlueprintInvalid}}"
    else
        invalid_display="None"
    fi

    if (( ${#DDMBlueprintInactive[@]} > 0 )); then
        inactive_display="${(j:<br>:)${(@oi)DDMBlueprintInactive}}"
        DDMInactiveReason=$(printf '%s' "$DDMKeys" | perl -ne 'print "$1\n" if /code=([^},]+)/')
        [[ -n "$DDMInactiveReason" ]] || DDMInactiveReason="None"

    else
        inactive_display="None"
    fi
    # Lastly, see if there are any invalid blueprints
    if ! Jamf_retrieve_ddm_blueprint_invalid_reason "$DDMKeys"; then
        logMe "WARNING: Unable to parse invalid Blueprint reasons for ${computer_id}" >&2
        DDMBlueprintInvalidReason=("Parse Error")
    elif (( ${#DDMBlueprintInvalidReason[@]} == 0 )); then
        DDMBlueprintInvalidReason=("None")
    fi

    logMe "INFO: Invalid Blueprints: ${(j:; :)DDMBlueprintInvalid}"
    logMe "INFO: Invalid Blueprint Reasons: ${(j:; :)DDMBlueprintInvalidReason}"

    #Show the results and log it
    message="**Device name:** <br>$computer_id<br><br>**Jamf Management ID:**<br>$ID<br><br><br>"
    message+="**Device Info**<br>$DDMDevicename ($DDMDeviceModel)<br>Running: $DDMDeviceCurrentOSName ($DDMDeviceCurrentOSBuild)<br>Battery Health: $DDMBatteryHealth<br>"
    message+="<br><br>**DDM Client Supported Version**<br>$DDMClientSupportedVersions"
    message+="<br><br>**DDM Blueprints Active**<br>${active_display}<br>"
    message+="<br><br>**DDM Blueprints Failed**<br>${failed_display}<br>"
    message+="<br><br>**DDM Blueprint Inactive**<br>${inactive_display}<br>"
    message+="<br><br>**DDM Blueprint Inactive Reason**<br>$DDMInactiveReason<br>"
    message+="<br><br>**DDM Blueprint Invalid**<br>${invalid_display}<br>"
    message+="<br><br>**DDM Blueprint Invalid Reason**<br>${(j:<br>:)DDMBlueprintInvalidReason}<br>"
    message+="<br><br>**DDM Software Update Info**<br>${(j:<br>:)DDMSoftwareUpdateActive}<br>"
    message+="<br><br>**DDM Software Update Failures**<br>${(j:<br>:)DDMSoftwareUpdateFailures}<br>"
    message+="<br><br>**DDM Client Supported Payload**<br>$DDMClientSupportedPayload"
    message+="<br><br>**DDM Security Certificates**<br>$DDMDeviceSecurityCertificates"
    if ! display_results "$message" "$ID" "$action_type" "$computer_id"; then
        logMe "ERROR: Unable to complete DDM results display for ${computer_id}" >&2
        return 1
    fi
 
 
    if [[ -n "$writeTXTFile" ]]; then
        local safe_computer_name
        safe_computer_name=$(sanitize_filenames "$computer_id") || {
            logMe "ERROR: Unable to sanitize export filename for ${computer_id}" >&2
            return 1
        }

        CSV_OUTPUT="${writeTXTFile}/DDM Results for ${safe_computer_name}.txt"
        logMessage="${message//<br>/\\n}"
        clean="${logMessage//\*\*/--}"

        logMe "Export file: $CSV_OUTPUT"

        if ! /usr/bin/printf '%s\n' "$clean" > "$CSV_OUTPUT"; then
            logMe "ERROR: Unable to write TXT export: ${CSV_OUTPUT}" >&2
            return 1
        fi

        if ! set_file_ownership "$CSV_OUTPUT"; then
            logMe "WARNING: Unable to finalize ownership of ${CSV_OUTPUT}" >&2
            return 1
        fi
    fi
}

function display_results ()
{
    local message=$1
    local computer_id=$2
    local action_type=$3
    local ComputerName=$4
    MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --icon "${SD_ICON_FILE}"
        --infobox "${SD_INFO_BOX_MSG}"
        --overlayicon "${OVERLAY_ICON}"
        --infotext "$jamfpro_url"
        --iconsize 128
        --message "Here are the results of the DDM info for this mac:<br><br>$message"
        --messagefont name=Arial,size=14
        --helpmessage "Add this URL prefix to the Blueprint ID to find the Blueprint details<br>${jamfpro_url}/view/mfe/blueprints/"
        --button1text "OK"
        --ontop
        --resizable
        --width 900
        --height 750
    )

    if [[ "$action_type" == "View" ]] && blueprint_links_available; then
        MainDialogBody+=(--button2text "Open BP Links")
    elif [[ "$action_type" == "Sync" ]]; then
        MainDialogBody+=(--button2text "Force Sync")
    fi

    "$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null
    buttonpress=$?
    case "$buttonpress" in
        0)
            return 0
            ;;

        2)
            if [[ "$action_type" == "View" ]]; then
                open_blueprint_links
            elif [[ "$action_type" == "Sync" ]]; then
                logMe "Forcing DDM Sync on system: $computer_id"

                if Jamf_force_ddm_sync "$computer_id"; then
                    message="Sync command successful for system ${ComputerName} (${computer_id}).<br><br>The next time the system checks in, you can view the updated results."

                    "$SW_DIALOG" \
                        --message "$message" \
                        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}" \
                        --bannerimage "${SD_BANNER_IMAGE}" \
                        --bannertitle "${SD_WINDOW_TITLE}" \
                        --icon "${SD_ICON_FILE}" \
                        --overlayicon "${OVERLAY_ICON}" \
                        --ontop
                else
                    display_failure_message "The DDM sync request failed for ${ComputerName}."
                    return 1
                fi
            fi
            ;;

        *)
            logMe "WARNING: Results dialog exited with code ${buttonpress}" >&2
            return 1
            ;;
    esac
}

function blueprint_links_available ()
{
    local item

    for item in "${DDMBlueprintSuccess[@]}" "${DDMBlueprintFailed[@]}" "${DDMBlueprintInactive[@]}" "${DDMBlueprintInvalid[@]}"; do
        [[ -n "$item" && "$item" != "None" ]] && return 0
    done
    return 1
}

function open_blueprint_links ()
{
    local item
    local blueprint_id
    local -aU all_blueprints

    all_blueprints=("${DDMBlueprintSuccess[@]}" "${DDMBlueprintFailed[@]}" "${DDMBlueprintInactive[@]}" "${DDMBlueprintInvalid[@]}")

    for item in "${all_blueprints[@]}"; do
        [[ -n "$item" && "$item" != "None" ]] || continue

        blueprint_id="${item##*\(}"
        blueprint_id="${blueprint_id%\)}"
        [[ -n "$blueprint_id" ]] && open "${jamfpro_url%/}/view/mfe/blueprints/${blueprint_id}"
    done
}

###########################
#
# Smart/Static group functions
#
##########################

function welcomemsg_group ()
{
    # PURPOSE: Export Application Usage for a users / group
    # RETURN: None
    # EXPECTED: None
    local GroupList
    local -a array
    local JAMF_API_KEY="JSSResource/computergroups"

    helpmessage="**Smart/Static Group DDM Scan**<br><br>"
    helpmessage+="Scan computers belonging to a Jamf Pro Smart or Static Group "
    helpmessage+="to examine their Declarative Device Management (DDM) status.<br><br>"
    helpmessage+="**Select Groups**<br>"
    helpmessage+="Choose the Jamf Pro computer group to scan.<br><br>"
    helpmessage+="**Display Results**<br>"
    helpmessage+="Choose which DDM information appears in the results. "
    helpmessage+="Select Everything for the most comprehensive view.<br><br>"
    helpmessage+="**Export All Data to CSV File**<br>"
    helpmessage+="Save detailed scan results to a CSV file for further analysis.<br><br>"
    helpmessage+="**Display Only Matching Systems**<br>"
    helpmessage+="Show only computers matching the selected criteria.<br><br>"
    helpmessage+="**Include SW Update Failures in CSV File**<br>"
    helpmessage+="Include software update failure details in the exported report.<br><br>"
    helpmessage+="**Important Notes**<br>"
    helpmessage+="Smart Groups use Jamf Pro inventory criteria; Static Groups "
    helpmessage+="contain explicitly assigned computers.<br>"
    helpmessage+="Large groups may require additional processing time.<br><br>"
    helpmessage+="**Tip:** Use the Blueprint Deployment Dashboard for fleet-wide "
    helpmessage+="Blueprint deployment statistics and historical comparisons."

    message="**View DDM info from groups**<br><br>You have selected to view information from Smart/Static Groups.<br>Please select the group and display results from the options below:<br><br>"
    message+="*NOTE: If you choose to export the data to a CSV file, it will be created to show the data with more details.*"
    construct_dialog_header_settings "$message" > "${JSON_DIALOG_BLOB}"

    # Read in the Jamf groups and create a dropdown list of them
    if ! tempArray=$(Jamf_retrieve_data_blob "$JAMF_API_KEY" "json"); then
        display_failure_message "Unable to retrieve the Jamf computer group list."
        return 1
    fi
    if ! GroupList=$(jq -c '.computer_groups // empty' <<< "$tempArray"); then
        display_failure_message "Unable to parse the Jamf computer group list."
        return 1
    fi

    if [[ -z "$GroupList" ]]; then
        display_failure_message "Jamf returned an empty computer group list."
        return 1
    fi
    create_dropdown_message_body "" "" "" "first"
    if ! array=$(construct_dropdown_list_items "$GroupList" '.[]'); then
        logMe "ERROR: Unable to construct the Jamf group dropdown values" >&2
        display_failure_message "Unable to construct the Jamf computer group list."
        return 1
    fi

    if [[ -z "$array" ]]; then
        logMe "ERROR: No Jamf computer groups were available for the dropdown" >&2
        display_failure_message "No Jamf computer groups were available."
        return 1
    fi
    create_dropdown_message_body "Select Groups:" "$array"
    create_dropdown_message_body "DDM Results to Display" '"Everything", "Failed Only", "Inactive Only", "Mixed Only", "Invalid Only", "No Errors Only"' "Everything"
    create_dropdown_message_body "" "" "" "last"
    echo ',' >> "${JSON_DIALOG_BLOB}"
    create_checkbox_message_body "" "" "" "" "" "first"
    create_checkbox_message_body "Export all data to CSV File" "exportcsv" "" "true" "false"
    create_checkbox_message_body "Display only matching systems" "filterDisplay" "" "false" "false"
    create_checkbox_message_body "Include Software Update Failures in CSV" "includeSWUFail" "" "true" "false" "last"
    printf '%s\n' '}' >> "$JSON_DIALOG_BLOB"

    if ! jq -e . "$JSON_DIALOG_BLOB" >/dev/null 2>&1; then
        logMe "ERROR: Constructed group selection JSON is invalid" >&2
        display_failure_message "Unable to construct the group selection dialog."
        return 1
    fi
	message=$("$SW_DIALOG" --vieworder "dropdown, checkbox" --json --jsonfile "${JSON_DIALOG_BLOB}" --helpmessage "$helpmessage" 2>/dev/null)
    buttonpress=$?
    case "$buttonpress" in
        0)
            ;;

        2)
            logMe "Group scan canceled by the user."
            return 0
            ;;

        *)
            logMe "WARNING: Group dialog exited with code ${buttonpress}" >&2
            return 1
            ;;
    esac

    jamfGroup=$(printf '%s' "$message" | jq -r '."Select Groups:".selectedValue // empty')
    displayResults=$(printf '%s' "$message" | jq -r '."DDM Results to Display".selectedValue // "Everything"')
    writeCSVFile=$(printf '%s' "$message" | jq -r '.exportcsv // false')
    includeSWUFail=$(printf '%s' "$message" | jq -r '.includeSWUFail // false')
    filterDisplay=$(printf '%s' "$message" | jq -r '.filterDisplay // false')
    if [[ -z "$jamfGroup" ]]; then
        display_failure_message "No Jamf computer group was selected."
        return 1
    fi
    process_group "$jamfGroup" "$displayResults"
}

function process_group ()
{
    local group_selection="${1//\"/}"
    local GroupID="${group_selection%% - *}"
    local GroupName="${group_selection#* - }"
    local JAMF_API_KEY="JSSResource/computergroups/id"
    local computerList
    local numberOfComputers
    local ids_output
    local -a ids
    local result_count
    local parallel_status=0
 
    if ! reset_result_count; then
        display_failure_message "Unable to initialize the results counter."
        return 1
    fi

    GroupID="${GroupID//[[:space:]]/}"

    if [[ "$writeCSVFile" == true ]]; then
        local safe_csv_name
        safe_csv_name=$(sanitize_filenames "$GroupName") || return 1
        CSV_OUTPUT="${CSV_PATH}${safe_csv_name} ($(sanitize_filenames "$displayResults")).csv"

        if ! initialize_csv_file "$CSV_OUTPUT"; then
            display_failure_message "Unable to create the CSV output file."
             return 1
        fi
        logMe "Creating file: $CSV_OUTPUT"
    fi

    logMe "Retrieving DDM Info for group: ${GroupName} (ID: ${GroupID})"

    if ! computerList=$(Jamf_retrieve_data_blob "${JAMF_API_KEY}/${GroupID}" "json"); then
        display_failure_message "Unable to retrieve group ${GroupName}."
        return 1
    fi

    if ! numberOfComputers=$(jq -er '.computer_group.computers | arrays | length' <<< "$computerList"); then
        display_failure_message "The selected group returned an invalid computer list."
        return 1
    fi

    if (( numberOfComputers == 0 )); then
        logMe "INFO: Group ${GroupName} contains no computers."
        display_failure_message "The selected group contains no computers."
        return 0
    fi

    if ! ids_output=$(jq -er '.computer_group.computers[] | .id | select(. != null)' <<< "$computerList"); then
        display_failure_message "Unable to extract computer IDs from ${GroupName}."
        return 1
    fi

    ids=("${(@f)ids_output}")

    if (( ${#ids[@]} != numberOfComputers )); then
        display_failure_message "One or more computers in ${GroupName} did not contain a valid ID."
        return 1
    fi

    logMe "INFO: There are ${numberOfComputers} computers in ${GroupName}"

    if ! create_listitem_list "Retrieving DDM Info from computers that are in group:<br> ${GroupName} ($displayResults)." \
        "json" ".computer_group.computers[].name" "$computerList" "SF=desktopcomputer.and.macbook"
    then
        display_failure_message "Unable to create the group progress dialog."
        return 1
    fi

    Jamf_ensure_valid_token || {
        logMe "ERROR: Unable to obtain a valid Jamf API token" >&2
        return 1
    }
    # Execute parallel tasks

    execute_in_parallel "group" "${ids[@]}" || parallel_status=$?

    result_count=$(get_result_count)

    if (( parallel_status != 0 )); then
        logMe "WARNING: One or more group workers failed" >&2
        update_display_list "progress" "" "" "" "Processed ${numberOfComputers} systems | Matching results: ${result_count} | Some workers failed" 100
    else
        update_display_list "progress" "" "" "" "Processed ${numberOfComputers} of ${numberOfComputers} | Matching results: ${result_count}" 100 
    fi

    update_display_list "buttonenable"

    [[ -n "$DIALOG_PROCESS" ]] && wait "$DIALOG_PROCESS"
    if [[ "$writeCSVFile" == true && -n "$CSV_OUTPUT" && -f "$CSV_OUTPUT" ]]; then
        if ! set_file_ownership "$CSV_OUTPUT"; then
            logMe "WARNING: Unable to finalize ownership of ${CSV_OUTPUT}" >&2
        fi
    fi

    return "$parallel_status"
}

function process_group_computer () 
{
    local JAMF_API_KEY2="api/v4/computers-inventory"
    local ID="$1"
    local statusmessage="No BP errors found"
    local DDMInfo
    local DDMKeys
    local sanitized_bpmixed=""
    local sanitized_clean_swu=""
    local sanitized_bpfailed=""
    local sanitized_bpinactive=""
    local sanitized_inactive_reason=""
    local sanitized_bpinvalid=""
    local sanitized_bpinvalid_reason=""
    local JSONblob
    local csvBlueprintStatus
    local canWrite=false
    local name managementId 
    local lastUpdateTime 
    local liststatus
    local DDMDeviceCurrentOSName
    local DDMInactiveReason
    local -aU DDMBlueprintMixed=()
    local -aU inactiveOnlyBlueprints=()
    local item
    liststatus="success"

    # Extract info from Computer Inventory

    if ! JSONblob=$(Jamf_retrieve_data_blob "$JAMF_API_KEY2/$ID?section=GENERAL" "json"); then
        logMe "ERROR: Unable to retrieve inventory record for computer ID ${ID}" >&2
        return 1
    fi

    if [[ -z "$JSONblob" ]]; then
        logMe "ERROR: Empty inventory response for computer ID ${ID}" >&2
        return 1
    fi

    name=$(printf "%s" "$JSONblob" | jq -r '.general.name // empty')
    [[ -n "$name" ]] || name="Computer ID ${ID}"

    managementId=$(printf '%s' "$JSONblob" | jq -r '.general.managementId // empty')

    if [[ -z "$managementId" ]]; then
        logMe "ERROR: No management ID returned for ${name}" >&2
        update_display_list "Update" "" "$name" "Management ID unavailable" "error"
        return 1
    fi

    DDMInfo=$(Jamf_get_DDM_info "$managementId")
    local ddm_status=$?

    case "$ddm_status" in
        0)
            ;;

        41)
            logMe "ERROR: Jamf authentication failed while retrieving DDM information for ${name}" >&2
            update_display_list "Update" "" "$name" "Jamf authentication failed" "error"
            return 1
            ;;

        43)
            logMe "ERROR: Insufficient privilege to retrieve DDM information for ${name}" >&2
            update_display_list "Update" "" "$name" "Insufficient API privilege" "error"
            return 1
            ;;

        44)
            logMe "INFO: DDM information was not found for ${name}"
            update_display_list "Update" "" "$name" "DDM may not be active" "error"
            return 0
            ;;

        *)
            logMe "ERROR: Unable to Retrieve DDM information for ${name} status ${ddm_status}" >&2
            update_display_list "Update" "" "$name" "Unable to retrieve DDM info" "error"
            return 1
            ;;
    esac

    if ! DDMKeys=$(Jamf_retrieve_ddm_keys "$DDMInfo" "management.declarations.configurations"); then
        logMe "ERROR: Unable to retrieve Blueprint configuration data for ${name}" >&2
        update_display_list "Update" "" "$name" "Unable to parse BP data" "error"
        return 1
    fi

    # A valid DDM response may contain no Blueprint configuration data.
    # Supply an empty value so the Blueprint parser returns empty arrays
    # instead of treating the computer as a failed worker.
    if [[ -z "$DDMKeys" ]]; then
        logMe "INFO: No Blueprint configuration data reported for ${name}"
        DDMKeys='{"value":""}'
    fi

    lastUpdateTime=$(jq -r 'first(.statusItems[]? | select(.key == "softwareupdate.failure-reason.reason") | .lastUpdateTime) // "N/A"' <<< "$DDMInfo")
    DDMDeviceCurrentOSName=$(jq -r 'first(.statusItems[]? | select(.key == "device.operating-system.marketing-name") | .value) // "N/A"' <<< "$DDMInfo")

    if ! Jamf_retrieve_ddm_blueprint_statuses "$DDMKeys"; then
        logMe "ERROR: Unable to parse Blueprint status for ${name}" >&2
        update_display_list "Update" "" "$name" "Unable to parse BP status" "error"
        return 1
    fi

    if ! Jamf_retrieve_ddm_softwareupdate_failures "$DDMInfo"; then
        logMe "WARNING: Unable to parse software update failures for ${name}" >&2
        DDMSoftwareUpdateFailures=("Parse Error")
    fi

    if ! Jamf_retrieve_ddm_blueprint_invalid_reason "$DDMKeys"; then
        logMe "WARNING: Unable to parse invalid Blueprint reasons for ${name}" >&2
        DDMBlueprintInvalidReason=("Parse Error")
    fi

    # A Blueprint found in both Active and Inactive is Mixed.
 
    for item in "${DDMBlueprintSuccess[@]}"; do
        if array_contains "$item" "${DDMBlueprintInactive[@]}"; then
            DDMBlueprintMixed+=("$item")
        fi
    done
    

    # Build a separate array containing only truly inactive Blueprints.
    for item in "${DDMBlueprintInactive[@]}"; do
        if ! array_contains "$item" "${DDMBlueprintMixed[@]}"; then
            inactiveOnlyBlueprints+=("$item")
        fi
    done

    local -a status_parts=()

    (( ${#DDMBlueprintInvalid[@]} > 0 )) && status_parts+=("Invalid: ${#DDMBlueprintInvalid[@]}")
    (( ${#DDMBlueprintFailed[@]} > 0 )) && status_parts+=("Failed: ${#DDMBlueprintFailed[@]}")
    (( ${#DDMBlueprintMixed[@]} > 0 )) && status_parts+=("Mixed: ${#DDMBlueprintMixed[@]}")
    (( ${#inactiveOnlyBlueprints[@]} > 0 )) && status_parts+=("Inactive: ${#inactiveOnlyBlueprints[@]}")

    if (( ${#status_parts[@]} == 0 )); then
        liststatus="success"
        statusmessage="No BP errors found"
    else
        statusmessage="${(j:, :)status_parts}"
        if (( ${#DDMBlueprintInvalid[@]} > 0 )); then
            liststatus="error"
        elif (( ${#DDMBlueprintFailed[@]} > 0 )); then
            liststatus="fail"
        elif (( ${#inactiveOnlyBlueprints[@]} > 0 )); then
            liststatus="fail"
        else
            # Mixed-only is deployed, but contains mixed declaration states.
            liststatus="pending"
        fi
    fi

    # Eval criteria

    canWrite=false

    case "$displayResults" in
        "Failed Only")          (( ${#DDMBlueprintFailed[@]} > 0 )) && canWrite=true ;;
        "Inactive Only")        (( ${#inactiveOnlyBlueprints[@]} > 0 )) && canWrite=true ;;
        "Mixed Only")           (( ${#DDMBlueprintMixed[@]} > 0 )) && canWrite=true ;;
        "Invalid Only")         (( ${#DDMBlueprintInvalid[@]} > 0 )) && canWrite=true ;;
        "No Errors Only")
            if (( ${#DDMBlueprintFailed[@]} == 0 &&
                ${#DDMBlueprintInvalid[@]} == 0 &&
                ${#inactiveOnlyBlueprints[@]} == 0 &&
                ${#DDMBlueprintMixed[@]} == 0 ))
            then
                canWrite=true
            fi
            ;;
        "Everything")           canWrite=true ;;
        *)                      logMe "WARNING: Unknown group display filter: ${displayResults}" >&2 ;;
    esac
    # Either show or delete the item based on the selected criteria.

    if [[ "$filterDisplay" == true && "$canWrite" != true ]]; then
        update_display_list "delete" "$name"
    else
        update_display_list "Update" "" "$name" "$statusmessage" "$liststatus"
    fi

    logMe "$statusmessage on system: $name"

    # Count every matching result, regardless of CSV export.
    if [[ "$canWrite" == true ]]; then
        if ! : > "${RESULTS_DIR}/${ID}"; then
            logMe "ERROR: Unable to record matching result for ${name}" >&2
            return 1
        fi
    fi

    # Stop here when CSV export is not requested.
    if [[ "$writeCSVFile" != true ]]; then
        if [[ "$canWrite" == true ]]; then
            printf 'INFO: System: %s - ManagementID: %s - Status: %s\n' "$name" "$managementId" "$statusmessage"
        fi
        return 0
    fi

    [[ "$includeSWUFail" == false ]] && DDMSoftwareUpdateFailures=()

    sanitized_clean_swu="${(j: | :)DDMSoftwareUpdateFailures}"
    sanitized_bpfailed="${(j: | :)DDMBlueprintFailed}"
    sanitized_bpinactive="${(j: | :)inactiveOnlyBlueprints}"
    sanitized_bpinvalid="${(j: | :)DDMBlueprintInvalid}"
    sanitized_bpinvalid_reason="${(j: | :)DDMBlueprintInvalidReason}"
    sanitized_bpmixed="${(j: | :)DDMBlueprintMixed}"

    if (( ${#inactiveOnlyBlueprints[@]} > 0 )); then
        DDMInactiveReason=$(printf '%s' "$DDMKeys" | perl -ne 'print "$1\n" if /code=([^},]+)/' )
        [[ -n "$DDMInactiveReason" ]] || DDMInactiveReason="None"
        sanitized_inactive_reason="${DDMInactiveReason//,/;}"
    fi

    local -a csv_status_parts=()

    (( ${#DDMBlueprintInvalid[@]} > 0 )) && csv_status_parts+=("Invalid")
    (( ${#DDMBlueprintFailed[@]} > 0 )) && csv_status_parts+=("Failed")
    (( ${#DDMBlueprintMixed[@]} > 0 )) && csv_status_parts+=("Mixed")
    (( ${#inactiveOnlyBlueprints[@]} > 0 )) && csv_status_parts+=("Inactive")
    if (( ${#csv_status_parts[@]} == 0 )); then
        csvBlueprintStatus="No BP errors found"
    else
        csvBlueprintStatus="${(j:;:)csv_status_parts}"
    fi

    # Write out this info to the CSV file
    if [[ "$canWrite" == true ]]; then
        if ! append_csv_row "$name" "$managementId" "$DDMDeviceCurrentOSName" "$lastUpdateTime" "$csvBlueprintStatus" "$sanitized_bpfailed" "$sanitized_bpinactive" "$sanitized_bpmixed" "$sanitized_inactive_reason" "$sanitized_bpinvalid" \
        "$sanitized_bpinvalid_reason" "$sanitized_clean_swu"; then
            logMe "ERROR: Failed writing CSV row for $name" >&2
            return 1
        fi
    fi
}

###########################
#
# Force Sync functions
#
##########################

function welcomemsg_forcesync ()
{
    message="**Force Sync Individual System**<br><br>Please enter the serial or hostname of the device you wish to see the DDM information for.  The results for Software Updates, Active & Failed Blueprints, as well as any error messages will be displayed.<br><br>"
    message+="There will be an option to force sync DDM data to the machine on the next screen."
    MainDialogBody=(
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --icon "${SD_ICON_FILE}"
        --infobox "${SD_INFO_BOX_MSG}"
        --overlayicon "${OVERLAY_ICON}"
        --iconsize 128
        --infotext "$jamfpro_url"
        --message "$message"
        --messagefont name=Arial,size=17
        --vieworder "dropdown,textfield"
        --textfield "Device,required"
        --selecttitle "Search By,required"
        --checkboxstyle switch
        --selectvalues "Serial Number, Hostname"
        --selectdefault "Hostname"
        --button1text "Continue"
        --button2text "Cancel"
        --ontop
        --height 520
        --json
        --moveable
    )

    message=$("$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null )
    buttonpress=$?
    case "$buttonpress" in
        0)
            ;;

        2)
            logMe "Force Sync lookup canceled by the user."
            return 0
            ;;

        *)
            logMe "WARNING: Force Sync dialog exited with code ${buttonpress}" >&2
            return 1
            ;;
    esac
    search_type=$(printf '%s' "$message" | jq -r '."Search By".selectedValue // empty')
    computer_id=$(printf '%s' "$message" | jq -r '.Device')
    process_individual "$search_type" "$computer_id" "Sync"
}

####################################################################################################
#
# Main Script
#
####################################################################################################
autoload 'is-at-least'
zmodload zsh/parameter

typeset -g api_token
typeset -g jamfpro_url
typeset -g computer_id
typeset -gaU DDMSoftwareUpdateActive
typeset -gaU DDMSoftwareUpdateFailures
typeset -gaU DDMBlueprintInactive
typeset -gaU DDMBlueprintSuccess
typeset -gaU DDMBlueprintInvalid
typeset -gaU DDMBlueprintFailed
typeset -gaU DDMBlueprintInvalidReason
typeset -g LOGGED_IN_USER=""
typeset -g USER_DIR=""
typeset -g USER_UID=""
typeset -g SD_FIRST_NAME=""
typeset -g JSON_DIALOG_BLOB=""
typeset -g DIALOG_COMMAND_FILE=""
typeset -g TMP_FILE_STORAGE=""
typeset -g CSV_LOCK_DIR=""
typeset -g DIALOG_LOCK_DIR=""
typeset -g DDM_CROSS_REF_FILE=""
typeset -g CSV_PATH=""
typeset -g CSV_OUTPUT=""
typeset -g RESULTS_DIR=""
typeset -g blueprintID=""
typeset -g blueprintName=""
typeset -g displayResults=""
typeset -g filterDisplay=false
typeset -g includeSWUFail=false
typeset -g writeCSVFile=false
typeset -g writeTXTFile=""
typeset -ga reply=()
typeset -ga CURL_ARGS
typeset -g DIALOG_PROCESS=""

typeset -g CSV_HEADER="System,ManagementID,Current OS,SW Update Failure Last Update,Status,Blueprint Failed IDs,Blueprint Inactive IDs,Blueprint Mixed IDs,Inactive Reason,Blueprint Invalid IDs,Invalid Reason,Software Update Failures"


check_for_sudo || cleanup_and_exit 1
initialize_user_context || cleanup_and_exit 1
create_log_directory || cleanup_and_exit 1
check_swift_dialog_install || cleanup_and_exit 1
check_support_files || cleanup_and_exit 1
Jamf_get_server || cleanup_and_exit 1
Jamf_check_connection || cleanup_and_exit 1
Jamf_check_credentials || cleanup_and_exit 1
make_temp_files || cleanup_and_exit 1
create_infobox_message

OVERLAY_ICON=$(Jamf_which_self_service)

# Automatically refresh Blueprint mappings when Platform API is available.
Jamf_refresh_blueprint_crossref

# Show the welcome message and give the user some options
while true; do
    computer_id=""
    DDMOption=""
    message=""
    buttonpress=0

    blueprintID=""
    blueprintName=""
    displayResults=""
    filterDisplay=false
    includeSWUFail=false
    writeCSVFile=false
    writeTXTFile=""
    CSV_OUTPUT=""

    DDMSoftwareUpdateActive=()
    DDMSoftwareUpdateFailures=()
    DDMBlueprintInvalid=()
    DDMBlueprintInactive=()
    DDMBlueprintSuccess=()
    DDMBlueprintFailed=()
    DDMBlueprintInvalidReason=()

    welcomemsg
    [[ "$DDMOption" == "quit" ]] && cleanup_and_exit 0

    if [[ "$DDMOption" == "Manage Cross Reference File" ]]; then
        welcomemsg_crossreference
        continue
    fi
    # Blueprint Deployment Dashboard uses the Jamf Platform API.
    # Do not request a Jamf Pro token for this operation.

    if [[ "$DDMOption" == "Blueprint Deployment Dashboard" ]]; then

        logMe "INFO: Launching Platform API Blueprint Dashboard."

        if ! welcomemsg_blueprint_dashboard; then
            logMe "WARNING: Blueprint Deployment Dashboard ended with an error."
        fi

        continue
    fi


    # Select OAuth client-credentials authentication when the supplied
    # Client ID is UUID-formatted; otherwise use Jamf bearer-token authentication.
    case "$JAMF_TOKEN" in
        new)
            if ! Jamf_get_access_token; then
                display_failure_message "Unable to obtain a Jamf OAuth access token."
                continue
            fi
            ;;

        classic)
            if ! Jamf_get_classic_api_token; then
                display_failure_message "Unable to obtain a Jamf bearer token."
                continue
            fi
            ;;

        *)
            logMe "ERROR: Unknown Jamf authentication mode: ${JAMF_TOKEN}" >&2
            display_failure_message "The Jamf authentication mode is invalid."
            continue
            ;;
    esac

    typeset -i operation_status=0

    case "$DDMOption" in

        *"Force Sync"*)
            welcomemsg_forcesync || operation_status=$?
            ;;

        *"View Single"*)
            welcomemsg_individual || operation_status=$?
            ;;

        *"Group"*)
            welcomemsg_group || operation_status=$?
            ;;

        *"Blueprint"*)
            welcomemsg_blueprint || operation_status=$?
            ;;

        *)
            logMe "ERROR: Invalid option selected: ${DDMOption}" >&2
            cleanup_and_exit 1
            ;;

    esac

    if ! Jamf_invalidate_token; then
        logMe "WARNING: Unable to invalidate the Jamf token" >&2
    fi

    if (( operation_status != 0 )); then
        logMe "WARNING: Selected operation ended with status ${operation_status}" >&2
    fi
done
