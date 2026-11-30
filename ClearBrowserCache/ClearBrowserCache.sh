#!/bin/zsh
#
# ClearBrowserCache
#
# by: Scott Kendall
#
# Written: 09/01/2023
# Last updated: 11/30/2026
#
# Script Purpose: Clear all cache/cookies from all browsers currently installed
#
# 1.0 - Initial
# 1.1 - Remove the MAC_HADWARE_CLASS item as it was misspelled and not used anymore...
# 1.2 - Code cleanup
#       Added feature to read in defaults file
#       removed unnecessary variables.
#       Fixed typos
# 1.3 - Fixed window layout for Tahoe & SD v3.0
# 1.4   Changed JAMF 'policy -trigger' to 'JAMF policy -event'
#       Optimized "Common" section for better performance
# 2.0 - Updated SD Version requirements to 3.1.0
#       Added configurable banner subtitle, title color, and padding support from the defaults file
# 2.1 - Added unattended force-clear mode using Jamf parameter 4
#       Added validation of the logged-in user and home directory before destructive operations
#       Added browser shutdown verification with timeout handling before clearing browser data
#       Added multi-profile support for Google Chrome and Microsoft Edge
#       Added preservation and restoration of Chrome and Edge bookmarks, preferences, favicons, and extensions
#       Added Microsoft Teams shutdown handling before clearing Microsoft Edge data
#       Reworked Safari cleanup to target Safari-specific cache, history, cookies, and website data
#       Reworked Firefox cleanup to support multiple profiles and targeted cache, history, cookie, session, and website data removal
#       Added structured SwiftDialog JSON response parsing using plutil
#       Added support for dynamically handling browsers that are not installed
#       Improved temporary file creation, cleanup, and permission handling
#       Improved browser cleanup error handling and propagation of failures to Jamf
#       Added separate logging for interactive and forced browser cleanup modes
#       Improved overall logging, validation, and cleanup workflow

######################################################################################################
#
# Global "Common" variables
#
######################################################################################################

SCRIPT_NAME="ClearBrowserCache"
LOGGED_IN_USER=$( scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }' )
USER_DIR=$( dscl . -read /Users/${LOGGED_IN_USER} NFSHomeDirectory | awk '{ print $2 }' )

FREE_DISK_SPACE=$(($( /usr/sbin/diskutil info / | /usr/bin/grep "Free Space" | /usr/bin/awk '{print $6}' | /usr/bin/cut -c 2- ) / 1024 / 1024 / 1024 ))
MAC_RAM=$(($(sysctl -n hw.memsize) / 1024**3))" GB"
MAC_CPU=$(sysctl -n machdep.cpu.brand_string)

ICON_FILES="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

# Swift Dialog version requirements

SW_DIALOG="/usr/local/bin/dialog"
MIN_SD_REQUIRED_VERSION="3.1.0"

DIALOG_INSTALL_POLICY="install_SwiftDialog"
SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"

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

# Display items (banner / icon)

SD_WINDOW_TITLE="Clear Browser Cache(s)"
SD_INFO_BOX_MSG=""
SD_ICON_FILE=$ICON_FILES"GenericNetworkIcon.icns"

##################################################
#
# Passed in variables
# 
#################################################

JAMF_LOGGED_IN_USER=${3:-"$LOGGED_IN_USER"}    # Passed in by Jamf automatically
SD_FIRST_NAME="${(C)JAMF_LOGGED_IN_USER%%.*}"
FORCE_CLEAR="${4:-}"
case "${FORCE_CLEAR:l}" in
    --force|force|true|yes)
        FORCE_CLEAR=true
        ;;
    *)
        FORCE_CLEAR=false
        ;;
esac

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

    [[ -n "$JSON_OPTIONS" && -f "$JSON_OPTIONS" ]] && /bin/rm -f -- "$JSON_OPTIONS"

    exit "$exit_code"
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM

function make_temp_files()
{
    JSON_OPTIONS=$(/usr/bin/mktemp "/var/tmp/${SCRIPT_NAME}_json.XXXXX") || {
        logMe "ERROR: Unable to create SwiftDialog JSON file."
        return 1
    }

    return 0
}

