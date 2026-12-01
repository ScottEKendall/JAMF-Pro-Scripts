#!/bin/zsh
#
# DeleteExpiredCerts
#
# by: Scott Kendall
#
# Written: 03/03/2026
# Last updated: 12/01/2026
#
# Script Purpose: Identify expired certificates in the current user's login
#                 keychain and the macOS System keychain, protect certificates
#                 that are unsafe for automatic removal, and optionally back up,
#                 remove, and verify eligible expired leaf certificates.
#
# 1.0 - Initial
# 1.1 - Added support to delete expired certificates in system keychain as well as user keychain
#       More logging
# 1.2 - Changed JAMF 'policy -trigger' to JAMF 'policy -event'
# 2.0 - Updated SD Version requirements to 3.1.0
#       Added ability to set subtitle, color, and padding from defaults file
# 2.1 - Refactored certificate scanning and removal workflows
#       Added protected certificate, CA, and private-key identity safeguards
#       Added fail-closed certificate classification and keychain processing
#       Added verified certificate backups with SHA-1 fingerprint validation
#       Added exact certificate deletion and post-removal verification
#       Added detailed expired, protected, candidate, deleted, and failed certificate tracking
#       Improved SILENT / VERBOSE workflows, SwiftDialog messaging, and removal safeguards
#       Removed unused jq dependency

######################################################################################################
#
# Global "Common" variables
#
######################################################################################################
#set -x 
SCRIPT_NAME="DeleteExpiredCerts"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

FREE_DISK_SPACE=$(($( /usr/sbin/diskutil info / | /usr/bin/grep "Free Space" | /usr/bin/awk '{print $6}' | /usr/bin/cut -c 2- ) / 1024 / 1024 / 1024 ))
MAC_RAM=$(($(/usr/sbin/sysctl -n hw.memsize) / 1024**3))" GB"
MAC_CPU=$(/usr/sbin/sysctl -n machdep.cpu.brand_string)

# Swift Dialog version requirements

SW_DIALOG="/usr/local/bin/dialog"
MIN_SD_REQUIRED_VERSION="3.1.0"
HOUR=$(/bin/date +%H)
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

SD_WINDOW_TITLE="Delete Expired Certificates"
SD_ICON_FILE="/System/Applications/Utilities/Keychain access.app"
OVERLAY_ICON="SF=trash.fill,color=black"

# Jamf triggers for support policies

SUPPORT_FILE_INSTALL_POLICY="install_SymFiles"
DIALOG_INSTALL_POLICY="install_SwiftDialog"


# PROTECTED_SUBJECT_PATTERNS:
#   Protects certificates whose own subject matches a listed pattern.
#
# PROTECTED_ISSUER_PATTERNS:
#   Protects ALL certificates issued by an issuer matching a listed pattern.
#   Use issuer entries carefully because they may protect an entire PKI
#   certificate population.
typeset -a PROTECTED_SUBJECT_PATTERNS=(
    # Apple / macOS
    "O=System Identity"
    "O=Apple Inc."
    "OU=Apple Certification Authority"

    # Adobe PKI
    "O=Adobe Systems"
)

typeset -a PROTECTED_ISSUER_PATTERNS=(
    # Apple PKI
    "O=Apple Inc."
    "OU=Apple Certification Authority"

    # Adobe PKI
    "O=Adobe Systems"
)


##################################################
#
# Passed in variables
# 
#################################################

JAMF_PARAMETER_USER="${3:-}"
ACTION_MODE=${4:-"VERBOSE"}   #Verbose mode turned on by default 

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

    [[ -n "${JSON_DIALOG_BLOB:-}" ]] && /bin/rm -f -- "$JSON_DIALOG_BLOB"
    [[ -n "${DIALOG_COMMAND_FILE:-}" ]] && /bin/rm -f -- "$DIALOG_COMMAND_FILE"
    [[ -n "${DIALOG_COMMAND_FILE:-}" ]] && /bin/rm -rf -- "${DIALOG_COMMAND_FILE}.lock"

    exit "$exit_code"
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM

