#!/bin/zsh
#
# by: Scott Kendall
#
# Written: 12/12/2026
# Last updated: 12/14/2026
#
# Script Purpose: Monitor Blueprint deployment status and track deployment progress over time.
#
# 1.0 - Jamf Pro Blueprint deployment reporting via the Jamf Platform API.
#     - Live SwiftDialog dashboard with deployment statistics and progress.
#     - Concurrent API requests with HTTP 429 retry handling.
#     - Deployment health summaries, status indicators, and failures-first sorting.
#     - Blueprint name searching and deployment-health filtering.
#     - CSV export of deployment statistics.
#     - Timestamped JSON snapshots for historical reporting.
#     - Historical comparisons with administrator-selected reporting periods.
#     - Local-time timestamps, detailed logging, and error handling.
#
######################################################################################################
#
# Global "Common" variables
#
######################################################################################################
#set -x 
SCRIPT_NAME="JAMFBlueprintDeployments"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin
LOGGED_IN_USER=$( scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }' )
USER_DIR=$( dscl . -read /Users/${LOGGED_IN_USER} NFSHomeDirectory | awk '{ print $2 }' )
USER_UID=$(id -u "$LOGGED_IN_USER")

FREE_DISK_SPACE=$(/bin/df -g / | awk 'NR == 2 { print $4 }')
MAC_RAM=$(($(sysctl -n hw.memsize) / 1024**3))" GB"
MAC_CPU=$(/usr/sbin/sysctl -n machdep.cpu.brand_string)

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

ICON_FILES="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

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

SD_WINDOW_TITLE="JAMF Blueprint Deployments"
SD_ICON_FILE="SF=chart.bar.xaxis,colour=blue"
OVERLAY_ICON=""
WINDOW_WIDTH=1100

# Trigger installs for Images & icons

SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
DIALOG_INSTALL_POLICY="install_SwiftDialog"
JQ_FILE_INSTALL_POLICY="install_jq"

##################################################
#
# Passed in variables
# 
#################################################               

JAMF_PARAMETER_USER="${3:-}"    #If run from JAMF, this will be the logged in user. If run from terminal, this will be empty (and will use the logged in user)
REGION="${JAMF_REGION:-${4:-us}}"
ENVIRONMENT_ID="${JAMF_ENVIRONMENT_ID:-${5:-}}"
CLIENT_ID="${JAMF_CLIENT_ID:-${6:-}}"
CLIENT_SECRET="${JAMF_CLIENT_SECRET:-${7:-}}"

BASEpath="https://${REGION}.api.jamfcloud.com"

# Determine which Jamf API authentication method is being used.
CLIENT_ID_REGEX='^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$'
[[ "$CLIENT_ID" =~ ${CLIENT_ID_REGEX} ]] && JAMF_TOKEN="new" || JAMF_TOKEN="classic" 


SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
DIALOG_INSTALL_POLICY="install_SwiftDialog"
JQ_INSTALL_POLICY="install_jq"

# Maximum simultaneous Blueprint report requests.
MAX_CONCURRENT=4
BLUEPRINT_FILTER="All Blueprints"
BLUEPRINT_SEARCH=""
REPORT_READY=false
# Historical Blueprint deployment snapshots.
BP_HISTORY_DIR="${SUPPORT_DIR}/BlueprintDeployments/History"
BP_HISTORY_LIMIT=30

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

function make_temp_files ()
{
    TEMP_FILE=$(/usr/bin/mktemp -d /private/tmp/blueprintstatus.XXXXXXXX) || {
        logMe "ERROR: Unable to create SwiftDialog JSON file."
        return 1
    }

    DIALOG_COMMAND_FILE=$(/usr/bin/mktemp "/var/tmp/${SCRIPT_NAME}_cmd.XXXXX") || {
        logMe "ERROR: Unable to create SwiftDialog command file."
        /bin/rm -f -- "$TEMP_FILE"
        TEMP_FILE=""
        return 1
    }
    # SwiftDialog must be able to read the command file.
    if ! /usr/sbin/chown "$USER_UID" "$DIALOG_COMMAND_FILE"; then
        logMe "ERROR: Unable to set command file ownership."
        return 1
    fi

    if ! /bin/chmod 600 "$DIALOG_COMMAND_FILE"; then
        logMe "ERROR: Unable to secure command file."
        return 1
    fi

    # Keep the API working directory private to root.
    if ! /bin/chmod 700 "$TEMP_FILE"; then
        logMe "ERROR: Unable to secure temporary directory."
        return 1
    fi
}

