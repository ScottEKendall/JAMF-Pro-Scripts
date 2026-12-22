# JAMF Configuration Profile Search

**Version 3.0** | macOS | Jamf Pro + Jamf Platform API

JAMFConfigProfileSearch helps macOS administrators find a setting, preference, application identifier, or other text buried in Jamf-managed configurations. It searches the configuration payloads of **Jamf Pro macOS Configuration Profiles**, **Jamf Blueprints**, or **both** from one SwiftDialog interface.

This is especially useful when inheriting an existing Jamf environment, investigating conflicting settings, or managing enough profiles and Blueprints that it is difficult to remember where a particular key was configured.

Enter a word, phrase, bundle identifier, or preference key. The utility scans the selected source(s), shows progress as it works, and moves matches to the top of the completed results list.

## What's new in 3.0

- **Blueprint searching:** Search configuration data within Jamf Blueprints using the Jamf Platform API.
- **Three search locations:** Configuration Profiles, Blueprints, or Both.
- **One results window:** Combined searches label each result as `[Profile]` or `[Blueprint]` with a distinct icon.
- **Matches first:** Completed results are reordered so matching configurations are easy to find.
- **Optional Platform credentials:** Administrators without Platform API access can still search Configuration Profiles. The Search Location selector is hidden when Platform authentication is unavailable.

## Features

- Case-insensitive, literal-text matching (not regular expressions).
- Searches the contents of configuration payloads, not just item names.
- Parallel processing of Configuration Profiles and Blueprints.
- Live progress and per-item status in SwiftDialog.
- Matching items shown first after the scan completes.
- Jamf Pro OAuth client credentials or supported Classic API authentication.
- Separate Jamf Platform API OAuth authentication for Blueprints.
- Configurable Jamf Pro server and existing managed-preferences branding options.
- API response validation, temporary-file cleanup, and token handling.

## Requirements

- macOS with Jamf Pro access and an interactive logged-in user for SwiftDialog.
- Run the script as root, typically through a Jamf Pro policy or with `sudo`.
- **SwiftDialog 3.1.0 or newer** and `jq`. The script can use existing Jamf policy events to install missing dependencies, if those policies are configured.
- Jamf Pro API credentials with permission to read macOS Configuration Profiles.
- **Optional for Blueprint searching:** Jamf Platform API client credentials, an Environment ID, and Blueprint read access.

### API permissions and credentials

**Jamf Pro API (required)**

For Jamf Pro API Roles and Clients, grant the read privilege for macOS Configuration Profiles (shown as **Read macOS Configuration Policies** in the original setup documentation). The script uses the Jamf Pro Classic API endpoint `JSSResource/osxconfigurationprofiles` to retrieve profiles and their payloads. Verify the effective permissions for that endpoint in your Jamf Pro environment.

**Jamf Platform API (optional)**

To search Blueprints, provision a separate Platform API client with permission to read Blueprints and obtain its:

1. Platform Client ID
2. Platform Client Secret
3. Platform Environment ID (UUID)

The script authenticates against `https://us.api.jamfcloud.com/auth/token` and reads Blueprints through `/blueprints/v1/blueprints`. The Platform API credentials are **not** interchangeable with the Jamf Pro API credentials. The supplied script is configured for the **US** Platform API region; change `PLATFORM_REGION` if your Platform environment uses another region.

**If Platform credentials are absent or initial authentication fails, the script continues with Configuration Profiles only.** Jamf Pro credentials are still required. A Platform API failure after a combined scan has started is not automatically retried as a profile-only scan.

### Jamf Pro script parameters

| Parameter | Purpose | Required? |
| --- | --- | --- |
| 3 | User passed by Jamf Pro | No |
| 4 | Jamf Pro API Client ID or supported account identifier | Yes |
| 5 | Jamf Pro API Client Secret or corresponding credential | Yes |
| 6 | Jamf Pro server URL override | No |
| 7 | Platform API Client ID | No |
| 8 | Platform API Client Secret | No |
| 9 | Platform Environment ID | No |

If parameter 6 is omitted, the script reads the Jamf Pro server URL from the local Jamf configuration. Do not hard-code secrets in the script or publish real credentials in logs, examples, or screenshots.

## How to use

1. Configure the required Jamf Pro API credentials. Optionally provide the three Platform API values.
2. Launch the script on a managed Mac.
3. Enter a search string, for example `com.apple.share.Twitter`.
4. If Platform authentication is available, select **Configuration Profiles**, **Blueprints**, or **Both**. Otherwise, the script searches Configuration Profiles automatically.
5. Review the completed list. Items marked **Found!** appear first, followed by nonmatches and other statuses.

**Result statuses:**

- **Found!**: The literal text was found in the retrieved configuration data.
- **Not Found**: The retrieved configuration data did not contain the text.
- **Not exported!**: Jamf Pro did not return an exported payload for that profile.
- **No configuration data**: The Blueprint response contained no searchable component configuration.
- **Unable to retrieve / error**: The item could not be fully examined; do not treat it as a confirmed nonmatch.

The tool searches available configuration content; it does not determine whether a profile or Blueprint is assigned to, or successfully applied on, a particular device.

## Screenshots

### Welcome screen

![JAMFConfigProfileSearch welcome screen](./JAMFConfigProfileSearch-Welcome.png)

### Results screen

![JAMFConfigProfileSearch results screen](./JAMFConfigProfileSearch-Results.png)

*Update these screenshots for v3.0 to show the Search Location selector and a combined result containing both `[Profile]` and `[Blueprint]` entries. A profile-only screenshot is also useful to demonstrate the optional-credentials workflow.*

## Version history

| Version | Changes |
| --- | --- |
| **3.0** | Added Jamf Platform API Blueprint searches and separate OAuth authentication; Configuration Profiles / Blueprints / Both selector; combined, labeled results; parallel Blueprint scanning; matches-first ordering; optional Platform credentials with profile-only fallback; conditional welcome dialog. |
| **2.1** | Hardened Jamf Pro API calls and error handling; support for multiple Jamf servers; centralized curl timeouts and response validation; improved token handling; JSON profile retrieval; secured temporary files and cleanup; parallel profile processing; serialized SwiftDialog updates and improved progress; literal case-insensitive matching. |
| **2.0** | Required SwiftDialog 3.1.0; added configurable subtitle, title color, and banner padding from defaults. |
| **1.3** | Changed Jamf policy invocation to `policy -event`; optimized common setup and corrected defaults variable names. |
| **1.2** | Added case-insensitive searching and optional configuration from a `.plist` defaults file. |
| **1.1** | Added validation that API credentials are supplied. |
| **1.0** | Initial Configuration Profile search utility. |

## Notes

- The search uses literal, case-insensitive matching within the configuration data returned by the APIs.
- Blueprint access depends on the Platform API client permissions and environment configuration.
- Keep the SwiftDialog banner/support-file paths and Jamf installation policy event names aligned with your deployment environment.