function initialize_user_context ()
{
    LOGGED_IN_USER=$(/usr/sbin/scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ {print $3}')

    if [[ -z "$LOGGED_IN_USER" || "$LOGGED_IN_USER" == "loginwindow" ]]; then
        printf '%s\n' "INFO: No interactive user is logged in."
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

    KEYCHAINS=(
        "$USER_DIR/Library/Keychains/login.keychain-db"
        "/Library/Keychains/System.keychain"
    )
    BACKUP_DIR="$USER_DIR/Desktop/Expired_Certs_Backup_$(date +%Y%m%d_%H%M%S)"
    JAMF_LOGGED_IN_USER="${JAMF_PARAMETER_USER:-$LOGGED_IN_USER}"
    SD_FIRST_NAME="${(C)${JAMF_LOGGED_IN_USER%%.*}}"
    return 0
}

####################################################################################################
#
# Script Specific Functions
#
####################################################################################################

function welcomemsg ()
{
    local actionButton
    local -a MainDialogBody
    local message=""
    local temp=""
    local returnCode=0
    TOTAL_EXPIRED_CERTS=0
    TOTAL_CANDIDATE_CERTS=0
    TOTAL_PROTECTED_CERTS=0

    HELP_MESSAGE="## About Expired Certificate Cleanup<br><br>This utility checks your login and system keychains for expired certificates that may no longer be needed.<br>"
    HELP_MESSAGE+="Before a certificate can be removed, several safety checks are performed. Certificate authorities, Apple and system certificates,<br>"
    HELP_MESSAGE+="certificates associated with a private key, and certificates specifically protected by your organization are excluded from removal.<br><br>"
    HELP_MESSAGE+="**Only expired certificates that pass all safety checks are displayed as eligible for removal.**<br><br>"
    HELP_MESSAGE+="Before removing a certificate, a backup is created and verified to ensure it matches the certificate being removed.<br>"
    HELP_MESSAGE+="After removal, the keychain is checked again to confirm the operation completed successfully.<br><br>"
    HELP_MESSAGE+="If certificates are eligible for removal and you are unsure whether to continue, select Cancel and contact your IT Support team."

    KEYCHAIN_CERTS=$(printf "**%-30s | %-12s | %s**<br><br>" "SHA-1 HASH" "EXPIRED ON" "SUBJECT/CN")
    if ! parse_keychain "view"; then
        PROCESSING_FAILED=1
        logMe "WARNING: One or more keychains could not be fully scanned."

        message="The certificate scan could not be completed for every configured keychain. No certificates will be removed.<br><br>"
        message+="Expired certificates detected: ${TOTAL_EXPIRED_CERTS}<br>"
        message+="Protected certificates: ${TOTAL_PROTECTED_CERTS}<br>"
        message+="Removal candidates found before the scan failed: ${TOTAL_CANDIDATE_CERTS}<br><br>"
        message+="The results shown below may be incomplete. Contact your IT Support team for assistance.<br><br>"

        actionButton="Done"
    else
        if (( TOTAL_CANDIDATE_CERTS > 0 )); then
            message="The certificate scan found ${TOTAL_EXPIRED_CERTS} expired certificate(s). "
            message+="${TOTAL_PROTECTED_CERTS} expired certificate(s) are protected and will not be removed. "
            message+="Certificates eligible for removal are shown below. "
            message+="A verified backup will be created before deletion.<br><br>"

            actionButton="Remove"
        else
            message="The certificate scan found ${TOTAL_EXPIRED_CERTS} expired certificate(s), "
            message+="but none are eligible for automatic removal. "
            message+="Protected identities, certificate authorities, and Apple or System certificates will not be removed.<br><br>"

            actionButton="Done"
        fi
    fi

    if [[ "$actionButton" == "Remove" ]]; then
        message+="$KEYCHAIN_CERTS"
    fi

    MainDialogBody=(
        --message "$SD_DIALOG_GREETING $SD_FIRST_NAME. $message"
        --messagefont size=16
        --subtitle "${BANNER_SUBTITLE}"
        --titlefont "shadow=1, offset=${BANNER_TEXT_PADDING}, color=${BANNER_TEXT_COLOR:l}"
        --icon "${SD_ICON_FILE}"
        --overlayicon "${OVERLAY_ICON},bgcolor=none"
        --bannerimage "${SD_BANNER_IMAGE}"
        --bannertitle "${SD_WINDOW_TITLE}"
        --infobox "${SD_INFO_BOX_MSG}"
        --helpmessage "$HELP_MESSAGE"
        --width 920
        --height 480
        --quitkey 0
        --moveable
        --ontop
        --ignorednd
    )

    MainDialogBody+=(--button1text "$actionButton")
    [[ "$actionButton" == "Remove" ]] && MainDialogBody+=(--button2text "Cancel")

    temp=$("${SW_DIALOG}" "${MainDialogBody[@]}" 2>/dev/null)
    returnCode=$?

    case "$returnCode" in
        0)
            ;;

        2)
            logMe "INFO: User cancelled certificate removal."
            cleanup_and_exit 0
            ;;

        *)
            logMe "ERROR: SwiftDialog exited unexpectedly with code ${returnCode}."
            cleanup_and_exit 1
            ;;
    esac

    if [[ "$actionButton" == "Remove" ]]; then
        TOTAL_EXPIRED_CERTS=0
        TOTAL_CANDIDATE_CERTS=0
        TOTAL_PROTECTED_CERTS=0
        TOTAL_DELETED_CERTS=0
        TOTAL_FAILED_CERTS=0

        if ! parse_keychain "delete"; then
            PROCESSING_FAILED=1
            logMe "WARNING: One or more keychains or certificates could not be processed."
        fi

        logMe "Certificate removal completed. Expired: ${TOTAL_EXPIRED_CERTS}; Protected: ${TOTAL_PROTECTED_CERTS}; Candidates: ${TOTAL_CANDIDATE_CERTS}; Deleted: ${TOTAL_DELETED_CERTS}; Failed: ${TOTAL_FAILED_CERTS}"

        if (( TOTAL_DELETED_CERTS > 0 )); then
            logMe "Certificate backups are available at: ${BACKUP_DIR}"
        fi
    fi
}

