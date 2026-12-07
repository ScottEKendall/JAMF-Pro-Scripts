# WhatsMyIP

**Version 2.0.0 | macOS network diagnostics with SwiftDialog**

WhatsMyIP is a zsh utility for macOS and Jamf Pro that presents the Mac's active network addresses in a clear SwiftDialog window. Version 2.0 adds dual-stack IPv4/IPv6 discovery, selectable display modes, multiple public IP observations, and ISP/geolocation information.

## Features

- **Physical interfaces:** Detects usable addresses on Ethernet, Wi-Fi, Thunderbolt, and other hardware ports; includes the BSD interface name (such as `en4`). Interfaces without addresses in the selected family are omitted.
- **IPv6 awareness:** Shows global stable and temporary addresses and unique-local addresses when assigned; excludes link-local addresses from the display. The “Stable” label reflects the absence of a temporary flag, not a guarantee of permanence.
- **Wi-Fi:** Displays the SSID when available.
- **Optional Cisco VPN detection:** Detects Cisco Secure Client or legacy AnyConnect and displays assigned IPv4/IPv6 client addresses when available. The app continues normally when Cisco is not installed or connected.
- **Public IPs:** Queries multiple external services, validates responses, and deduplicates identical addresses. Different destinations can report different egress IPs, especially with VPN, proxy, or split-tunnel routing.
- **ISP and location:** Uses an external geolocation service to label each public IP with its reported ISP and approximate location. Geolocation is not the Mac's physical location.
- **Resilient operation:** Public lookup failures do not prevent local network information from being displayed. Network requests have timeouts.
- **SwiftDialog:** Uses `jq` to generate JSON and supports OK, Close, and Escape dismissal.

## Display modes

| Mode | Information shown |
| --- | --- |
| `ipv4` | IPv4 addresses only (**default**) |
| `ipv6` | IPv6 addresses only |
| `both` | All available IPv4 and IPv6 addresses |

Filtering occurs during discovery, so unselected public address-family lookups are skipped. An interface with no usable address in the selected mode is not shown.

## VPN configuration and portability

VPN reporting is **optional**. The built-in parser currently supports **Cisco Secure Client** and legacy **Cisco AnyConnect**, using the output of the Cisco `vpn stats` command. Other administrators do **not** need Cisco installed to use WhatsMyIP: physical adapters and public IP reporting continue independently.

For easier customization, the recommended configuration block near the top of `WhatsMyIP.sh` is:

```zsh
# Optional Cisco VPN reporting
VPN_DETECTION_ENABLED=true
VPN_CLIENT_TYPE="cisco"
VPN_DISPLAY_NAME="Cisco VPN"

VPN_CLIENT_BINARIES=(
    "/opt/cisco/secureclient/bin/vpn"
    "/opt/cisco/anyconnect/bin/vpn"
)
```

| Setting | Purpose |
| --- | --- |
| `VPN_DETECTION_ENABLED` | Set to `false` to skip VPN detection entirely. |
| `VPN_CLIENT_TYPE` | Currently supported parser: `cisco`. Other types require additional code. |
| `VPN_DISPLAY_NAME` | Label displayed in SwiftDialog. |
| `VPN_CLIENT_BINARIES` | Candidate executable paths checked in order. |

**To customize Cisco paths:** Add or replace executable paths in `VPN_CLIENT_BINARIES`. The executable must be able to run Cisco-compatible `vpn stats` and return the expected `Client Address (IPv4)` and `Client Address (IPv6)` fields.

**To disable VPN reporting:** Set `VPN_DETECTION_ENABLED=false`. No VPN entry will be shown; the rest of the network report remains available.

**Using another VPN client:** Changing the binary path or display label **does not add support** for GlobalProtect, FortiClient, Zscaler, native macOS VPN, or other clients. Their command interfaces and output formats differ. A client-specific detection/parser function must be implemented and tested before advertising compatibility.

> **Implementation note:** These variables are the proposed administrator-facing configuration from the v2.0 review. Ensure the script's `get_nic_info()` VPN section has been updated to read them before relying on `VPN_DETECTION_ENABLED`, `VPN_CLIENT_TYPE`, `VPN_DISPLAY_NAME`, or `VPN_CLIENT_BINARIES`. Otherwise the original hard-coded Cisco detection remains in effect.

## Jamf Pro configuration

Upload `WhatsMyIP.sh` as a Jamf Pro script and set **Parameter 4** to one of:

- `ipv4`
- `ipv6`
- `both`

