#!/bin/zsh
#
# WhatsMyIP
#
# by: Scott Kendall
#
# Written: 9/20/2023
# Last updated: 12/07/2026
#
# Script Purpose: Display the IP address on all adapters as well as Cisco VPN if they are connected
#
# 1.0 - Initial rewrite using Swift Dialog prompts
# 1.1 - Code cleanup to be more consistent with all apps
# 1.2 - Reworked logic for all physical adapters to accommodate for older macs
# 1.3 - Included logic to display Wifi name if found
# 1.4 - Changed logic for Wi-Fi name to accommodate macOS 15.6 changes
#       Reworked top section for better idea of what can be modified
# 1.5 - Code cleanup
#       Added feature to read in defaults file
#       removed unnecessary variables.
#       Fixed typos
# 1.6 - Changed JAMF 'policy -trigger' to 'JAMF policy -event'
#       Optimized "Common" section for better performance
#       Fixed variable names in the defaults file section
# 1.7 - Reworked logic to get all active physical adapters instead of just the first one.  This allows for better support of older macs with multiple Ethernet ports and Thunderbolt adapters.
#       Added logic to rename any adapter with "Ethernet" or "LAN" in the name to just "Ethernet" for better readability for users.
#       Added logic to check for both Cisco Secure Client and AnyConnect for VPN IP collection and to only check for the one that is installed
# 1.8 - Fixed logic to check for VPN IP to look for "Not Available" instead of just checking if the variable is empty.
# 1.9 - Added logic to display the Wi-Fi network name next to the IP address for Wi-Fi connections.  
#       This will help users identify which network they are connected to, especially if they have multiple Wi-Fi networks with different IP addresses.
#       Reworked VPN logic detection (put inside of a do...while loop) to be more efficient and to accommodate for any VPN client that may be installed in the future (instead of just checking for specific clients). 
# 2.0   Added full dual-stack IPv4 and IPv6 network discovery.
#       Added support for IPv4-only, IPv6-only, and combined display modes.
#       Added Jamf Pro Parameter 4 support for selecting the IP display mode.
#       Added detection of stable, temporary, and unique-local IPv6 addresses.
#       Added IPv6 detection for Cisco Secure Client and AnyConnect.
#       Added multiple public IPv4 address discovery with duplicate filtering.
#       Added public IPv6 address discovery and validation.
#       Added ISP identification and geolocation for public IPv4/IPv6 addresses.
#       Improved network interface discovery and Wi-Fi SSID handling.
#       Reworked SwiftDialog JSON generation using jq for safer formatting.
#       Improved SwiftDialog layout, cancellation handling, and exit codes.
#       Added network lookup timeouts and improved error handling.
#       Improved temporary JSON file creation and cleanup.
#       General code cleanup and logging improvements.


######################################################################################################
#
# Global "Common" variables
#
######################################################################################################
#set -x
SCRIPT_NAME="WhatsMyIP"
LOGGED_IN_USER=$( scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }' )
USER_DIR=$( dscl . -read /Users/${LOGGED_IN_USER} NFSHomeDirectory | awk '{ print $2 }' )

FREE_DISK_SPACE=$(($( /usr/sbin/diskutil info / | /usr/bin/grep "Free Space" | /usr/bin/awk '{print $6}' | /usr/bin/cut -c 2- ) / 1024 / 1024 / 1024 ))
MACOS_NAME=$(sw_vers -productName)
MACOS_VERSION=$(sw_vers -productVersion)
MAC_RAM=$(($(sysctl -n hw.memsize) / 1024**3))" GB"
MAC_CPU=$(sysctl -n machdep.cpu.brand_string)

ICON_FILES="/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/"

# Swift Dialog version requirements

SW_DIALOG="/usr/local/bin/dialog"
MIN_SD_REQUIRED_VERSION="3.1.0"
[[ -e "${SW_DIALOG}" ]] && SD_VERSION=$( ${SW_DIALOG} --version) || SD_VERSION="0.0.0"

SD_DIALOG_GREETING=$((){print Good ${argv[2+($1>11)+($1>18)]}} ${(%):-%D{%H}} morning afternoon evening)

# Make some temp files

# Create secure temporary JSON file.

JSON_OPTIONS=$(
    /usr/bin/mktemp "/var/tmp/${SCRIPT_NAME}.XXXXXXXX") || {
    print -u2 -r -- "ERROR: Unable to create temporary JSON file."
    exit 1
}

/bin/chmod 644 "$JSON_OPTIONS" || {print -u2 -r -- "ERROR: Unable to secure temporary JSON file."
    /bin/rm -f -- "$JSON_OPTIONS"
    exit 1
}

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