function parse_keychain ()
{
    local mode="$1"
    local kc=""
    local certs_with_hashes=""
    local current_pem=""
    local current_hash=""
    local line=""
    local processing_failed=0

    if [[ "$mode" != "view" && "$mode" != "delete" ]]; then
        logMe "ERROR: Invalid keychain processing mode: ${mode}"
        return 1
    fi

    for kc in "${KEYCHAINS[@]}"; do
        if [[ ! -f "$kc" ]]; then
            logMe "ERROR: Expected keychain not found: ${kc}"
            processing_failed=1
            continue
        fi

        logMe "Scanning keychain: ${kc}"

        if ! certs_with_hashes=$(
            /usr/bin/security find-certificate \
                -a \
                -Z \
                -p \
                "$kc" 2>/dev/null
        ); then
            logMe "ERROR: Unable to read certificates from keychain: ${kc}"
            processing_failed=1
            continue
        fi

        current_pem=""
        current_hash=""

        while IFS= read -r line; do

            if [[ "${line:0:12}" == "SHA-1 hash: " ]]; then

                if [[ -n "$current_pem" || -n "$current_hash" ]]; then

                    if [[ -z "$current_pem" || -z "$current_hash" ]]; then
                        logMe "ERROR: Incomplete certificate record encountered in ${kc}."
                        processing_failed=1

                    elif ! print -r -- "$current_pem" | /usr/bin/grep -Fq -- "-----END CERTIFICATE-----"; then
                        logMe "ERROR: Incomplete PEM certificate encountered for ${current_hash} in ${kc}."
                        processing_failed=1

                    elif ! print -r -- "$current_hash" | /usr/bin/grep -Eq '^[[:xdigit:]]{40}$'; then
                        logMe "ERROR: Invalid SHA-1 fingerprint encountered in ${kc}: ${current_hash}"
                        processing_failed=1

                    else
                        process_certificate \
                            "$mode" \
                            "$current_pem" \
                            "$current_hash" \
                            "$kc" ||
                            processing_failed=1
                    fi
                fi

                current_hash="${line#SHA-1 hash: }"
                current_hash="${current_hash//[[:space:]]/}"
                current_hash="${current_hash:u}"
                current_pem=""

            elif [[ "$line" == "-----BEGIN CERTIFICATE-----" ]]; then
                current_pem="${line}"$'\n'

            elif [[ -n "$current_pem" ]]; then
                current_pem+="${line}"$'\n'
            fi

        done <<< "$certs_with_hashes"

        if [[ -n "$current_pem" || -n "$current_hash" ]]; then

            if [[ -z "$current_pem" || -z "$current_hash" ]]; then
                logMe "ERROR: Incomplete final certificate record encountered in ${kc}."
                processing_failed=1

            elif ! print -r -- "$current_pem" | /usr/bin/grep -Fq -- "-----END CERTIFICATE-----"; then
                logMe "ERROR: Incomplete final PEM certificate encountered for ${current_hash} in ${kc}."
                processing_failed=1

            elif ! print -r -- "$current_hash" | /usr/bin/grep -Eq '^[[:xdigit:]]{40}$'; then
                logMe "ERROR: Invalid SHA-1 fingerprint encountered in ${kc}: ${current_hash}"
                processing_failed=1

            else
                process_certificate \
                    "$mode" \
                    "$current_pem" \
                    "$current_hash" \
                    "$kc" ||
                    processing_failed=1
            fi
        fi
    done

    return "$processing_failed"
}

