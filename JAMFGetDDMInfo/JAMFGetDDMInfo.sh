#!/bin/zsh --no-rcs

# Prevent shell tracing from contaminating structured output captured
# through command substitution.
unsetopt XTRACE
#
# GetDDMInfo.sh
#
# by: Scott Kendall
#
# Written: 01/03/2023
# Last updated: 12/14/2026
#
# Script Purpose: Retrieve the DDM info for Jamf devices
#
# 0.1 - Initial
# 0.2 - had to add "printf '%s' $1" before each of the jq commands to strip out non-ascii characters (it would cause jq to crash) - Thanks @RedShirt
#       Script can now perform functions based on SmartGroups
# 0.3 - Put error trap in Jamf API calls to see if returns "INVALID_PRIVILEGE""
# 0.4 - Optimized some loop routines and put in more error trapping.  Add feature to include DDM Software Failures in CSV report / Optimized Jamf functions for faster processing
# 0.5 - Added support for both smart & static groups (had to use the Classic API to do this)
#       Added Verbal description of Blueprint activation failures
#       Took advantage of some AI Tools to optimize the "common" section and optimize more Jamf functions
#       Removed the extra verbiage at the end of the Blueprint IDs
#       Added button to open the Blueprint links in your browser
# 0.6 - Add more safety net around the JQ command to make sure it won't error out.
#       More detailed reporting in CSV file
#       Reported if DDM is not enabled on a system.
# 0.7 - Background processing!  Major speed improvement
#       Progress during list items to show actual progress
# 0.8	Preliminary support for blueprints
#       Several GUI enhancements, including verbiage and typos
#       Ability to choose export location for Individual systems
#       Report on more DDM fields
# 0.9 - Got the scan for blueprints feature working (fully multitasking aware)
#       Added option to show success and/or failed on blueprint scan
#       Made minor GUI changes
#       Show dialog notification during long inventory retrievals
# 1.0RC1 - Added more DDM reporting details (current Model #, Current OS, Security Certificates)
#       More JQ error trapping
# 1.0RC2 - more JQ error trapping
#       Added Current OS to CSV reports
#       Moved Jamf Token process inside of main loop to make sure it gets renewed after each selection
#       Added BP Name (optional) so you can name your CSV file
#       Cleaned up the output TXT file for individual systems
# 1.0RC3 - Added more Jamf error trapping
#       Add option to Force Sync DDM commands
#       Converted the output of the DDM Supported Payloads into a more readable format
# 1.0RC4 - Fixed reporting for blueprint not found when scanning for blueprint IDs
#       Add invalid blueprint information to system display and CSV output file
#       Significant rework of logic to determine valid, invalid or unknown deployments
# 1.0RC5 - Fixed issue of failed blueprints not returning correct results when doing a blueprint scan
#       Added option for cross reference file so you can associate Blueprint IDs to Names and it will show the name results during scans
#       Updated SD Version requirements to 3.1.0
#       Added ability to set subtitle, color, and padding from defaults file
# 1.0RC6 - Added extensive logging and comments
#       Added centralized cleanup traps
#       Added thread-safe CSV writes
#       Added thread-safe SwiftDialog command writes
#       Added background worker failure tracking
#       Added reliable dialog process waiting
#       Added HTTP and JSON validation for DDM API calls
#       Added Force Sync support
#       Added Blueprint friendly-name cross-reference support
#       Added Failed, Invalid, Active, Inactive, Mixed, and Not Found result classifications
#       Added result-specific Blueprint filtering
#       Added display-only-matching behavior
#       Added consistent CSV and display classifications
#       Added CSV field escaping
#       Improved Jamf group dropdown construction
#       Corrected initial SwiftDialog list-item status values
#       Prevented empty progress commands during list updates
#       Improved handling of missing DDM data and management IDs
# 1.0 - Production release
#       Finalized Blueprint Active, Inactive, Mixed, Failed, Invalid, and Not Found classifications
#       Finalized Blueprint and group filtering
#       Finalized thread-safe CSV and SwiftDialog output
#       Finalized result counters, API validation, cleanup, and error handling
# 1.1 - Added support for mulitple JAMF servers
#       Finalized Blueprint and Smart/Static Group filtering and result counts
#       Improved DDM, Blueprint, and Software Update parsing and error handling
#       Added handling for missing Blueprint configuration data and DDM status
#       Added Parse Error reporting to distinguish parsing failures from valid empty results
#       Updated computer inventory retrieval to the Jamf Pro API v4 endpoint
#       Improved Jamf API authentication, token validation, renewal, and cleanup
#       Improved paginated inventory retrieval and parallel processing
#       Added thread-safe CSV and SwiftDialog command-file writes
#       Added background worker failure tracking and reliable progress reporting
#       Improved CSV escaping, filename sanitization, file ownership, and permissions
#       Improved individual DDM reporting for device, OS, Software Update, and Blueprint information
#       Improved Blueprint cross-reference, invalid, inactive, and Mixed status reporting
#       Improved SwiftDialog list, dropdown, progress, and result handling
#       Added safer temporary files, locking, cleanup, and startup validation
#       Improved logging and error handling throughout
# 1.2 - Added optional Jamf Platform API integration for Blueprint discovery
#       Added separate Platform API OAuth authentication and credentials
#       Added automatic Blueprint cross-reference generation at startup
#       Added paginated Blueprint retrieval with JSON and inventory validation
#       Added atomic cross-reference file updates with failure protection
#       Added Blueprint selection dropdown using friendly names and UUIDs
#       Improved SwiftDialog Blueprint selection and cross-reference management
#
######################################################################################################
#
# Global "Common" variables
#
######################################################################################################