SD_WINDOW_TITLE="What's my IP?"
SD_WINDOW_ICON="${ICON_FILES}/GenericNetworkIcon.icns"
OVERLAY_ICON="/System/Applications/App Store.app"

# IP address display mode.
# Supported values: ipv4, ipv6, both.

IP_DISPLAY_MODE="ipv4"

# Trigger installs for Images & icons

SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
DIALOG_INSTALL_POLICY="install_SwiftDialog"
JQ_FILE_INSTALL_POLICY="install_jq"

# ============================================================
# VPN CONFIGURATION
# ============================================================

# Enable or disable VPN detection.
# Supported values: true, false

VPN_DETECTION_ENABLED=true

# VPN client type.
# Currently supported: cisco

VPN_CLIENT_TYPE="cisco"

# Display name used in SwiftDialog.

VPN_DISPLAY_NAME="Cisco VPN"

# Supported VPN executable locations.
# Add additional paths if your organization uses a different
# installation location for Cisco Secure Client or AnyConnect.

VPN_CLIENT_BINARIES=(
    "/opt/cisco/secureclient/bin/vpn"
    "/opt/cisco/anyconnect/bin/vpn"
)

##################################################
#
# Passed in variables
# 
#################################################

JAMF_LOGGED_IN_USER=${3:-"$LOGGED_IN_USER"}    # Passed in by JAMF automatically
SD_FIRST_NAME="${(C)JAMF_LOGGED_IN_USER%%.*}"   
# Override the default display mode using Jamf Parameter 4.

[[ -n "${4:-}" ]] && IP_DISPLAY_MODE="${4:l}"

# Validate the selected mode.

case "$IP_DISPLAY_MODE" in

    ipv4|ipv6|both)
        ;;

    *)
        logMe "WARNING: Invalid IP display mode '${IP_DISPLAY_MODE}'. Using ipv4."
        IP_DISPLAY_MODE="ipv4"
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