function certificate_is_identity ()
{
    local hash="${1:u}"
    local kc_path="$2"
    local identity_output=""
    local identity_exit=0
    local identity_line=""
    local identity_hash=""

    if [[ -z "$hash" || -z "$kc_path" ]]; then
        return 2
    fi

    if ! print -r -- "$hash" | /usr/bin/grep -Eq '^[[:xdigit:]]{40}$'; then
        return 2
    fi

    if [[ ! -f "$kc_path" ]]; then
        return 2
    fi

    identity_output=$(/usr/bin/security find-identity -a -Z "$kc_path" 2>&1)
    identity_exit=$?

    if (( identity_exit != 0 )); then
        logMe "ERROR: Unable to inspect identities in ${kc_path}: ${identity_output}"
        return 2
    fi

    while IFS= read -r identity_line; do
        identity_hash=$(
            print -r -- "$identity_line" |
                /usr/bin/awk '{
                    for (field = 1; field <= NF; field++) {
                        if ($field ~ /^[[:xdigit:]]{40}$/) {
                            print toupper($field)
                            exit
                        }
                    }
                }'
        )

        if [[ -n "$identity_hash" && "$identity_hash" == "$hash" ]]; then
            return 0
        fi
    done <<< "$identity_output"

    return 1
}

function certificate_exists_in_keychain ()
{
    # PURPOSE:
    #   Determine whether an exact SHA-1 certificate hash remains in a
    #   specific keychain.
    #
    # PARAMS:
    #   $1 - SHA-1 certificate hash
    #   $2 - Keychain path
    #
    # RETURNS:
    #   0 - Certificate exists
    #   1 - Certificate does not exist
    #   2 - Keychain could not be inspected reliably

    local expected_hash="${1:u}"
    local kc_path="$2"
    local certificate_output=""
    local line=""
    local discovered_hash=""

    if [[ -z "$expected_hash" || -z "$kc_path" ]]; then
        return 2
    fi

    if ! print -r -- "$expected_hash" | /usr/bin/grep -Eq '^[[:xdigit:]]{40}$'; then
        return 2
    fi

    if [[ ! -f "$kc_path" ]]; then
        return 2
    fi

    if ! certificate_output=$(/usr/bin/security find-certificate -a -Z "$kc_path" 2>/dev/null); then
        return 2
    fi

    while IFS= read -r line; do
        [[ "${line:0:12}" == "SHA-1 hash: " ]] || continue

        discovered_hash="${line#SHA-1 hash: }"
        discovered_hash="${discovered_hash//[[:space:]]/}"
        discovered_hash="${discovered_hash:u}"

        if [[ "$discovered_hash" == "$expected_hash" ]]; then
            return 0
        fi
    done <<< "$certificate_output"

    return 1
}