An empty parameter uses `ipv4`; invalid values fall back to `ipv4`. The script also uses Jamf's standard Parameter 3 for the logged-in username. The current script reads the mode from **Parameter 4**, not from a positional `$1` argument for direct Terminal execution.

### Requirements

- macOS with zsh
- SwiftDialog **3.1.0 or later**
- `jq`
- Root execution for the managed workflow
- A logged-in graphical user session for SwiftDialog
- Internet access for public IP and geolocation results (local discovery can still work without it)
- Jamf Pro and configured installation policies if dependencies/support assets must be installed automatically

The script can use managed defaults for support-file paths, banner image, subtitle, and banner styling. Adapt organization-specific settings and Jamf policy triggers before deploying elsewhere.

## Screenshots

The utility supports three views suitable for documentation:

1. **IPv4 only:** Physical interfaces, Cisco VPN IPv4, and observed public IPv4 addresses.
2. **IPv6 only:** Local stable/temporary IPv6 and observed public IPv6.
3. **Both:** Combined dual-stack information.

Add your sanitized screenshots to the repository and reference their actual filenames here. **Before publishing**, remove or irreversibly mask IP addresses, SSIDs, location details, and any internal branding not approved for public use.

## Privacy and security notes

- Public IP and geolocation queries send the observed address to external services. Review service usage and your organization's privacy requirements.
- Public IP observations are **destination-specific**; an ISP label does not prove the exact route or VPN policy used.
- The current temporary SwiftDialog JSON file uses permission mode `644` for compatibility with the logged-in graphical session. Other local accounts can read it while it exists. Restricting access to the intended user should be completed before broad deployment.
- Confirm that `JQ_FILE_INSTALL_POLICY` is defined and points to a valid Jamf policy if automatic `jq` installation is required.
- Test unusual SSIDs and other dynamic text for safe SwiftDialog message rendering before release.

Display Both IPv4 and IPv6

![](./WhatsMyIP.png)

Display Only IPv4

![](./WhatsMyIPv4.png)

Display Only IPv6

![](./WhatsMyIPv6.png)

| **Version**|**Notes**|
|:--------:|-----|
| 1.0 | Initial
| 1.1 | Code cleanup to be more consistent with all apps
| 1.2 | Reworked logic for all physical adapters to accommodate for older macs
| 1.3 | Included logic to display Wifi name if found
| 1.4 | Changed logic for Wi-Fi name to accommodate macOS 15.6 changes
||       Reworked top section for better idea of what can be modified
| 1.5 | Code cleanup
||      Added feature to read in defaults file
||       removed unnecessary variables.
||       Fixed typos
| 1.6 | Changed JAMF 'policy -trigger' to 'JAMF policy -event'
||       Optimized "Common" section for better performance
||       Fixed variable names in the defaults file section
| 1.7 | Reworked logic to get all active physical adapters.  This allows for better support of older macs with multiple Ethernet ports and Thunderbolt adapters.
||       Rename any adapter with "Ethernet" or "LAN" in the name to just "Ethernet"
||       Check for both Cisco Secure Client and AnyConnect for VPN IP collection
| 1.8 | Fixed logic to check for VPN IP to look for "Not Available" instead of just checking if the variable is empty.
| 1.9 | # 1.9 - Added logic to display the Wi-Fi network name next to the IP address for Wi-Fi connections.  
||       This will help users identify which network they are connected to, especially if they have multiple Wi-Fi networks with different IP addresses.
||       Reworked VPN logic detection (put inside of a do...while loop) to be more efficient and to accommodate for any VPN client that may be installed in the future (instead of just checking for specific clients). 
| 2.0.0 | Added full dual-stack IPv4 and IPv6 network discovery.
||         Added support for IPv4-only, IPv6-only, and combined display modes.
||        Added Jamf Pro Parameter 4 support for selecting the IP display mode.
||        Added detection of stable, temporary, and unique-local IPv6 addresses.
||        Added IPv6 detection for Cisco Secure Client and AnyConnect.
||        Added multiple public IPv4 address discovery with duplicate filtering.
||        Added public IPv6 address discovery and validation.
||        Added ISP identification and geolocation for public IPv4/IPv6 addresses.
||        Improved network interface discovery and Wi-Fi SSID handling.
||        Reworked SwiftDialog JSON generation using jq for safer formatting.
||        Improved SwiftDialog layout, cancellation handling, and exit codes.
||        Added network lookup timeouts and improved error handling.
||        Improved temporary JSON file creation and cleanup.
||        General code cleanup and logging improvements.