function cleanup_and_exit()
{
    # PURPOSE:
    #   Remove temporary files and exit with the requested status.
    #
    # ARGUMENT:
    #   $1 - Exit code (default 0).

    local exit_code="${1:-0}"

    trap - INT TERM

    if [[ -n "${JSON_OPTIONS:-}" && -f "$JSON_OPTIONS" ]]; then

        /bin/rm -f -- "$JSON_OPTIONS"

        if [[ -f "$JSON_OPTIONS" ]]; then
            logMe "WARNING: Unable to remove temporary JSON file."
        fi

    fi

    exit "$exit_code"
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM

function valid_ipv4_address()
{
    # PURPOSE:
    #   Validate an IPv4 address.
    #
    # RETURN:
    #   0 - Valid IPv4 address.
    #   1 - Invalid IPv4 address.

    local ip="${1:-}"
    local octet
    local -a octets

    [[ -z "$ip" ]] && return 1

    # Verify IPv4 structure.

    [[ "$ip" == <->.<->.<->.<-> ]] || return 1

    # Split the address into octets.

    octets=("${(@s:.:)ip}")

    (( ${#octets} == 4 )) || return 1

    # Validate each octet.

    for octet in "${octets[@]}"; do

        [[ -z "$octet" ]] && return 1

        # Reject octets longer than three digits.

        (( ${#octet} <= 3 )) || return 1

        # Reject values outside the IPv4 range.

        (( 10#$octet <= 255 )) || return 1

    done

    return 0
}

function valid_ipv6_address()
{
    # PURPOSE:
    #   Validate an IPv6 address using macOS Perl Socket.
    #
    # ARGUMENT:
    #   $1 - IPv6 address
    #
    # RETURN:
    #   0 - Valid IPv6 address.
    #   1 - Invalid IPv6 address.

    local ip="${1:-}"

    [[ -z "$ip" ]] && return 1

    # Reject scoped IPv6 addresses.

    [[ "$ip" == *%* ]] && return 1

    /usr/bin/perl -MSocket -e '
        use strict;
        use warnings;

        my $ip = shift;

        my $packed = eval {
            Socket::inet_pton(
                Socket::AF_INET6(),
                $ip
            );
        };

        exit 1 if $@;

        exit(defined($packed) ? 0 : 1);

    ' "$ip" 2>/dev/null

    return $?
}

function get_nic_info()
{
    # PURPOSE:
    #   Discover active physical network interfaces and Cisco VPN.
    #   Collect IPv4 and IPv6 addresses independently.
    #
    # RETURN:
    #   0 - Network discovery completed.
    #   1 - Unable to enumerate network hardware.
    #
    # EXPECTED:
    #   adapter[]
    #   ip_address[]
    #   valid_ipv4_address()
    #   logMe()
    #
    # NOTES:
    #   Supports IPv4-only, IPv6-only, and dual-stack networks.
    #   Excludes IPv6 link-local addresses.
    #   Identifies stable and temporary IPv6 addresses.
    #   Public IP discovery is handled separately.

    local port=""
    local dev=""
    local ip4=""
    local ip6=""
    local ssid=""
    local wifiName=""
    local interface_info=""
    local network_ports=""
    local display_name=""
    local display_info=""
    local ipv6_type=""
    local ipv6_flags=""
    local ipv6_count=0
    local active_count=0

    local VPN_BIN=""
    local VPN_OUTPUT=""
    local VPN_IP4=""
    local VPN_IP6=""
    local vpn_candidate=""
    local vpn_display=""

    local -a vpn_bins
    local -a ipv6_addresses
    local -a ipv6_types

    local collect_ipv4=0
    local collect_ipv6=0

    case "${IP_DISPLAY_MODE:-ipv4}" in

        ipv4)
            collect_ipv4=1
            ;;

        ipv6)
            collect_ipv6=1
            ;;

        both)
            collect_ipv4=1
            collect_ipv6=1
            ;;

        *)
            logMe "ERROR: Invalid IP display mode."
            return 1
            ;;

    esac

    logMe "INFO: Network discovery mode: ${IP_DISPLAY_MODE}"
    

    # Clear existing adapter information.

    adapter=()
    ip_address=()

    # ------------------------------------------------------------
    # Discover physical network interfaces
    # ------------------------------------------------------------

    network_ports=$(/usr/sbin/networksetup -listallhardwareports 2>/dev/null | /usr/bin/awk -F': ' '
            /Hardware Port:/ {
                port=$2
            }

            /Device:/ {
                if (port != "" && $2 != "") {
                    print port "\t" $2
                }
            }
        '
    )

    if [[ -z "$network_ports" ]]; then
        logMe "ERROR: Unable to enumerate network hardware."
        return 1
    fi

    # ------------------------------------------------------------
    # Process each network interface
    # ------------------------------------------------------------

    while IFS=$'\t' read -r port dev; do
        [[ -z "$port" || -z "$dev" ]] && continue

        # Reset per-interface information.

        ip4=""
        ip6=""
        ssid=""
        wifiName=""
        display_name=""
        display_info=""
        interface_info=""
        ipv6_addresses=()
        ipv6_types=()

        # Retrieve interface information once.

        interface_info=$(/sbin/ifconfig "$dev" 2>/dev/null )
        if [[ -z "$interface_info" ]]; then
            logMe "INFO: Skipping ${port} (${dev}): Interface unavailable."
            continue
        fi

        # --------------------------------------------------------
        # IPv4 detection
        # --------------------------------------------------------

        ip4=""

        if (( collect_ipv4 )); then
            ip4=$(/usr/sbin/ipconfig getifaddr "$dev" 2>/dev/null)
            if [[ -n "$ip4" ]]; then
                if ! valid_ipv4_address "$ip4"; then
                    logMe "WARNING: Invalid IPv4 address on ${dev}: ${ip4}"
                    ip4=""
                fi
            fi
        fi

        # --------------------------------------------------------
        # IPv6 detection
        # --------------------------------------------------------

        ipv6_addresses=()
        ipv6_types=()

        if (( collect_ipv6 )); then

            local ipv6_records=""

            # Extract eligible IPv6 addresses from ifconfig.

            if ! ipv6_records=$(
                print -r -- "$interface_info" | /usr/bin/awk '
                    $1 == "inet6" {

                        address=$2

                        # Remove interface scope suffix.
                        sub(/%.*/, "", address)

                        lower=tolower(address)

                        # Global unicast IPv6 (2000::/3).
                        is_global = (lower ~ /^[23][0-9a-f]*:/)

                        # Unique-local IPv6 (fc00::/7).
                        is_ula = (lower ~ /^f[cd][0-9a-f]*:/)

                        if (!is_global && !is_ula)
                            next

                        # Skip unusable addresses.
                        if ($0 ~ /tentative|duplicated|detached/)
                            next

                        # Classify IPv6 address.
                        if ($0 ~ /temporary/) {
                            flags="Temporary"
                        }
                        else if (is_ula) {
                            flags="Unique Local"
                        }
                        else {
                            flags="Stable"
                        }

                        print address "|" flags
                    }
                '
            ); then

                logMe "ERROR: IPv6 parsing failed for ${dev}."
                return 1

            fi

            # Populate IPv6 arrays.

            if [[ -n "$ipv6_records" ]]; then
                local ipv6_record=""
                while IFS='|' read -r ip6 ipv6_type; do
                    [[ -z "$ip6" ]] && continue
                    ipv6_addresses+=("$ip6")
                    ipv6_types+=("$ipv6_type")
                done < <(print -r -- "$ipv6_records")

            fi

        fi

        # --------------------------------------------------------
        # Skip interfaces without usable addresses
        # --------------------------------------------------------

        if [[ -z "$ip4" && ${#ipv6_addresses} -eq 0 ]]; then
            logMe "INFO: Skipping ${port} (${dev}): No usable IPv4 or IPv6 address."
            continue

        fi

        # --------------------------------------------------------
        # Normalize interface names
        # --------------------------------------------------------

        display_name="$port"

        if [[ "$port" == *Ethernet* || "$port" == *LAN* ]]; then
            display_name="Ethernet (${dev})"
        elif [[ "$port" == *Wi-Fi* || "$port" == *AirPort* ]]; then
            display_name="Wi-Fi (${dev})"
        else
            display_name="${port} (${dev})"
        fi

        # --------------------------------------------------------
        # Wi-Fi SSID detection
        # --------------------------------------------------------

        if [[ "$port" == *Wi-Fi* || "$port" == *AirPort* ]]; then

            ssid=$(/usr/sbin/ipconfig getsummary "$dev" 2>/dev/null | /usr/bin/awk -F ' SSID : ' '
                    / SSID : / {
                        print $2
                        exit
                    }
                '
            )

            if [[ -n "$ssid" ]]; then
                wifiName=" (${ssid})"
                logMe "INFO: Wi-Fi network detected: ${ssid}"

            else
                wifiName=" (SSID unavailable)"
            fi

        fi

        # --------------------------------------------------------
        # Build IPv4 display information
        # --------------------------------------------------------

        [[ -n "$ip4" ]] && display_info="IPv4: **${ip4}**"

        # --------------------------------------------------------
        # Build IPv6 display information
        # --------------------------------------------------------

        local i=0

        for (( i = 1; i <= ${#ipv6_addresses}; i++ )); do

            ip6="${ipv6_addresses[$i]}"
            ipv6_type="${ipv6_types[$i]}"

            if [[ -n "$display_info" ]]; then
                display_info+="<br>"
            fi
            display_info+="IPv6 (${ipv6_type}): **${ip6}**"
            logMe "INFO: IPv6 (${ipv6_type}) detected on ${dev}: ${ip6}"

        done

        # --------------------------------------------------------
        # Add Wi-Fi SSID information
        # --------------------------------------------------------

        [[ -n "$wifiName" ]] && display_info+="<br>SSID: ${ssid:-Unavailable}"

        # --------------------------------------------------------
        # Add interface to SwiftDialog arrays
        # --------------------------------------------------------

        adapter+=("$display_name")
        ip_address+=("$display_info")

        (( active_count += 1 ))

        logMe "INFO: Active adapter detected: ${display_name}"
        [[ -n "$ip4" ]] && logMe "INFO: IPv4 address: ${ip4}"
        (( collect_ipv6 )) && logMe "INFO: IPv6 addresses: ${#ipv6_addresses}"
    done < <(print -r -- "$network_ports")

    logMe "INFO: Discovered ${active_count} active physical adapter(s)."

    # ------------------------------------------------------------
    # Cisco Secure Client / AnyConnect detection
    # ------------------------------------------------------------

    VPN_BIN=""

    # Skip VPN detection when disabled.

    if [[ "${VPN_DETECTION_ENABLED:l}" != "true" ]]; then
        logMe "INFO: VPN detection disabled."
        return 0
    fi

    # Validate supported VPN client type.

    case "${VPN_CLIENT_TYPE:l}" in

        cisco)
            ;;

        *)
            logMe "WARNING: Unsupported VPN client type: ${VPN_CLIENT_TYPE}"
            return 0
            ;;

    esac

    # Locate configured VPN executable.

    for vpn_candidate in "${VPN_CLIENT_BINARIES[@]}"; do
        if [[ -x "$vpn_candidate" ]]; then
            VPN_BIN="$vpn_candidate"
            break
        fi
    done

    if [[ -z "$VPN_BIN" ]]; then
        logMe "INFO: Cisco VPN client is not installed."
        return 0

    fi

    logMe "INFO: Cisco VPN client detected: ${VPN_BIN}"

    # Retrieve VPN statistics. (Cisco only)

    if ! VPN_OUTPUT=$("$VPN_BIN" stats 2>/dev/null); then
        logMe "INFO: Cisco VPN statistics unavailable or VPN disconnected."
        return 0

    fi

    # ------------------------------------------------------------
    # Extract Cisco VPN IPv4
    # ------------------------------------------------------------

    VPN_IP4=""

    if (( collect_ipv4 )); then

        VPN_IP4=$(print -r -- "$VPN_OUTPUT" |/usr/bin/awk -F': ' '
                /Client Address \(IPv4\)/ {
                    print $2
                    exit
                }
            ' |
            /usr/bin/xargs
        )

    fi

    if [[ -n "$VPN_IP4" &&
          "$VPN_IP4" != "Not Available" ]]; then
        if ! valid_ipv4_address "$VPN_IP4"; then
            logMe "WARNING: Invalid Cisco VPN IPv4 address: ${VPN_IP4}"
            VPN_IP4=""
        fi
    else
        VPN_IP4=""
    fi

    # ------------------------------------------------------------
    # Extract Cisco VPN IPv6
    # ------------------------------------------------------------

    VPN_IP6=""

    if (( collect_ipv6 )); then

        VPN_IP6=$(print -r -- "$VPN_OUTPUT" | /usr/bin/awk -F': ' '
                /Client Address \(IPv6\)/ {
                    print $2
                    exit
                }
            ' |
            /usr/bin/xargs
        )
    fi

    [[ "$VPN_IP6" == "Not Available" ]] && VPN_IP6=""

    # Validate the basic IPv6 format and exclude unusable
    # addresses. Full IPv6 validation is handled separately.

    if [[ -n "$VPN_IP6" ]]; then
        if [[ "$VPN_IP6" != *:* ||
              "$VPN_IP6" == *[!0-9a-fA-F:]* ]]; then
            logMe "WARNING: Invalid Cisco VPN IPv6 address: ${VPN_IP6}"
            VPN_IP6=""

        fi

    fi

    # ------------------------------------------------------------
    # Skip VPN when neither address is available
    # ------------------------------------------------------------

    if [[ -z "$VPN_IP4" && -z "$VPN_IP6" ]]; then
        logMe "INFO: Cisco VPN has no assigned IP addresses."
        return 0

    fi

    # ------------------------------------------------------------
    # Build Cisco VPN display
    # ------------------------------------------------------------

    vpn_display=""

    if [[ -n "$VPN_IP4" ]]; then
        vpn_display="IPv4: **${VPN_IP4}**"
        logMe "INFO: Cisco VPN IPv4: ${VPN_IP4}"
    fi

    if [[ -n "$VPN_IP6" ]]; then
        [[ -n "$vpn_display" ]] && vpn_display+="<br>"
        vpn_display+="IPv6: **${VPN_IP6}**"
        logMe "INFO: Cisco VPN IPv6: ${VPN_IP6}"
    fi

    # ------------------------------------------------------------
    # Add Cisco VPN to SwiftDialog arrays
    # ------------------------------------------------------------

    adapter+=("$VPN_DISPLAY_NAME")
    ip_address+=("$vpn_display")

    logMe "INFO: Cisco VPN information collected successfully."

    return 0
}

function get_public_ip_info()
{
    # PURPOSE:
    #   Discover public IPv4 and IPv6 addresses.
    #   Identify ISP/network providers.
    #   Retrieve geolocation information.
    #   Eliminate duplicate addresses.
    #
    # RETURN:
    #   0 - At least one public IP discovered.
    #   1 - No public IP addresses discovered.
    #
    # EXPECTED:
    #   adapter[]
    #   ip_address[]
    #   valid_ipv4_address()
    #   valid_ipv6_address()
    #   get_geolocation()
    #   logMe()
    #
    # NOTES:
    #   IPv4 and IPv6 discovery are independent.
    #   IPv6 failures are nonfatal.
    #   Public IP providers remain identified in logs.
    #   SwiftDialog labels use ISP names.

    local provider=""
    local provider_url=""
    local address_family=""
    local public_ip=""
    local geo_info=""
    local display_provider=""
    local location_display=""
    local existing_ip=""

    local curl_status=0
    local duplicate=0
    local discovered_ipv4=0
    local discovered_ipv6=0
    local i=0

    local -a providers
    local -a provider_urls
    local -a provider_families
    local -a discovered_ips

    local collect_ipv4=0
    local collect_ipv6=0

    case "${IP_DISPLAY_MODE:-ipv4}" in

        ipv4)
            collect_ipv4=1
            ;;

        ipv6)
            collect_ipv6=1
            ;;

        both)
            collect_ipv4=1
            collect_ipv6=1
            ;;

        *)
            logMe "ERROR: Invalid public IP display mode."
            return 1
            ;;

    esac
    # ------------------------------------------------------------
    # Configure public IP lookup providers
    # ------------------------------------------------------------

    providers=(
        "ipify.org"
        "ipecho.net"
        "ipify.org IPv6"
    )

    provider_urls=(
        "https://api.ipify.org"
        "https://ipecho.net/plain"
        "https://api6.ipify.org"
    )

    provider_families=(
        "IPv4"
        "IPv4"
        "IPv6"
    )

    discovered_ips=()

    logMe "Discovering public IPv4 and IPv6 addresses..."

    for (( i = 1; i <= ${#providers}; i++ )); do

        provider="${providers[$i]}"
        provider_url="${provider_urls[$i]}"
        address_family="${provider_families[$i]}"

        # --------------------------------------------------------
        # Skip providers outside the selected display mode
        # --------------------------------------------------------

        if [[ "$address_family" == "IPv4" ]] &&
        (( ! collect_ipv4 )); then
            logMe "INFO: Skipping IPv4 provider ${provider} (mode: ${IP_DISPLAY_MODE})."
            continue
        fi

        if [[ "$address_family" == "IPv6" ]] &&
        (( ! collect_ipv6 )); then
            logMe "INFO: Skipping IPv6 provider ${provider} (mode: ${IP_DISPLAY_MODE})."
            continue
        fi

        public_ip=""
        geo_info=""
        display_provider=""
        location_display=""
        curl_status=0
        duplicate=0

        logMe "INFO: Querying ${address_family} provider: ${provider}"

        # --------------------------------------------------------
        # Retrieve public IP address
        # --------------------------------------------------------

        if [[ "$address_family" == "IPv6" ]]; then
            public_ip=$(/usr/bin/curl --silent --show-error --fail --connect-timeout 5 --max-time 10 --ipv6 "$provider_url" 2>/dev/null ) || curl_status=$?
        else
            public_ip=$(/usr/bin/curl --silent --show-error --fail --connect-timeout 5 --max-time 10 --ipv4 "$provider_url" 2>/dev/null) || curl_status=$?
        fi

        # --------------------------------------------------------
        # Handle lookup failures
        # --------------------------------------------------------

        if (( curl_status != 0 )); then
            logMe "WARNING: ${provider} lookup failed (curl ${curl_status})."
            continue
        fi

        if [[ -z "$public_ip" ]]; then
            logMe "WARNING: ${provider} returned an empty response."
            continue
        fi

        # --------------------------------------------------------
        # Validate address family
        # --------------------------------------------------------

        if [[ "$address_family" == "IPv4" ]]; then
            if ! valid_ipv4_address "$public_ip"; then
                logMe "WARNING: ${provider} returned an invalid IPv4 address."
                continue
            fi

        else
            if ! valid_ipv6_address "$public_ip"; then
                logMe "WARNING: ${provider} returned an invalid IPv6 address."
                continue
            fi
        fi

        logMe "INFO: ${provider} returned ${public_ip}"

        # --------------------------------------------------------
        # Check for duplicate addresses
        # --------------------------------------------------------

        for existing_ip in "${discovered_ips[@]}"; do

            if [[ "$existing_ip" == "$public_ip" ]]; then
                duplicate=1
                break

            fi

        done

        if (( duplicate )); then
            logMe "INFO: Duplicate public IP ${public_ip} skipped."
            continue
        fi

        # --------------------------------------------------------
        # Retrieve ISP and geolocation
        # --------------------------------------------------------

        geo_info=$(get_geolocation "$public_ip")

        if [[ -z "$geo_info" ]]; then
            geo_info="Geolocation unavailable"
            logMe "WARNING: Geolocation unavailable for ${public_ip}."
        fi

        # --------------------------------------------------------
        # Extract ISP name
        # --------------------------------------------------------

        # Expected geolocation format:
        #
        # ISP: Provider Name | Location: City, Region, Country

        if [[ "$geo_info" == ISP:\ * ]]; then
            display_provider="${geo_info#ISP: }"
            display_provider="${display_provider%% |*}"
        fi

        if [[ -z "$display_provider" ]]; then
            display_provider="Unknown Provider"
        fi

        # --------------------------------------------------------
        # Extract location information
        # --------------------------------------------------------

        if [[ "$geo_info" == *"Location: "* ]]; then
            location_display="Location: ${geo_info##*Location: }"
        else
            location_display="Location unavailable"
        fi

        # --------------------------------------------------------
        # Add public IP to SwiftDialog arrays
        # --------------------------------------------------------

        adapter+=("Public ${address_family} (${display_provider})")
        ip_address+=("**${public_ip}**<br>${location_display}")

        # Record the address only after it has been added.

        discovered_ips+=("$public_ip")

        # --------------------------------------------------------
        # Update discovery counters
        # --------------------------------------------------------

        if [[ "$address_family" == "IPv4" ]]; then
            (( discovered_ipv4 += 1 ))
        else
            (( discovered_ipv6 += 1 ))
        fi
        logMe "INFO: Added public ${address_family} ${public_ip} (${display_provider})."
    done

    # ------------------------------------------------------------
    # Report discovery results
    # ------------------------------------------------------------

    logMe "INFO: Discovered ${discovered_ipv4} unique public IPv4 address(es)."
    logMe "INFO: Discovered ${discovered_ipv6} unique public IPv6 address(es)."

    # ------------------------------------------------------------
    # Handle unavailable public addresses
    # ------------------------------------------------------------

    if (( discovered_ipv4 == 0 && discovered_ipv6 == 0 )); then
        logMe "WARNING: No public IPv4 or IPv6 addresses discovered."
        return 1
    fi
    return 0
}

function get_geolocation()
{
    # PURPOSE:
    #   Retrieve geolocation and network provider information
    #   for a validated public IPv4 address.
    #
    # ARGUMENT:
    #   $1 - Public IPv4 address
    #
    # OUTPUT:
    #   Formatted ISP, organization, and location information.
    #
    # RETURN:
    #   0 - Geolocation successfully retrieved.
    #   1 - Geolocation unavailable.

    local lookup_ip="${1:-}"
    local geo_json=""
    local geo_success=""
    local geo_ip=""
    local geo_isp=""
    local geo_org=""
    local geo_city=""
    local geo_region=""
    local geo_country=""
    local geo_location=""
    local geo_display=""

    # Accept valid IPv4 or IPv6 addresses.

    if ! valid_ipv4_address "$lookup_ip" &&
    ! valid_ipv6_address "$lookup_ip"; then

        logMe "WARNING: Invalid IPv4 or IPv6 address supplied to geolocation lookup."
        return 1

    fi

    logMe "Retrieving geolocation for ${lookup_ip}..."

    geo_json=$(/usr/bin/curl --silent --show-error --fail --connect-timeout 5 --max-time 10 --ipv4 "https://ipwho.is/${lookup_ip}" 2>/dev/null)
    if [[ -z "$geo_json" ]]; then
        logMe "WARNING: Geolocation service unavailable for ${lookup_ip}."
        return 1
    fi

    # Verify valid JSON and successful API response.

    if ! print -r -- "$geo_json" |
        jq -e '.success == true' >/dev/null 2>&1; then
        logMe "WARNING: Geolocation API returned an unsuccessful response."
        return 1
    fi

    # Confirm that the API response matches the requested IP.

    geo_ip=$(print -r -- "$geo_json" | jq -r '.ip // empty')
    if [[ "$geo_ip" != "$lookup_ip" ]]; then
        logMe "WARNING: Geolocation response IP mismatch."
        return 1
    fi

    # Extract ISP and organization information.

    geo_isp=$(print -r -- "$geo_json" | jq -r '.connection.isp // empty')
    geo_org=$(print -r -- "$geo_json" | jq -r '.connection.org // empty')

    # Extract geographic information.

    geo_city=$(print -r -- "$geo_json" | jq -r '.city // empty')
    geo_region=$(print -r -- "$geo_json" | jq -r '.region // empty')
    geo_country=$(print -r -- "$geo_json" | jq -r '.country // empty')

    # Build the location string.

    local -a location_parts
    location_parts=()

    [[ -n "$geo_city" ]] && location_parts+=("$geo_city")
    [[ -n "$geo_region" ]] && location_parts+=("$geo_region")
    [[ -n "$geo_country" ]] && location_parts+=("$geo_country")

    geo_location="${(j:, :)location_parts}"

    # Build the display information.

    [[ -n "$geo_isp" ]] && geo_display="ISP: ${geo_isp}"

    if [[ -n "$geo_org" && "$geo_org" != "$geo_isp" ]]; then
        [[ -n "$geo_display" ]] && geo_display+=" | "
        geo_display+="Organization: ${geo_org}"
    fi

    if [[ -n "$geo_location" ]]; then
        [[ -n "$geo_display" ]] && geo_display+=" | "
        geo_display+="Location: ${geo_location}"
    fi

    [[ -z "$geo_display" ]] && return 1

    logMe "INFO: Geolocation retrieved for ${lookup_ip}."
    print -r -- "$geo_display"
    return 0
}

function construct_dialog_header_settings()
{
    # PURPOSE:
    #   Construct a complete SwiftDialog JSON configuration.
    #
    # ARGUMENT:
    #   $1 - Message to display.
    #
    # RETURN:
    #   0 - JSON successfully generated.
    #   1 - JSON generation failed.
    #
    # EXPECTED:
    #   JSON_OPTIONS
    #   SD_WINDOW_ICON
    #   SD_BANNER_IMAGE
    #   SD_WINDOW_TITLE
    #   BANNER_SUBTITLE
    #   BANNER_TEXT_COLOR
    #   BANNER_TEXT_PADDING

    local dialog_message="${1:-}"
    local title_font=""

    if [[ -z "$dialog_message" ]]; then
        logMe "ERROR: SwiftDialog message is empty."
        return 1
    fi

    if [[ -z "${JSON_OPTIONS:-}" || ! -f "$JSON_OPTIONS" ]]; then
        logMe "ERROR: SwiftDialog JSON file is unavailable."
        return 1
    fi

    title_font="shadow=1,color=${BANNER_TEXT_COLOR},offset=${BANNER_TEXT_PADDING}"

    # Generate complete JSON using jq.

    if ! /usr/bin/env jq -n \
        --arg icon "$SD_WINDOW_ICON" \
        --arg message "$dialog_message" \
        --arg banner "$SD_BANNER_IMAGE" \
        --arg title "$SD_WINDOW_TITLE" \
        --arg subtitle "$BANNER_SUBTITLE" \
        --arg titlefont "$title_font" \
        '{
            icon: $icon,
            message: $message,
            bannerimage: $banner,
            bannertitle: $title,
            subtitle: $subtitle,
            titlefont: $titlefont,
            button1text: "OK",
            button2: true,
            button2text: "Close",
            ontop: true,
            height: 600,
            width: 1100,
            moveable: true,
            messageposition: "top"
        }' > "$JSON_OPTIONS"; then

        logMe "ERROR: Failed to generate SwiftDialog JSON."
        return 1
    fi

    # Verify generated JSON.

    if ! /usr/bin/env jq -e . "$JSON_OPTIONS" >/dev/null 2>&1; then
        logMe "ERROR: Generated SwiftDialog JSON is invalid."
        return 1
    fi

    return 0
}

function display_welcome_message()
{
    # PURPOSE:
    #   Display discovered network information using SwiftDialog.
    #
    # RETURN:
    #   0 - Dialog completed successfully.
    #   1 - Display or configuration failure.
    #   2 - User cancelled or dismissed dialog.

    local WelcomeMsg=""
    local dialog_status=0
    local i=0

    # Verify array consistency.

    if (( ${#adapter} != ${#ip_address} )); then
        logMe "ERROR: Network adapter and IP address arrays do not match."
        return 1
    fi

    # Construct the display message.

    case "${IP_DISPLAY_MODE:-ipv4}" in

        ipv4)
            WelcomeMsg="Listed below are the detected IPv4 addresses on your Mac:<br><br>"
            ;;

        ipv6)
            WelcomeMsg="Listed below are the detected IPv6 addresses on your Mac:<br><br>"
            ;;

        both)
            WelcomeMsg="Listed below are the detected IPv4 and IPv6 addresses on your Mac:<br><br>"
            ;;

    esac

    if (( ${#adapter} == 0 )); then
        WelcomeMsg+="No active network connections were detected."
    else
        for (( i = 1; i <= ${#adapter}; i++ )); do
            WelcomeMsg+=" * ${adapter[$i]}: ${ip_address[$i]}<br>"
        done

    fi

    # Construct JSON configuration.

    if ! construct_dialog_header_settings "$WelcomeMsg"; then
        logMe "ERROR: Unable to construct SwiftDialog configuration."
        return 1
    fi

    # Display the dialog.

    logMe "Displaying network information in SwiftDialog."

    "$SW_DIALOG" --jsonfile "$JSON_OPTIONS"
    dialog_status=$?

    # Evaluate SwiftDialog exit status.

    case "$dialog_status" in

        0)
            logMe "INFO: SwiftDialog completed successfully."
            return 0
            ;;

        2|10)
            logMe "INFO: User dismissed SwiftDialog."
            return 2
            ;;

        *)
            logMe "ERROR: SwiftDialog exited with status ${dialog_status}."
            return 1
            ;;

    esac
}

##############################
#
# Main Program
#
##############################

typeset -a adapter
typeset -a ip_address

autoload 'is-at-least'

create_log_directory || cleanup_and_exit 1
check_swift_dialog_install || cleanup_and_exit 1
check_support_files || cleanup_and_exit 1

# Discover physical network adapters and Cisco VPN.

get_nic_info || cleanup_and_exit 1

# Retrieve public IP information.
# A failure here is nonfatal.

get_public_ip_info || logMe "WARNING: Public IP information unavailable."

# Display collected network information.

display_welcome_message
dialog_result=$?

case "$dialog_result" in

    0)
        cleanup_and_exit 0
        ;;

    2)
        logMe "INFO: User cancelled the network information display."
        cleanup_and_exit 0
        ;;

    *)
        logMe "ERROR: Unable to display network information."
        cleanup_and_exit 1
        ;;

esac