function cleanup_and_exit ()
{
    local exit_code="${1:-0}"

    trap - INT TERM

    [[ -n "${JSON_DIALOG_BLOB:-}" ]] && /bin/rm -f -- "$JSON_DIALOG_BLOB"
    [[ -n "${DIALOG_COMMAND_FILE:-}" ]] && /bin/rm -f -- "$DIALOG_COMMAND_FILE"
    [[ -n "${TEMP_FILE:-}" && -d "$TEMP_FILE" ]] && /bin/rm -rf -- "$TEMP_FILE"

    exit "$exit_code"
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM

function JAMF_get_access_token ()
{
    local response_file=""
    local http_status=""
    local curl_status=0
    local token=""
    local expires_in=0
    
    response_file=$(mktemp "/var/tmp/${SCRIPT_NAME}.token.XXXXX") || {
        logMe "ERROR: Unable to create OAuth response file" >&2
        return 1
    }
    if ! /bin/chmod 600 "$response_file"; then
        logMe "ERROR: Unable to secure OAuth token response file."
        /bin/rm -f -- "$response_file"
        return 1
    fi

    {
        http_status=$(/usr/bin/curl -sS --connect-timeout 10 --max-time 30 -o "$response_file" -w '%{http_code}' \
        -X POST "$BASEpath/auth/token" -H 'Content-Type: application/x-www-form-urlencoded' --data-urlencode 'grant_type=client_credentials' --data-urlencode "client_id=$CLIENT_ID" \
        --data-urlencode "client_secret=$CLIENT_SECRET")

        curl_status=$?

        if (( curl_status != 0 )); then
            logMe "ERROR: OAuth token request failed, curl exit ${curl_status}" >&2
            return 1
        fi

        if [[ "$http_status" != "200" ]]; then
            logMe "ERROR: OAuth token request returned HTTP ${http_status}" >&2
            return 1
        fi

        if ! jq -e . "$response_file" >/dev/null 2>&1; then
            logMe "ERROR: OAuth token response was not valid JSON" >&2
            return 1
        fi

        if ! token=$(jq -er '.access_token | strings | select(length > 0)' "$response_file"); then
            logMe "ERROR: OAuth response did not contain an access token" >&2
            return 1
        fi

        if ! expires_in=$(jq -er '.expires_in | numbers | floor | select(. > 0)' "$response_file"); then
            logMe "ERROR: OAuth response did not contain a valid expires_in value." >&2
            return 1
        fi

        api_token="$token"
        api_token_expires_epoch=$(( EPOCHSECONDS + expires_in ))
        logMe "OAuth access token successfully obtained."
        return 0
    } always {
        /bin/rm -f -- "$response_file"
    }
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
    local headers_file=""

    headers_file="${out}.headers"

    while (( attempt <= max_attempts )); do

        # Clear previous response headers.
        : > "$headers_file"

        http_status=$(/usr/bin/curl -sS --connect-timeout 10 --max-time 60 -D "$headers_file" -o "$out" -w '%{http_code}' -H "Authorization: Bearer $api_token" \
            -H "X-Environment-Id: $ENVIRONMENT_ID" -H 'Accept: application/json' "$BASEpath$path")

        curl_status=$?

        # Preserve existing curl failure handling.
        if (( curl_status != 0 )); then
            logMe "ERROR: Blueprint API request failed: $path (curl exit $curl_status)"
            return 1
        fi

        # Successful response.
        if [[ "$http_status" == "200" ]]; then

            if ! /usr/bin/jq empty "$out"; then
                logMe "ERROR: Invalid JSON returned by $path"
                return 1
            fi

            return 0
        fi

        # Retry only HTTP 429 responses.
        if [[ "$http_status" == "429" ]]; then

            if (( attempt >= max_attempts )); then
                logMe "ERROR: Blueprint API returned HTTP 429 after ${max_attempts} attempts ($path)"
                return 1
            fi

            # Default backoff: 5 seconds, then 10 seconds.
            retry_delay=$(( 5 * (2 ** (attempt - 1)) ))

            # Honor numeric Retry-After headers.
            retry_after=$(/usr/bin/awk 'tolower($1) == "retry-after:" {
                    gsub("\r", "", $2)
                    print $2
                    exit
                }' "$headers_file")

            if [[ "$retry_after" == <-> ]]; then
                retry_delay="$retry_after"
            fi

            # Limit the delay to 60 seconds.
            (( retry_delay > 60 )) && retry_delay=60

            logMe "WARNING: Blueprint API throttled (HTTP 429). Attempt ${attempt}/${max_attempts}; retrying in ${retry_delay}s: $path"

            /bin/sleep "$retry_delay"

            (( attempt++ ))
            continue
        fi

        # All other HTTP errors fail immediately.
        logMe "ERROR: Blueprint API returned HTTP $http_status ($path)"
        return 1

    done

    return 1
}

####################################################################################################
#
# Application Specific Functions
#
####################################################################################################

function error_dialog () 
{
  print -u2 -- "ERROR: $1"
  "$SW_DIALOG" --title "$SD_WINDOW_TITLE" --icon "$SD_ICON_FILE" --message "$1" --button1text Close --width 680 >/dev/null 2>&1
  cleanup_and_exit 1
}

function show_results ()
{
    MainDialogBody=(
        --title "$SD_WINDOW_TITLE"
        --titlefont "shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"
        --ontop
        --icon "$SD_ICON_FILE"
        --iconsize 110
        --bannerimage "$SD_BANNER_IMAGE"
        --subtitle "$BANNER_SUBTITLE"
        --bannertitle "$SD_WINDOW_TITLE"
        --infobox "$SD_INFO_BOX_MSG"
        --message "**Blueprint Deployment Health**<br><br>Retrieving deployment statistics..."
        --width "$WINDOW_WIDTH"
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
        --commandfile "$DIALOG_COMMAND_FILE"

    )

    "$SW_DIALOG" "${MainDialogBody[@]}" &
    DIALOG_PID=$!

    # Allow SwiftDialog to initialize.
    /bin/sleep 0.5

    # Prevent closing the window during retrieval.
    # Disable both buttons during retrieval.
    if [[ "$REPORT_READY" == true ]]; then

        # Results have already been retrieved.
        update_blueprint_dialog
        print -r -- "progress: complete" >> "$DIALOG_COMMAND_FILE"
        print -r -- "progresstext: Completed ${processed} of ${count} Blueprint reports." >> "$DIALOG_COMMAND_FILE"

    else

        # Prevent actions during initial retrieval.
        print -r -- "button1: disable" >> "$DIALOG_COMMAND_FILE"
        print -r -- "button2: disable" >> "$DIALOG_COMMAND_FILE"

    fi
}

function select_blueprint_filter ()
{
    local dialog_output=""
    local dialog_status=0
    local selection=""
    local search_text=""

    dialog_output=$("$SW_DIALOG" \
        --title "Blueprint Options" \
        --icon "$SD_ICON_FILE" \
        --message "Search Blueprints, filter deployment health, or view historical deployment changes." \
        --selecttitle "Deployment Health" \
        --selectvalues "All Blueprints,Failed,Pending,Fully Deployed,Unknown" \
        --selectdefault "$BLUEPRINT_FILTER" \
        --textfield "Blueprint Name,name=BlueprintSearch,prompt=Enter a Filter,value=\"$BLUEPRINT_SEARCH\"" \
        --button1text "Apply" \
        --button2text "Cancel" \
        --infobuttontext "View History" \
        --width 750 \
        --height 500 \
        --json) || dialog_status=$?

        # History was selected.
        if (( dialog_status == 3 )); then
            return 3
        fi

        # Cancel leaves the existing filter and search unchanged.
        (( dialog_status == 0 )) || return 1

    # Retrieve both selections.
    selection=$(print -r -- "$dialog_output" | /usr/bin/jq -r '.SelectedOption // empty') || return 1
    search_text=$(print -r -- "$dialog_output" | /usr/bin/jq -r '.BlueprintSearch // ""') || return 1

    # Validate the selected health category.
    case "$selection" in
        "All Blueprints"|"Failed"|"Pending"|"Fully Deployed"|"Unknown")
            ;;
        *)
            logMe "WARNING: Invalid Blueprint filter selection."
            return 1
            ;;
    esac

    # Apply both selections.
    BLUEPRINT_FILTER="$selection"
    BLUEPRINT_SEARCH="$search_text"

    logMe "INFO: Blueprint health filter: $BLUEPRINT_FILTER"

    if [[ -n "$BLUEPRINT_SEARCH" ]]; then
        logMe "INFO: Blueprint name search: $BLUEPRINT_SEARCH"
    else
        logMe "INFO: Blueprint name search cleared."
    fi

    return 0
}