function process_certificate ()
{
    local mode="$1"
    local pem="$2"
    local hash="${3:u}"
    local kc_path="$4"

    local not_after=""
    local subject=""
    local expiration_date=""
    local short_hash=""
    local cert=""
    local backup_file=""
    local backup_hash=""
    local delete_output=""
    local keychain_name="${kc_path:t}"
    local safe_keychain_name=""
    local qualification_status=0
    local identity_status=0
    local verification_status=0

    if [[ "$mode" != "view" && "$mode" != "delete" ]]; then
        logMe "ERROR: Invalid certificate processing mode: ${mode}"
        return 1
    fi

    if [[ -z "$pem" || -z "$hash" || -z "$kc_path" ]]; then
        logMe "ERROR: Certificate processing received incomplete data."
        [[ "$mode" == "delete" ]] && (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if ! print -r -- "$hash" | /usr/bin/grep -Eq '^[[:xdigit:]]{40}$'; then
        logMe "ERROR: Certificate processing received an invalid SHA-1 fingerprint: ${hash}"
        [[ "$mode" == "delete" ]] && (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if ! print -r -- "$pem" | /usr/bin/grep -Fq -- "-----BEGIN CERTIFICATE-----"; then
        logMe "ERROR: Certificate ${hash} is missing its PEM BEGIN marker."
        [[ "$mode" == "delete" ]] && (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if ! print -r -- "$pem" | /usr/bin/grep -Fq -- "-----END CERTIFICATE-----"; then
        logMe "ERROR: Certificate ${hash} is missing its PEM END marker."
        [[ "$mode" == "delete" ]] && (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    short_hash="${hash:0:16}..."

    should_process_cert "$pem"
    qualification_status=$?

    case "$qualification_status" in
        0)
            (( TOTAL_EXPIRED_CERTS++ ))
            ;;
        1)
            return 0
            ;;
        3)
            (( TOTAL_EXPIRED_CERTS++ ))
            (( TOTAL_PROTECTED_CERTS++ ))
            logMe "INFO: Skipping expired protected certificate ${short_hash} in ${keychain_name}."
            return 0
            ;;
        4)
            (( TOTAL_EXPIRED_CERTS++ ))
            (( TOTAL_PROTECTED_CERTS++ ))
            logMe "INFO: Skipping expired CA certificate ${short_hash} in ${keychain_name}."
            return 0
            ;;
        5)
            (( TOTAL_EXPIRED_CERTS++ ))
            (( TOTAL_PROTECTED_CERTS++ ))
            logMe "INFO: Skipping expired certificate ${short_hash} in ${keychain_name} because its CA status could not be established."
            return 0
            ;;
        *)
            logMe "ERROR: Unable to classify certificate ${short_hash} in ${keychain_name}."
            [[ "$mode" == "delete" ]] && (( TOTAL_FAILED_CERTS++ ))
            return 1
            ;;
    esac

    certificate_is_identity "$hash" "$kc_path"
    identity_status=$?

    case "$identity_status" in
        0)
            (( TOTAL_PROTECTED_CERTS++ ))
            logMe "INFO: Skipping expired identity certificate ${short_hash} in ${keychain_name}."
            return 0
            ;;
        1)
            ;;
        *)
            logMe "ERROR: Unable to determine identity status for certificate ${short_hash} in ${keychain_name}."
            [[ "$mode" == "delete" ]] && (( TOTAL_FAILED_CERTS++ ))
            return 1
            ;;
    esac

    if ! not_after=$(print -r -- "$pem" | /usr/bin/openssl x509 -noout -enddate 2>/dev/null); then
        logMe "ERROR: Unable to read expiration date for certificate ${short_hash}."
        [[ "$mode" == "delete" ]] && (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if ! subject=$(print -r -- "$pem" | /usr/bin/openssl x509 -noout -subject 2>/dev/null); then
        logMe "ERROR: Unable to read subject for certificate ${short_hash}."
        [[ "$mode" == "delete" ]] && (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    not_after="${not_after#notAfter=}"
    subject="${subject#subject=}"

    expiration_date=$(
        print -r -- "$not_after" |
            /usr/bin/awk '{ print $1, $2, $4 }'
    )

    (( TOTAL_CANDIDATE_CERTS++ ))

    if [[ "$mode" == "view" ]]; then
        cert=$(
            /usr/bin/printf "%-20s | %-12s | %-30.50s" \
                "$short_hash" \
                "$expiration_date" \
                "$subject"
        )

        KEYCHAIN_CERTS+="${cert}<br>"
        logMe "Found certificate eligible for removal in ${keychain_name}: ${cert}"
        return 0
    fi

    #
    # Delete mode
    #

    if [[ -z "$BACKUP_DIR" ]]; then
        logMe "ERROR: The certificate backup directory has not been initialized."
        (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if [[ ! -d "$BACKUP_DIR" ]]; then
        if ! /bin/mkdir -p -- "$BACKUP_DIR"; then
            logMe "ERROR: Unable to create certificate backup directory: ${BACKUP_DIR}"
            (( TOTAL_FAILED_CERTS++ ))
            return 1
        fi

        if ! /usr/sbin/chown "$LOGGED_IN_USER":staff "$BACKUP_DIR"; then
            logMe "ERROR: Unable to set ownership on certificate backup directory: ${BACKUP_DIR}"
            (( TOTAL_FAILED_CERTS++ ))
            return 1
        fi

        if ! /bin/chmod 700 "$BACKUP_DIR"; then
            logMe "ERROR: Unable to secure certificate backup directory: ${BACKUP_DIR}"
            (( TOTAL_FAILED_CERTS++ ))
            return 1
        fi
    fi

    safe_keychain_name="${keychain_name//[^[:alnum:]._-]/_}"
    backup_file="${BACKUP_DIR}/${safe_keychain_name}_${hash}.pem"

    if ! print -r -- "$pem" > "$backup_file"; then
        logMe "ERROR: Unable to back up certificate ${short_hash} to ${backup_file}"
        /bin/rm -f -- "$backup_file"
        (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if [[ ! -s "$backup_file" ]]; then
        logMe "ERROR: Certificate backup is empty for ${short_hash}. Deletion skipped."
        /bin/rm -f -- "$backup_file"
        (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if ! backup_hash=$(
        /usr/bin/openssl x509 \
            -in "$backup_file" \
            -noout \
            -fingerprint \
            -sha1 2>/dev/null
    ); then
        logMe "ERROR: Certificate backup validation failed for ${short_hash}. Deletion skipped."
        /bin/rm -f -- "$backup_file"
        (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    backup_hash="${backup_hash#*=}"
    backup_hash="${backup_hash//:/}"
    backup_hash="${backup_hash//[[:space:]]/}"
    backup_hash="${backup_hash:u}"

    if ! print -r -- "$backup_hash" | /usr/bin/grep -Eq '^[[:xdigit:]]{40}$'; then
        logMe "ERROR: Backup for ${short_hash} returned an invalid SHA-1 fingerprint. Deletion skipped."
        /bin/rm -f -- "$backup_file"
        (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if [[ "$backup_hash" != "$hash" ]]; then
        logMe "ERROR: Backup fingerprint mismatch for ${short_hash}. Deletion skipped."
        logMe "ERROR: Expected SHA-1 ${hash}; backup SHA-1 ${backup_hash}."
        /bin/rm -f -- "$backup_file"
        (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if ! /usr/sbin/chown "$LOGGED_IN_USER":staff "$backup_file"; then
        logMe "ERROR: Unable to set ownership on backup for ${short_hash}. Deletion skipped."
        /bin/rm -f -- "$backup_file"
        (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    if ! /bin/chmod 600 "$backup_file"; then
        logMe "ERROR: Unable to secure backup for ${short_hash}. Deletion skipped."
        /bin/rm -f -- "$backup_file"
        (( TOTAL_FAILED_CERTS++ ))
        return 1
    fi

    logMe "Backed up and verified certificate ${short_hash} to ${backup_file}"

    if ! delete_output=$(
        /usr/bin/security delete-certificate \
            -Z "$hash" \
            "$kc_path" 2>&1
    ); then
        (( TOTAL_FAILED_CERTS++ ))

        if [[ -n "$delete_output" ]]; then
            logMe "ERROR: Unable to delete ${short_hash} from ${keychain_name}: ${delete_output}"
        else
            logMe "ERROR: Unable to delete ${short_hash} from ${keychain_name}."
        fi

        return 1
    fi

    certificate_exists_in_keychain "$hash" "$kc_path"
    verification_status=$?

    case "$verification_status" in
        0)
            (( TOTAL_FAILED_CERTS++ ))
            logMe "ERROR: Certificate ${short_hash} remains in ${keychain_name} after deletion reported success."
            return 1
            ;;
        1)
            (( TOTAL_DELETED_CERTS++ ))
            logMe "Deleted and verified certificate ${short_hash} from ${keychain_name}."
            return 0
            ;;
        *)
            (( TOTAL_FAILED_CERTS++ ))
            logMe "ERROR: Unable to verify removal of certificate ${short_hash} from ${keychain_name}."
            return 1
            ;;
    esac
}

function certificate_is_ca ()
{
    # PURPOSE:
    #   Determine whether the X.509 Basic Constraints extension identifies
    #   the certificate as a certificate authority.
    #
    # RETURNS:
    #   0 - Certificate is a CA certificate
    #   1 - Certificate is not a CA certificate
    #   2 - CA status could not be determined reliably

    local pem="$1"
    local basic_constraints=""

    if [[ -z "$pem" ]]; then
        return 2
    fi

    if ! basic_constraints=$(
        print -r -- "$pem" |
            /usr/bin/openssl x509 \
                -noout \
                -ext basicConstraints 2>/dev/null
    ); then
        return 2
    fi

    if print -r -- "$basic_constraints" |
        /usr/bin/grep -Eiq 'CA[[:space:]]*:[[:space:]]*TRUE'; then
        return 0
    fi

    if print -r -- "$basic_constraints" |
        /usr/bin/grep -Eiq 'CA[[:space:]]*:[[:space:]]*FALSE'; then
        return 1
    fi

    # A missing or ambiguous Basic Constraints value is not enough evidence
    # to authorize destructive processing.
    return 2
}

function certificate_matches_protected_pattern ()
{
    local pem="$1"
    local subject=""
    local issuer=""
    local normalized_subject=""
    local normalized_issuer=""
    local pattern=""
    local normalized_pattern=""

    if [[ -z "$pem" ]]; then
        return 2
    fi

    if ! subject=$(print -r -- "$pem" | /usr/bin/openssl x509 -noout -subject 2>/dev/null); then
        return 2
    fi

    if ! issuer=$(print -r -- "$pem" | /usr/bin/openssl x509 -noout -issuer 2>/dev/null); then
        return 2
    fi

    subject="${subject#subject=}"
    issuer="${issuer#issuer=}"

    normalized_subject=$(print -r -- "${subject:l}" | /usr/bin/sed -E 's/[[:space:]]*=[[:space:]]*/=/g')
    normalized_issuer=$(print -r -- "${issuer:l}" | /usr/bin/sed -E 's/[[:space:]]*=[[:space:]]*/=/g')

    for pattern in "${PROTECTED_SUBJECT_PATTERNS[@]}"; do
        [[ -z "$pattern" ]] && continue

        normalized_pattern=$(print -r -- "${pattern:l}" | /usr/bin/sed -E 's/[[:space:]]*=[[:space:]]*/=/g')

        if print -r -- "$normalized_subject" | /usr/bin/grep -Fq -- "$normalized_pattern"; then
            return 0
        fi
    done

    for pattern in "${PROTECTED_ISSUER_PATTERNS[@]}"; do
        [[ -z "$pattern" ]] && continue

        normalized_pattern=$(print -r -- "${pattern:l}" | /usr/bin/sed -E 's/[[:space:]]*=[[:space:]]*/=/g')

        if print -r -- "$normalized_issuer" | /usr/bin/grep -Fq -- "$normalized_pattern"; then
            return 0
        fi
    done

    return 1
}

function should_process_cert ()
{
    local pem="$1"
    local protection_status=0
    local ca_status=0

    if [[ -z "$pem" ]]; then
        return 2
    fi

    # Verify that the PEM is a valid X.509 certificate.
    if ! print -r -- "$pem" | /usr/bin/openssl x509 -noout >/dev/null 2>&1; then
        return 2
    fi

    # A zero exit code means the certificate is still valid.
    if print -r -- "$pem" | /usr/bin/openssl x509 -checkend 0 -noout >/dev/null 2>&1; then
        return 1
    fi

    # The certificate is expired. Check explicit protection rules.
    certificate_matches_protected_pattern "$pem"
    protection_status=$?

    case "$protection_status" in
        0)
            return 3
            ;;
        1)
            ;;
        *)
            return 2
            ;;
    esac

    # Protect all CA certificates.
    certificate_is_ca "$pem"
    ca_status=$?

    case "$ca_status" in
        0)
            # Expired CA certificate.
            return 4
            ;;
        1)
            # Confirmed non-CA certificate.
            ;;
        *)
            # Expired certificate whose CA status cannot be established.
            return 5
            ;;
    esac


    # Expired, nonprotected, non-CA certificate.
    return 0
}