export PATH=/usr/bin:/bin:/usr/sbin:/sbin
MAIN_PID=$$
SCRIPT_NAME="GetDDMInfo"
SCRIPT_VERSION="1.2"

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

SD_WINDOW_TITLE="Retrieve Jamf DDM Info"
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

    cleanup_files
    exit "$exit_code"
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM
trap 'cleanup_files' EXIT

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
        "infotext": "'$SCRIPT_VERSION'",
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
    helpmessageurl="https://support.apple.com/guide/deployment/intro-to-declarative-device-management-depb1bab77f8/web"
    helpmessage="Apple's Declarative Device Management (DDM) is a modern, autonomous management framework<br>"
    helpmessage+="that allows Apple devices (iOS, iPadOS, macOS) to proactively apply settings, enforce <br>"
    helpmessage+="security policies, and report status changes without constant, synchronous polling from an<br>"
    helpmessage+="MDM server. It enhances performance and scalability by enabling devices to act independently<br>"
    helpmessage+="based on predefined, locally stored declarations.<br><br>Apple's official documentation:<br><br>$helpmessageurl"

    message="${SD_DIALOG_GREETING} ${SD_FIRST_NAME}, You can choose to search all of your computers for a Blueprint ID, a single computer's Declarative Device Management (DDM) status, or a smart/static group "
    message+="for each computer's DDM status.<br><br>After your selection, another menu will appear with more options."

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
        --selecttitle "DDM Action (Read / Sync):",radio --selectvalues "Scan Blueprint ID, View Single System, Scan Smart/Static Group, Force Sync Single System, Manage Cross Reference File"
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

###########################
#
# Populate Cross Reference functions
#
##########################

function welcomemsg_crossreference ()
{
    local DDMCrossRef
    local APIcrossref
    local message
    local retval
    local buttonpress

    logMe "INFO: Preparing Blueprint cross-reference editor"

    # Retrieve Blueprint IDs and names from Jamf Platform API.
    if APIcrossref=$(Jamf_populate_blueprint_crossref); then

        DDMCrossRef="$APIcrossref"

        logMe "INFO: Blueprint cross-reference populated from Jamf API"

        message="**Populate Cross Reference File**<br><br>"
        message+="Blueprint IDs and names have been automatically retrieved from the Jamf Platform API.<br><br>"
        message+="Review the entries below before saving. You can manually edit the Blueprint names if necessary.<br><br>"
        message+="**Cross-reference file:** ${DDM_CROSS_REF_FILE}<br><br>"

    else

        logMe "WARNING: Platform API retrieval failed. Loading existing cross-reference file."

        DDMCrossRef=$(read_crossref_file)

        message="**Populate Cross Reference File**<br><br>"
        message+="Unable to retrieve Blueprints from the Jamf Platform API.<br><br>"
        message+="Existing cross-reference mappings have been loaded instead.<br><br>"
        message+="**Cross-reference file:** ${DDM_CROSS_REF_FILE}<br><br>"

    fi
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
        --button1text "Save"
        --button2text "Cancel"
        --width 970
        --height 850
        --resizable
    )

    retval=$("$SW_DIALOG" "${MainDialogBody[@]}" 2>/dev/null)
    buttonpress=$?

    if (( buttonpress == 0 )); then

        write_crossref_file "$retval"

    else

        logMe "INFO: Cross-reference update canceled"

    fi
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
    CSV_CONTENT=$(cat "$DDM_CROSS_REF_FILE") # | sed 's/  */ /g' | sed 's/^ //;s/ $//')
    logMe "File '$DDM_CROSS_REF_FILE' loaded into the editor" 1>&2
    printf '%s\n' "$CSV_CONTENT"
}