function update_blueprint_dialog ()
{
    local dialog_commands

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

        # Apply deployment-health and Blueprint-name filters.
        | (
            $sorted
            | map(
                select(
                    (
                        $filter == "All Blueprints" or
                        ($filter == "Failed" and .health == "fail") or
                        ($filter == "Pending" and .health == "pending") or
                        ($filter == "Fully Deployed" and .health == "success") or
                        ($filter == "Unknown" and .health == "error")
                    )
                    and
                    (
                        $search == "" or
                        (.name | ascii_downcase |
                            contains($search | ascii_downcase))
                    )
                )
            )
        ) as $filtered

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

            "**\($count) Blueprints** | " +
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
    ' "$TEMP_FILE/display.jsonl") || {
        logMe "ERROR: Unable to build Blueprint deployment health display."
        return 1
    }

    # Send the sorted list and summary to SwiftDialog.
    print -r -- "$dialog_commands" >> "$DIALOG_COMMAND_FILE"

    # Advance the progress indicator.
    print -r -- "progress: $processed" >> "$DIALOG_COMMAND_FILE"

    return 0
}

function export_blueprint_csv ()
{
    local export_dir="${USER_DIR}/Downloads"
    local export_file=""
    local export_date=""
    local export_count=0

    # Verify the destination directory.
    if [[ ! -d "$export_dir" ]]; then
        logMe "ERROR: Downloads directory does not exist: $export_dir"
        return 1
    fi

    # Create a unique export filename.
    export_date=$(/bin/date '+%Y-%m-%d_%H%M%S')

    export_file=$(/usr/bin/mktemp "${export_dir}/${SCRIPT_NAME}_${export_date}.XXXXXX") || {
        logMe "ERROR: Unable to create CSV export file."
        return 1
    }

    # Secure the export file.
    /bin/chmod 600 "$export_file" || {
        /bin/rm -f -- "$export_file"
        return 1
    }

    # Convert the completed Blueprint results to CSV.
    if ! /usr/bin/jq -rs --arg report_date "$export_date" '

        def csv_safe:
            if type == "string" and test("^[[:space:]]*[=+@-]") then
                "\u0027" + .
            else
                .
            end;

        map(
            . + {
                s: (.success | tonumber?),
                f: (.failed  | tonumber?),
                p: (.pending | tonumber?),
                t: (.total   | tonumber?)
            }
        )

        | map(
            . + {
                health: (
                    if .s == null or
                       .f == null or
                       .p == null or
                       .t == null then
                        "Unknown"
                    elif .f > 0 then
                        "Failed"
                    elif .p > 0 then
                        "Pending"
                    elif .t > 0 and .s == .t then
                        "Fully Deployed"
                    else
                        "Pending"
                    end
                )
            }
        )

        | sort_by(
            (
                if .health == "Failed" then 0
                elif .health == "Pending" then 1
                elif .health == "Fully Deployed" then 2
                else 3
                end
            ),
            -(.f // 0),
            (.name | ascii_downcase)
        )

        | (
            [
                "Blueprint Name",
                "Succeeded",
                "Failed",
                "Pending",
                "Total",
                "Health",
                "Report Date"
            ] | @csv
          ),

          (
            .[] |
            [
                (.name | csv_safe),
                .success,
                .failed,
                .pending,
                .total,
                .health,
                $report_date
            ] | @csv
          )

    ' "$TEMP_FILE/display.jsonl" > "$export_file"; then

        logMe "ERROR: Unable to generate CSV export."
        /bin/rm -f -- "$export_file"
        return 1
    fi

    # Add the CSV extension.
    if ! /bin/mv "$export_file" "${export_file}.csv"; then
        logMe "ERROR: Unable to finalize CSV export."
        /bin/rm -f -- "$export_file"
        return 1
    fi

    export_file="${export_file}.csv"

    # Give ownership to the logged-in user.
    if ! /usr/sbin/chown "$USER_UID" "$export_file"; then
        logMe "ERROR: Unable to set CSV ownership."
        /bin/rm -f -- "$export_file"
        return 1
    fi

    export_count=$(/usr/bin/jq -s 'length' "$TEMP_FILE/display.jsonl")

    if (( export_count != count )); then
        logMe "ERROR: CSV export contains ${export_count} records; expected ${count}."
        /bin/rm -f -- "$export_file"
        return 1
    fi

    logMe "SUCCESS: CSV export created: $export_file"
    logMe "INFO: Exported $export_count Blueprint records."

    return 0
}

function save_blueprint_snapshot ()
{
    local environment_dir=""
    local snapshot_date=""
    local snapshot_time=""
    local snapshot_file=""
    local temp_snapshot=""
    local record_count=0

    # Only save complete reports.
    if (( errors != 0 || processed != count )); then
        logMe "WARNING: Snapshot skipped because Blueprint reporting was incomplete."
        return 1
    fi

    # Verify that the results file exists.
    if [[ ! -s "$TEMP_FILE/display.jsonl" ]]; then
        logMe "ERROR: No Blueprint results available for snapshot."
        return 1
    fi

    # Keep history separated by Jamf environment.
    environment_dir="${BP_HISTORY_DIR}/${ENVIRONMENT_ID}"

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
    ' "$TEMP_FILE/display.jsonl" >/dev/null 2>&1; then

        logMe "ERROR: Blueprint snapshot validation failed."
        /bin/rm -f -- "$temp_snapshot"
        return 1
    fi

    # Generate the historical snapshot.
    if ! /usr/bin/jq -s \
        --arg timestamp "$snapshot_date" \
        --arg environmentId "$ENVIRONMENT_ID" '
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
    ' "$TEMP_FILE/display.jsonl" > "$temp_snapshot"; then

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

    # Retain only the most recent snapshots for this environment.
    local -a snapshots
    local old_snapshot

    snapshots=("${(@f)$(/bin/ls -1t "${environment_dir}"/BlueprintDeployments_*.json(N) 2>/dev/null)}")

    if (( ${#snapshots[@]} > BP_HISTORY_LIMIT )); then

        for old_snapshot in "${snapshots[@]:$BP_HISTORY_LIMIT}"; do
            [[ -f "$old_snapshot" ]] || continue
            /bin/rm -f -- "$old_snapshot"
        done

        logMe "INFO: Old Blueprint snapshots removed according to retention policy."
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
    local history_dir="${BP_HISTORY_DIR}/${ENVIRONMENT_ID}"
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
        --message "Select the earlier deployment snapshot." \
        --selecttitle "Previous Snapshot" \
        --selectvalues "${(j:,:)labels}" \
        --selectdefault "${labels[-2]}" \
        --button1text "Next" \
        --button2text "Cancel" \
        --width 750 \
        --height 350 \
        --json) || return 1

    selected_index=$(print -r -- "$dialog_output" | /usr/bin/jq -er '.SelectedIndex | numbers') || return 1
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
        --message "Select the later deployment snapshot." \
        --selecttitle "Current Snapshot" \
        --selectvalues "${(j:,:)current_choices}" \
        --selectdefault "${current_choices[-1]}" \
        --button1text "Compare" \
        --button2text "Cancel" \
        --width 750 \
        --height 350 \
        --json) || return 1

    selected_index=$(print -r -- "$dialog_output" | /usr/bin/jq -er '.SelectedIndex | numbers') || return 1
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
    local history_dir="${BP_HISTORY_DIR}/${ENVIRONMENT_ID}"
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

    comparison_file="$TEMP_FILE/BlueprintComparison.json"

    # Generate the historical comparison.
    if ! compare_blueprint_snapshots "$previous_snapshot" "$current_snapshot" "$comparison_file"; then
        logMe "DEBUG: Historical comparison:"
        /usr/bin/jq -r '
            "Previous: \(.previousTimestamp)",
            "Current: \(.currentTimestamp)",
            "Elapsed seconds: \(.elapsedSeconds)",
            "Calculated hours: \(.elapsedSeconds / 3600 | floor)",
            "Calculated minutes: \((.elapsedSeconds % 3600) / 60 | floor)"
        ' "$comparison_file" | while IFS= read -r line; do
            logMe "DEBUG: $line"
        done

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
                "**Unchanged:** \($r.summary.unchanged)<br>" +

                "**Data Warnings:** \($r.summary.dataWarnings) | " +
                "**Added:** \($r.summary.added) | " +
                "**Removed:** \($r.summary.removed)<br><br>" +

                "**Change in successful deployments**"
            ),

            listitem: (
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
        --width "$WINDOW_WIDTH" \
        --height 850 \
        --moveable \
        --button1text "Back"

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
    local -a pids
    local -a ids
    local -a names
    local -a files

    local row id name status_file
    local success failed pending total
    local i pid worker_status

    pids=()
    ids=()
    names=()
    files=()

    # Launch requests concurrently.
    for row in "${batch[@]}"; do

        id=$(print -r -- "$row" | /usr/bin/jq -r '.id // empty')
        name=$(print -r -- "$row" | /usr/bin/jq -r '.name // "Unnamed Blueprint"')

        ids+=("$id")
        names+=("$name")

        status_file="$TEMP_FILE/status-${#ids}.json"

        # Use a unique file for each worker in this batch.
        files+=("$status_file")

        logMe "INFO: Starting Blueprint request: ${name}"

        (
            fetch_blueprint_report "$id" "$status_file"
        ) &

        pids+=("$!")
    done

    # Collect results from the launched workers.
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
            logMe "WARNING: Unable to retrieve valid deployment statistics for ${name}."
        fi

        # Preserve the completed result, including the Blueprint ID.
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
            }' >> "$TEMP_FILE/display.jsonl"

        (( processed++ ))

        logMe "INFO: Completed ${processed}/${count} Blueprint reports."

        # Update the live SwiftDialog list.
        update_blueprint_dialog
        print -r -- "progresstext: Completed ${processed} of ${count} Blueprint reports." >> "$DIALOG_COMMAND_FILE"

    done

    batch=()
}

####################################################################################################
#
# Main Script
#
####################################################################################################
autoload -Uz is-at-least
zmodload zsh/datetime

declare api_token
declare api_token_expires_epoch
declare TEMP_FILE
declare args
typeset -a batch
check_for_sudo || cleanup_and_exit 1
create_log_directory || cleanup_and_exit 1
check_swift_dialog_install || cleanup_and_exit 1
check_support_files || cleanup_and_exit 1
make_temp_files || cleanup_and_exit 1
create_infobox_message

[[ "$REGION" == (us|eu|ap) ]] || error_dialog 'Unsupported Jamf region.'
[[ -n "$CLIENT_ID" && -n "$CLIENT_SECRET" && -n "$ENVIRONMENT_ID" ]] || error_dialog 'Missing Jamf API credentials or environment ID.'

JAMF_get_access_token || cleanup_and_exit 1

# Retrieve the BPs from Jamf
JAMF_get_platform_bp '/blueprints/v1/blueprints' "$TEMP_FILE/list.json" || error_dialog 'Could not retrieve Blueprints from Jamf.'
jq -e 'type=="object" and (.results|type=="array") and (.totalCount|type=="number")' "$TEMP_FILE/list.json" >/dev/null || error_dialog 'Unexpected Blueprint list response.'

# Avoid silently displaying a partial inventory.
local_count=$(jq '.results|length' "$TEMP_FILE/list.json")
expected_count=$(jq '.totalCount' "$TEMP_FILE/list.json")
(( local_count == expected_count )) || error_dialog "Jamf returned $local_count of $expected_count Blueprints. Pagination is not yet supported."
jq -c '.results[] | select(.deploymentState.state == "DEPLOYED")' "$TEMP_FILE/list.json" > "$TEMP_FILE/deployed.jsonl"
count=$(wc -l < "$TEMP_FILE/deployed.jsonl" | tr -d ' ')

# Fetch and validate all status reports before displaying a final result.
: > "$TEMP_FILE/display.jsonl"
errors=0
processed=0

logMe "INFO: Found $count deployed Blueprints."
logMe "INFO: Beginning Blueprint deployment report retrieval."
# Open the results window before retrieving reports.
show_results

#
# Process Blueprint reports in parallel batches.
#
batch=()

logMe "INFO: Using up to ${MAX_CONCURRENT} concurrent Blueprint requests."

while IFS= read -r row; do
    batch+=("$row")
    # Process a full batch.
    if (( ${#batch[@]} >= MAX_CONCURRENT )); then
        logMe "INFO: Starting parallel batch of ${#batch[@]} Blueprints."
        process_blueprint_batch
    fi

done < "$TEMP_FILE/deployed.jsonl"

# Process any remaining Blueprints.
if (( ${#batch[@]} > 0 )); then
    logMe "INFO: Processing final batch of ${#batch[@]} Blueprints."
    process_blueprint_batch
fi

logMe "INFO: Blueprint processing completed."
logMe "INFO: Processed ${processed} of ${count} Blueprints with ${errors} report errors."
REPORT_READY=true

# Complete the progress indicator.
print -r -- "progress: complete" >> "$DIALOG_COMMAND_FILE"
print -r -- "progresstext: Completed ${processed} of ${count} Blueprint reports." >> "$DIALOG_COMMAND_FILE"
# Preserve a complete deployment report for historical comparison.
if save_blueprint_snapshot; then
    logMe "INFO: Historical Blueprint snapshot completed."
else
    logMe "WARNING: Historical Blueprint snapshot was not saved."
fi


# Enable the Close button.
# Enable both buttons after all reports are processed.
print -r -- "button1: enable" >> "$DIALOG_COMMAND_FILE"
print -r -- "button2: enable" >> "$DIALOG_COMMAND_FILE"
logMe "INFO: SwiftDialog results are ready."
# Handle results-window actions.
while true; do
    dialog_exit=0
    wait "$DIALOG_PID" || dialog_exit=$?
    case "$dialog_exit" in

        0)
            logMe "INFO: User closed Blueprint deployment report."
            break
            ;;

        2)
            logMe "INFO: User requested CSV export."

            if export_blueprint_csv; then
                "$SW_DIALOG" \
                    --title "$SD_WINDOW_TITLE" \
                    --icon "$SD_ICON_FILE" \
                    --message "Blueprint deployment report successfully exported to your Downloads folder." \
                    --button1text "OK" \
                    --width 650
            else
                "$SW_DIALOG" \
                    --title "$SD_WINDOW_TITLE" \
                    --icon "$SD_ICON_FILE" \
                    --message "Unable to export the Blueprint deployment report. Check the application log for details." \
                    --button1text "OK" \
                    --width 650
            fi

            break
            ;;

        3)
            logMe "INFO: User opened Blueprint Options."
            filter_status=0
            select_blueprint_filter || filter_status=$?
            if (( filter_status == 3 )); then

                # Display historical comparison.
                logMe "INFO: User requested historical comparison."
                show_blueprint_history
            fi

            # Reset the command file for the next results window.
            : > "$DIALOG_COMMAND_FILE"

            # Restore the current deployment dashboard.
            show_results
            ;;


        *)
            logMe "WARNING: SwiftDialog exited with status $dialog_exit."
            break
            ;;

    esac

done

cleanup_and_exit 0