####################################################################################################
#
# Main Script
#
####################################################################################################

typeset TOTAL_EXPIRED_CERTS=0
typeset TOTAL_CANDIDATE_CERTS=0
typeset TOTAL_PROTECTED_CERTS=0
typeset TOTAL_DELETED_CERTS=0
typeset TOTAL_FAILED_CERTS=0
typeset PROCESSING_FAILED=0

autoload 'is-at-least'

if is-at-least "15" "$(sw_vers -productVersion | xargs)"; then    #File location change in Sequoia and higher
  SD_ICON_FILE="/System/Library/CoreServices/Applications/Keychain Access.app"
fi

check_for_sudo || cleanup_and_exit 1
create_log_directory || cleanup_and_exit 1
initialize_user_context || cleanup_and_exit 1
check_swift_dialog_install || cleanup_and_exit 1
check_support_files || cleanup_and_exit 1
create_infobox_message


logMe "INFO: Running in ${(C)ACTION_MODE} Mode"

# Determine if we should prompt or run silently
case "${ACTION_MODE:l}" in
    verbose)
        welcomemsg
        ;;

    silent)
        TOTAL_EXPIRED_CERTS=0
        TOTAL_CANDIDATE_CERTS=0
        TOTAL_PROTECTED_CERTS=0
        TOTAL_DELETED_CERTS=0
        TOTAL_FAILED_CERTS=0
        PROCESSING_FAILED=0

        if ! parse_keychain "delete"; then
            PROCESSING_FAILED=1
            logMe "ERROR: One or more keychains or certificates could not be processed."
        fi

        logMe "Silent certificate removal completed. Expired: ${TOTAL_EXPIRED_CERTS}; Protected: ${TOTAL_PROTECTED_CERTS}; Candidates: ${TOTAL_CANDIDATE_CERTS}; Deleted: ${TOTAL_DELETED_CERTS}; Failed: ${TOTAL_FAILED_CERTS}"

        if (( TOTAL_DELETED_CERTS > 0 )); then
            logMe "Certificate backups are available at: ${BACKUP_DIR}"
        fi
        ;;

    *)
        logMe "ERROR: Invalid action mode: ${ACTION_MODE}. Expected VERBOSE or SILENT."
        cleanup_and_exit 1
        ;;
esac
if (( PROCESSING_FAILED != 0 || TOTAL_FAILED_CERTS > 0 )); then
    if (( TOTAL_FAILED_CERTS > 0 )); then
        logMe "ERROR: ${TOTAL_FAILED_CERTS} certificate operation(s) failed."
    else
        logMe "ERROR: Certificate processing completed with errors."
    fi

    cleanup_and_exit 1
fi

cleanup_and_exit 0