function write_crossref_file ()
{
    local input_data="$1"
    local clean_string
    local clean_line
    local line
    clean_string="${input_data#crossref : }"
    # Initialize the file
    if ! : > "$DDM_CROSS_REF_FILE"; then
        logMe "ERROR: Unable to create cross-reference file: $DDM_CROSS_REF_FILE" >&2
        display_failure_message "Unable to create the Blueprint cross-reference file."
        return 1
    fi
    if ! /usr/sbin/chown "$USER_UID" "$DDM_CROSS_REF_FILE"
    then
        logMe "WARNING: Unable to assign cross-reference file ownership to ${LOGGED_IN_USER}" >&2
    fi
    if ! chmod 600 "$DDM_CROSS_REF_FILE"; then
        logMe "WARNING: Unable to secure permissions on ${DDM_CROSS_REF_FILE}" >&2
    fi
    # Write each nonempty entry as an LF-terminated line.
    for line in "${(f)clean_string}"; do
        clean_line=$(printf '%s\n' "$line")
        if [[ -n "$clean_line" ]]; then
            printf '%s\n' "$clean_line" >> "$DDM_CROSS_REF_FILE"
        fi
    done
    logMe "Contents written out to: $DDM_CROSS_REF_FILE" 1>&2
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
            reply+=("$item (${xref[$item]})")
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

function welcomemsg_blueprint ()
{
    local blueprint_list
    local use_dropdown=false
    local selected_blueprint
    local blueprint_url
    local manual_result
    local buttonpress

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
    search_type=$(printf '%s' "$message" | jq -r '.SelectedOption')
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
        active_display="${(j:<br>:)DDMBlueprintSuccess}"
    else
        active_display="None"
    fi

    if (( ${#DDMBlueprintFailed[@]} > 0 )); then
        failed_display="${(j:<br>:)DDMBlueprintFailed}"
    else
        failed_display="None"
    fi

    if (( ${#DDMBlueprintInvalid[@]} > 0 )); then
        invalid_display="${(j:<br>:)DDMBlueprintInvalid}"
    else
        invalid_display="None"
    fi

    if (( ${#DDMBlueprintInactive[@]} > 0 )); then
        inactive_display="${(j:<br>:)DDMBlueprintInactive}"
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
    display_results "$message" "$ID" "$action_type" "$computer_id"
 
 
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
        --width 900
        --height 750
        --moveable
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

        blueprint_id="${item%% \(*}"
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


    create_dropdown_message_body "Display results" '"Everything", "Failed Only", "Inactive Only", "Mixed Only", "Invalid Only", "No Errors Only"' "Everything"
    create_dropdown_message_body "" "" "" "last"
    echo ',' >> "${JSON_DIALOG_BLOB}"
    create_checkbox_message_body "" "" "" "" "" "first"
    create_checkbox_message_body "Export all data to CSV File" "exportcsv" "" "true" "false"
    create_checkbox_message_body "Display only matching systems" "filterDisplay" "" "false" "false"
    create_checkbox_message_body "Include SW Update failures in CSV File" "includeSWUFail" "" "true" "false" "last"
    printf '%s\n' '}' >> "$JSON_DIALOG_BLOB"

    if ! jq -e . "$JSON_DIALOG_BLOB" >/dev/null 2>&1; then
        logMe "ERROR: Constructed group selection JSON is invalid" >&2
        display_failure_message "Unable to construct the group selection dialog."
        return 1
    fi
	message=$("$SW_DIALOG" --vieworder "dropdown, checkbox" --json --jsonfile "${JSON_DIALOG_BLOB}" 2>/dev/null)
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
    displayResults=$(printf '%s' "$message" | jq -r '."Display results".selectedValue // "Everything"')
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

    return 0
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
    search_type=$(printf '%s' "$message" | jq -r '.SelectedOption')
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

        *"Populate"*)
            welcomemsg_crossreference || operation_status=$?
            ;;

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