####################################################################################################
#
# Script Specific Functions
#
####################################################################################################

function display_welcome_message()
{
    local WelcomeMsg=""
    local -a MainDialogBody=()

    local app_safari="/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
    local app_firefox="/Applications/Firefox.app"
    local app_chrome="/Applications/Google Chrome.app"
    local app_edge="/Applications/Microsoft Edge.app"

    # Construct the JSON blob

    WelcomeMsg="${SD_DIALOG_GREETING}, ${SD_FIRST_NAME}. This utility will clear the cache, history & cookies for the browsers that "
    WelcomeMsg+="are installed on your Mac.  Please choose which browser(s) you want to perform "
    WelcomeMsg+="this action on.<br><br>NOTE: Each browser will be quit during this process, and any open tabs will not be preserved."

    echo '{
        "checkbox" : [
            { "label" : "Safari", "checked" : true, "disabled" : false, "icon" : "'${app_safari}'"},' > "${JSON_OPTIONS}"

    # Look for the browsers and if they exist, add them to the JSON blob for display in the dialog.  If they don't exist, then skip them.
    [[ -e "${app_firefox}" ]] && echo '{ "label" : "Firefox", "checked" : true, "disabled" : false, "icon" : "'${app_firefox}'"},' >> "${JSON_OPTIONS}"
    [[ -e "${app_chrome}" ]] && echo '{ "label" : "Google Chrome", "checked" : true, "disabled" : false, "icon" : "'${app_chrome}'"},' >> "${JSON_OPTIONS}"
    [[ -e "${app_edge}" ]] && echo '{ "label" : "Microsoft Edge", "checked" : true, "disabled" : false, "icon" : "'${app_edge}'"},' >> "${JSON_OPTIONS}"

    echo ']}' >>  "${JSON_OPTIONS}"
    if ! /bin/chmod 644 "$JSON_OPTIONS"; then
        logMe "ERROR: Unable to set permissions on SwiftDialog JSON file."
        return 1
    fi

    # Display the message and offer them options

    MainDialogBody=(
        --message "${WelcomeMsg}"
        --icon "${SD_ICON_FILE}"
        --overlayicon computer
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1, offset=${BANNER_TEXT_PADDING}, color=${BANNER_TEXT_COLOR:l}"
        --infobox "${SD_INFO_BOX_MSG}"
        --height 550
        --width 920
        --button1text "Ok"
        --button2text "Cancel"
        --checkboxstyle switch,regular
        --quitkey 0
        --jsonfile "${JSON_OPTIONS}"
        --ontop
        --json
        --moveable
    )
    browser_choice=$("${SW_DIALOG}" "${MainDialogBody[@]}" 2>/dev/null)
    dialog_exit_code=$?
    return 0
}

function clear_firefox()
{
    local firefox_root="${USER_DIR}/Library/Application Support/Firefox/Profiles"
    local firefox_cache_root="${USER_DIR}/Library/Caches/Firefox/Profiles"
    local profile_dir=""
    local profile_name=""
    local cache_profile=""
    local item=""
    local wait_count=0
    local removal_failed=0
    local -a firefox_profiles=()

    local -a delete_files=(
        places.sqlite
        places.sqlite-shm
        places.sqlite-wal
        downloads.sqlite
        formhistory.sqlite
        search-metadata.json
        search.json
        search.sqlite
        cookies.sqlite
        cookies.sqlite-shm
        cookies.sqlite-wal
        signons.sqlite
        sessionstore.bak
        sessionstore.js
    )

    local -a delete_directories=(
        cache2
        Cache
        OfflineCache
        datareporting
        storage
        sessionstore-backups
    )

    logMe "Preparing to clear Firefox cache, history, cookies, and website data."

    #
    # Verify that the Firefox profile directory exists.
    #
    if [[ ! -d "$firefox_root" ]]; then
        logMe "Firefox profile directory was not found. Nothing to clear."
        return 0
    fi

    #
    # Quit Firefox before modifying profile data.
    #
    if /usr/bin/pgrep -x "firefox" >/dev/null 2>&1; then
        logMe "Firefox is currently running. Attempting to quit."

        /usr/bin/osascript \
            -e 'tell application "Firefox" to quit' \
            >/dev/null 2>&1

        # Give Firefox up to 10 seconds to exit cleanly.
        while /usr/bin/pgrep -x "firefox" >/dev/null 2>&1; do
            (( wait_count++ ))

            if (( wait_count >= 20 )); then
                logMe "WARNING: Firefox did not quit within 10 seconds."
                return 1
            fi

            /bin/sleep 0.5
        done

        logMe "Firefox has been closed."
    fi

    #
    # Locate all Firefox profiles.
    #
    firefox_profiles=("${firefox_root}"/*(N/))

    if (( ${#firefox_profiles[@]} == 0 )); then
        logMe "No Firefox profiles were found. Nothing to clear."
        return 0
    fi

    logMe "Found ${#firefox_profiles[@]} Firefox profile(s)."

    #
    # Process each Firefox profile independently.
    #
    for profile_dir in "${firefox_profiles[@]}"; do
        profile_name="${profile_dir:t}"

        logMe "Processing Firefox profile: ${profile_name}"

        #
        # Remove selected profile database files.
        #
        for item in "${delete_files[@]}"; do
            if [[ -e "${profile_dir}/${item}" ]]; then
                logMe "Removing Firefox item: ${profile_name}/${item}"

                if ! /bin/rm -f -- "${profile_dir}/${item}"; then
                    logMe "ERROR: Unable to remove Firefox item: ${profile_name}/${item}"
                    removal_failed=1
                fi
            fi
        done

        #
        # Remove selected profile directories.
        #
        for item in "${delete_directories[@]}"; do
            if [[ -e "${profile_dir}/${item}" ]]; then
                logMe "Removing Firefox directory: ${profile_name}/${item}"

                if ! /bin/rm -rf -- "${profile_dir}/${item}"; then
                    logMe "ERROR: Unable to remove Firefox directory: ${profile_name}/${item}"
                    removal_failed=1
                fi
            fi
        done

        #
        # Firefox also maintains cache data separately under
        # ~/Library/Caches/Firefox/Profiles.
        #
        cache_profile="${firefox_cache_root}/${profile_name}"

        if [[ -d "$cache_profile" ]]; then
            logMe "Removing Firefox cache for profile: ${profile_name}"

            if ! /bin/rm -rf -- "$cache_profile"; then
                logMe "ERROR: Unable to remove Firefox cache for profile: ${profile_name}"
                removal_failed=1
            fi
        fi

        logMe "Finished processing Firefox profile: ${profile_name}"
    done

    #
    # Report the final result.
    #
    if (( removal_failed != 0 )); then
        logMe "ERROR: Firefox cleanup completed with one or more removal failures."
        return 1
    fi

    logMe "Firefox cache, history, cookies, and website data were cleared successfully."
    return 0
}

function clear_safari()
{
    local safari_data="${USER_DIR}/Library/Safari"
    local safari_cache="${USER_DIR}/Library/Caches/com.apple.Safari"
    local safari_container="${USER_DIR}/Library/Containers/com.apple.Safari/Data"
    local safari_webkit="${USER_DIR}/Library/WebKit/com.apple.Safari"
    local safari_cookie_file="${USER_DIR}/Library/Cookies/Cookies.binarycookies"
    local item=""
    local wait_count=0
    local removal_failed=0

    local -a safari_files=(
        "${safari_data}/History.db"
        "${safari_data}/History.db-lock"
        "${safari_data}/History.db-shm"
        "${safari_data}/History.db-wal"
        "${safari_data}/CloudTabs.db"
        "${safari_data}/CloudTabs.db-shm"
        "${safari_data}/CloudTabs.db-wal"
        "${safari_data}/PerSitePreferences.db"
        "${safari_data}/PerSitePreferences.db-shm"
        "${safari_data}/PerSitePreferences.db-wal"
        "${safari_data}/Downloads.plist"
        "${safari_cookie_file}"
    )

    local -a safari_directories=(
        "${safari_data}/Favicon Cache"
        "${safari_data}/Touch Icons Cache"
        "${safari_data}/LocalStorage"
        "${safari_cache}"
        "${safari_container}/Library/Caches/com.apple.Safari"
        "${safari_container}/Library/WebKit/WebsiteData"
        "${safari_webkit}/WebsiteData"
    )

    logMe "Preparing to clear Safari cache, history, cookies, and website data."

    #
    # Quit Safari before modifying its databases.
    #
    if /usr/bin/pgrep -x "Safari" >/dev/null 2>&1; then
        logMe "Safari is currently running. Attempting to quit."

        /usr/bin/osascript -e 'tell application "Safari" to quit' >/dev/null 2>&1

        # Give Safari up to 10 seconds to exit cleanly.
        while /usr/bin/pgrep -x "Safari" >/dev/null 2>&1; do
            (( wait_count++ ))

            if (( wait_count >= 20 )); then
                logMe "WARNING: Safari did not quit within 10 seconds."
                return 1
            fi

            /bin/sleep 0.5
        done

        logMe "Safari has been closed."
    fi

    #
    # Remove Safari database files.
    #
    for item in "${safari_files[@]}"; do
        if [[ -e "$item" ]]; then
            logMe "Removing Safari file: ${item}"

            if ! /bin/rm -f -- "$item"; then
                logMe "ERROR: Unable to remove Safari file: ${item}"
                removal_failed=1
            fi
        fi
    done

    #
    # Remove Safari cache and website-data directories.
    #
    for item in "${safari_directories[@]}"; do
        if [[ -e "$item" ]]; then
            logMe "Removing Safari directory: ${item}"

            if ! /bin/rm -rf -- "$item"; then
                logMe "ERROR: Unable to remove Safari directory: ${item}"
                removal_failed=1
            fi
        fi
    done

    #
    # Report the final result.
    #
    if (( removal_failed != 0 )); then
        logMe "ERROR: Safari cleanup completed with one or more removal failures."
        return 1
    fi

    logMe "Safari cache, history, cookies, and website data were cleared successfully."
    return 0
}

function clear_chrome()
{
    local chrome_root="${USER_DIR}/Library/Application Support/Google/Chrome"
    local profile_dir=""
    local profile_name=""
    local backup_dir=""
    local item=""
    local -a keep_list=(Preferences Bookmarks Bookmarks.bak Favicons)
    local -a keep_dir=(Extensions)
    local -a chrome_profiles=()

    logMe "Preparing to clear Google Chrome cache, history, and cookies."

    # Verify that the Google Chrome data directory exists.
    if [[ ! -d "$chrome_root" ]]; then
        logMe "Google Chrome data directory was not found. Nothing to clear."
        return 0
    fi

    #
    # Quit Google Chrome before modifying any profile data.
    #
    if /usr/bin/pgrep -x "Google Chrome" >/dev/null 2>&1; then
        logMe "Google Chrome is currently running. Attempting to quit."

        /usr/bin/osascript -e 'tell application "Google Chrome" to quit' >/dev/null 2>&1

        # Give Chrome up to 10 seconds to exit cleanly.
        local wait_count=0

        while /usr/bin/pgrep -x "Google Chrome" >/dev/null 2>&1; do
            (( wait_count++ ))

            if (( wait_count >= 20 )); then
                logMe "WARNING: Google Chrome did not quit within 10 seconds."
                return 1
            fi

            /bin/sleep 0.5
        done

        logMe "Google Chrome has been closed."
    fi

    #
    # Locate Chrome profiles.
    #
    # Chrome normally uses:
    #   Default
    #   Profile 1
    #   Profile 2
    #   ...
    #
    chrome_profiles=("${chrome_root}"/Default(N/) "${chrome_root}"/Profile\ *(N/))

    if (( ${#chrome_profiles[@]} == 0 )); then
        logMe "No Google Chrome profiles were found. Nothing to clear."
        return 0
    fi

    logMe "Found ${#chrome_profiles[@]} Google Chrome profile(s)."

    #
    # Process each Chrome profile independently.
    #
    for profile_dir in "${chrome_profiles[@]}"; do

        profile_name="${profile_dir:t}"
        logMe "Processing Google Chrome profile: ${profile_name}"

        #
        # Create a temporary backup directory for this profile.
        #
        backup_dir=$(/usr/bin/mktemp -d "/var/tmp/${SCRIPT_NAME}_Chrome_${profile_name// /_}.XXXXX")

        if [[ -z "$backup_dir" || ! -d "$backup_dir" ]]; then
            logMe "ERROR: Unable to create temporary backup directory for Chrome profile: ${profile_name}"
            return 1
        fi

        #
        # Preserve important profile files.
        #
        for item in "${keep_list[@]}"; do
            if [[ -e "${profile_dir}/${item}" ]]; then
                logMe "Backing up Chrome item: ${profile_name}/${item}"

                if ! /bin/cp -pR "${profile_dir}/${item}" "${backup_dir}/"; then
                    logMe "ERROR: Unable to back up Chrome item: ${profile_name}/${item}"
                    /bin/rm -rf -- "$backup_dir"
                    return 1
                fi
            fi
        done

        #
        # Preserve selected directories.
        #
        for item in "${keep_dir[@]}"; do
            if [[ -d "${profile_dir}/${item}" ]]; then
                logMe "Backing up Chrome directory: ${profile_name}/${item}"
                if ! /bin/cp -pR "${profile_dir}/${item}" "${backup_dir}/"; then
                    logMe "ERROR: Unable to back up Chrome directory: ${profile_name}/${item}"
                    /bin/rm -rf -- "$backup_dir"
                    return 1
                fi
            fi
        done

        #
        # Remove the existing profile.
        #
        logMe "Clearing Google Chrome profile: ${profile_name}"

        if ! /bin/rm -rf -- "$profile_dir"; then
            logMe "ERROR: Unable to remove Google Chrome profile: ${profile_name}"
            /bin/rm -rf -- "$backup_dir"
            return 1
        fi

        #
        # Recreate the profile directory.
        #
        if ! /bin/mkdir -p "$profile_dir"; then
            logMe "ERROR: Unable to recreate Google Chrome profile: ${profile_name}"
            /bin/rm -rf -- "$backup_dir"
            return 1
        fi

        #
        # Restore the preserved profile contents.
        #
        for item in "${backup_dir}"/*(N); do
            logMe "Restoring Chrome item: ${profile_name}/${item:t}"
            if ! /bin/cp -pR "$item" "${profile_dir}/"; then
                logMe "ERROR: Unable to restore Chrome item: ${profile_name}/${item:t}"
                /bin/rm -rf -- "$backup_dir"
                return 1
            fi
        done

        #
        # Restore ownership to the logged-in user.
        #
        if ! /usr/sbin/chown -R "${LOGGED_IN_USER}" "$profile_dir"; then
            logMe "ERROR: Unable to restore ownership for Chrome profile: ${profile_name}"
            /bin/rm -rf -- "$backup_dir"
            return 1
        fi

        #
        # Remove the temporary backup.
        #
        /bin/rm -rf -- "$backup_dir"

        logMe "Successfully cleared Google Chrome profile: ${profile_name}"
    done

    logMe "Google Chrome cache clearing completed successfully."
    return 0
}

function clear_edge()
{
    local edge_root="${USER_DIR}/Library/Application Support/Microsoft Edge"
    local profile_dir=""
    local profile_name=""
    local backup_dir=""
    local item=""
    local -a keep_list=(Preferences Bookmarks Bookmarks.bak Favicons)
    local -a keep_dir=(Extensions)
    local -a edge_profiles=()

    logMe "Preparing to clear Microsoft Edge cache, history, and cookies."

    # Verify that the Microsoft Edge data directory exists.
    if [[ ! -d "$edge_root" ]]; then
        logMe "Microsoft Edge data directory was not found. Nothing to clear."
        return 0
    fi
 
    #
    # Quit Microsoft Teams before modifying Edge profile data.
    #
    if /usr/bin/pgrep -x "Microsoft Teams" >/dev/null 2>&1; then
        logMe "Microsoft Teams is currently running. Attempting to quit."

        /usr/bin/osascript -e 'tell application "Microsoft Teams" to quit' >/dev/null 2>&1

        local teams_wait_count=0

        while /usr/bin/pgrep -x "Microsoft Teams" >/dev/null 2>&1; do
            (( teams_wait_count++ ))

            if (( teams_wait_count >= 20 )); then
                logMe "WARNING: Microsoft Teams did not quit within 10 seconds."
                return 1
            fi

            /bin/sleep 0.5
        done

        logMe "Microsoft Teams has been closed."
    fi


    #
    # Quit Microsoft Edge before modifying any profile data.
    #
    if /usr/bin/pgrep -x "Microsoft Edge" >/dev/null 2>&1; then
        logMe "Microsoft Edge is currently running. Attempting to quit."

        /usr/bin/osascript -e 'tell application "Microsoft Edge" to quit' >/dev/null 2>&1
        # Give Edge up to 10 seconds to exit cleanly.
        local wait_count=0

        while /usr/bin/pgrep -x "Microsoft Edge" >/dev/null 2>&1; do
            (( wait_count++ ))

            if (( wait_count >= 20 )); then
                logMe "WARNING: Microsoft Edge did not quit within 10 seconds."
                return 1
            fi

            /bin/sleep 0.5
        done

        logMe "Microsoft Edge has been closed."
    fi

    #
    # Locate Edge profiles.
    #
    # Edge normally uses:
    #   Default
    #   Profile 1
    #   Profile 2
    #   ...
    #
    edge_profiles=("${edge_root}"/Default(N/) "${edge_root}"/Profile\ *(N/))

    if (( ${#edge_profiles[@]} == 0 )); then
        logMe "No Microsoft Edge profiles were found. Nothing to clear."
        return 0
    fi

    logMe "Found ${#edge_profiles[@]} Microsoft Edge profile(s)."

    #
    # Process each Edge profile independently.
    #
    for profile_dir in "${edge_profiles[@]}"; do

        profile_name="${profile_dir:t}"
        logMe "Processing Microsoft Edge profile: ${profile_name}"

        #
        # Create a temporary backup directory for this profile.
        #
        backup_dir=$(/usr/bin/mktemp -d "/var/tmp/${SCRIPT_NAME}_Edge_${profile_name// /_}.XXXXX")

        if [[ -z "$backup_dir" || ! -d "$backup_dir" ]]; then
            logMe "ERROR: Unable to create temporary backup directory for Edge profile: ${profile_name}"
            return 1
        fi

        #
        # Preserve important profile files.
        #
        for item in "${keep_list[@]}"; do
            if [[ -e "${profile_dir}/${item}" ]]; then
                logMe "Backing up Edge item: ${profile_name}/${item}"

                if ! /bin/cp -pR "${profile_dir}/${item}" "${backup_dir}/"; then
                    logMe "ERROR: Unable to back up Edge item: ${profile_name}/${item}"
                    /bin/rm -rf -- "$backup_dir"
                    return 1
                fi
            fi
        done

        #
        # Preserve selected directories.
        #
        for item in "${keep_dir[@]}"; do
            if [[ -d "${profile_dir}/${item}" ]]; then
                logMe "Backing up Edge directory: ${profile_name}/${item}"
                if ! /bin/cp -pR "${profile_dir}/${item}" "${backup_dir}/"; then
                    logMe "ERROR: Unable to back up Edge directory: ${profile_name}/${item}"
                    /bin/rm -rf -- "$backup_dir"
                    return 1
                fi
            fi
        done

        #
        # Remove the existing profile.
        #
        logMe "Clearing Microsoft Edge profile: ${profile_name}"

        if ! /bin/rm -rf -- "$profile_dir"; then
            logMe "ERROR: Unable to remove Microsoft Edge profile: ${profile_name}"
            /bin/rm -rf -- "$backup_dir"
            return 1
        fi

        #
        # Recreate the profile directory.
        #
        if ! /bin/mkdir -p "$profile_dir"; then
            logMe "ERROR: Unable to recreate Microsoft Edge profile: ${profile_name}"
            /bin/rm -rf -- "$backup_dir"
            return 1
        fi

        #
        # Restore the preserved profile contents.
        #
        for item in "${backup_dir}"/*(N); do
            logMe "Restoring Edge item: ${profile_name}/${item:t}"

            if ! /bin/cp -pR "$item" "${profile_dir}/"; then
                logMe "ERROR: Unable to restore Edge item: ${profile_name}/${item:t}"
                /bin/rm -rf -- "$backup_dir"
                return 1
            fi
        done

        #
        # Restore ownership to the logged-in user.
        #
        if ! /usr/sbin/chown -R "${LOGGED_IN_USER}" "$profile_dir"; then
            logMe "ERROR: Unable to restore ownership for Edge profile: ${profile_name}"
            /bin/rm -rf -- "$backup_dir"
            return 1
        fi

        #
        # Remove the temporary backup.
        #
        /bin/rm -rf -- "$backup_dir"

        logMe "Successfully cleared Microsoft Edge profile: ${profile_name}"
    done

    logMe "Microsoft Edge cache clearing completed successfully."
    return 0
}

############################
#
# Start of Main Script
#
############################

typeset browser_choice=""
typeset dialog_exit_code=0
typeset cleanup_failed=0
typeset chrome_selected="false"
typeset safari_selected="false"
typeset firefox_selected="false"
typeset edge_selected="false"
typeset JSON_OPTIONS=""

autoload 'is-at-least'

check_for_sudo || cleanup_and_exit 1
create_log_directory || cleanup_and_exit 1
#
# Validate the logged-in user before using USER_DIR for destructive work.
#
if [[ -z "$LOGGED_IN_USER" || "$LOGGED_IN_USER" == "root" || "$LOGGED_IN_USER" == "loginwindow" || -z "$USER_DIR" || "$USER_DIR" == "/" ]]; then
    logMe "ERROR: Unable to determine a valid logged-in user or home directory."
    cleanup_and_exit 1
fi

#
# Force-clear mode.
#
if [[ "$FORCE_CLEAR" == "true" ]]; then

    logMe "Force browser cleanup requested using Jamf parameter 4."
    logMe "SwiftDialog user interaction will be skipped."

    chrome_selected="true"
    safari_selected="true"
    firefox_selected="true"
    edge_selected="true"

else

    #
    # Interactive mode.
    #
    check_swift_dialog_install || cleanup_and_exit 1
    make_temp_files || cleanup_and_exit 1
    check_support_files || cleanup_and_exit 1

    create_infobox_message
    display_welcome_message || cleanup_and_exit 1

    case "$dialog_exit_code" in
        0)
            logMe "User submitted browser cleanup selections."
            ;;
        2)
            logMe "User cancelled browser cleanup."
            cleanup_and_exit 0
            ;;
        *)
            logMe "ERROR: SwiftDialog exited unexpectedly with code ${dialog_exit_code}."
            cleanup_and_exit 1
            ;;
    esac

    #
    # Parse SwiftDialog response.
    #
    chrome_selected=$(print -r -- "$browser_choice" | /usr/bin/plutil -extract "Google Chrome" raw -o - - 2>/dev/null) ||
        chrome_selected="false"

    safari_selected=$(print -r -- "$browser_choice" | /usr/bin/plutil -extract "Safari" raw -o - - 2>/dev/null) ||
        safari_selected="false"

    firefox_selected=$(print -r -- "$browser_choice" | /usr/bin/plutil -extract "Firefox" raw -o - - 2>/dev/null) ||
        firefox_selected="false"

    edge_selected=$(print -r -- "$browser_choice" | /usr/bin/plutil -extract "Microsoft Edge" raw -o - - 2>/dev/null) ||
        edge_selected="false"

fi
logMe "Browser selections - Chrome: ${chrome_selected}, Safari: ${safari_selected}, Firefox: ${firefox_selected}, Edge: ${edge_selected}"

# Process selected browsers.
#
if [[ "$chrome_selected" == "true" ]]; then
    clear_chrome || cleanup_failed=1
fi

if [[ "$safari_selected" == "true" ]]; then
    clear_safari || cleanup_failed=1
fi

if [[ "$firefox_selected" == "true" ]]; then
    clear_firefox || cleanup_failed=1
fi

if [[ "$edge_selected" == "true" ]]; then
    clear_edge || cleanup_failed=1
fi

#
# Report final status.
#
if (( cleanup_failed )); then
    logMe "ERROR: One or more browser cleanup operations failed."
    cleanup_and_exit 1
fi

if [[ "$FORCE_CLEAR" == "true" ]]; then
    logMe "Forced browser cleanup completed successfully."
else
    logMe "Interactive browser cleanup completed successfully."
fi

cleanup_and_exit 0
