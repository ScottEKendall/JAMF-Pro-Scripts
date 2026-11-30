# Clear Browser Cache

A Jamf Pro utility for clearing browser cache, history, cookies, and website data from supported browsers on macOS.

This project originally grew out of a simple need: provide users with a "one stop shop" for clearing browser data without requiring them to navigate the settings of every installed browser individually.

The utility supports:

- Safari
- Google Chrome
- Microsoft Edge
- Mozilla Firefox

It can run interactively using SwiftDialog or unattended using a Jamf Pro parameter.

![Browser cleanup](./ClearBrowserCache.png)

---

## Features

- Detects supported browsers installed on the Mac
- Presents installed browsers through a SwiftDialog selection window
- Allows users to choose which browsers should be cleaned
- Supports unattended cleanup using Jamf Parameter 4
- Safely quits browsers before modifying browser data
- Waits for browsers to terminate before continuing
- Supports multiple Google Chrome and Microsoft Edge profiles
- Attempts to preserve important browser configuration and user data
- Clears browser cache, history, cookies, sessions, and website data
- Provides detailed logging
- Returns cleanup failures to Jamf Pro
- Supports configurable SwiftDialog branding through a managed defaults file

---

## Requirements

- macOS
- Jamf Pro
- zsh
- SwiftDialog 3.1.0 or later for interactive mode

SwiftDialog is not required when the utility is run using force mode.

The script can use Jamf policies to install or update SwiftDialog and retrieve required support files when running interactively.

---

## Interactive Mode

When the script runs normally, it displays a SwiftDialog window containing the supported browsers installed on the Mac.

The user can select which browsers should be cleaned before continuing.

Installed browsers are selected by default.

The script then:

1. Reads the selected browsers from the SwiftDialog JSON response.
2. Quits each selected browser.
3. Waits for the browser to terminate.
4. Clears the appropriate browser data.
5. Preserves supported browser configuration where applicable.
6. Logs the result of each cleanup operation.
7. Returns a failure to Jamf Pro if one or more selected browser cleanups fail.

Selecting **Cancel** exits the utility without performing browser cleanup.

---

## Force Mode

Version 2.0 adds an unattended cleanup mode designed for Jamf Pro policies and remediation workflows.

Set **Jamf Parameter 4** to:

```text
--force
```

When force mode is enabled:

- SwiftDialog is not displayed
- SwiftDialog is not required or installed
- Support files used by the interactive dialog are not required
- All supported browsers are targeted
- Missing browsers or browser profiles are safely skipped
- Existing browser cleanup and error-handling functions are used
- Any cleanup failure is returned to Jamf Pro

Example Jamf configuration:

```text
Parameter 4: --force
```

Leave Parameter 4 blank to use the normal interactive workflow.

The script also recognizes the following values as force mode:

```text
--force
force
true
yes
```

Values are case-insensitive.

---

## Browser Handling

### Google Chrome

Google Chrome supports multiple user profiles. The utility processes:

```text
Default
Profile 1
Profile 2
Profile 3
...
```

For each profile, the script temporarily preserves:

- Preferences
- Bookmarks
- Bookmark backups
- Favicons
- Extensions

The existing profile is then cleared, recreated, and the preserved data is restored.

File ownership is restored to the logged-in user after processing.

---

### Microsoft Edge

Microsoft Edge uses the same multi-profile approach as Google Chrome.

Supported profiles include:

```text
Default
Profile 1
Profile 2
Profile 3
...
```

For each profile, the utility preserves:

- Preferences
- Bookmarks
- Bookmark backups
- Favicons
- Extensions

Microsoft Teams is also quit before Edge data is modified because Teams can use Microsoft Edge browser components and associated resources.

The utility waits for both Teams and Edge to terminate before continuing with profile cleanup.

---

### Safari

Safari cleanup targets Safari-specific data rather than deleting the user's complete macOS cookies directory.

The utility clears supported Safari data including:

- History databases
- Cookies
- Website data
- Local storage
- Safari caches
- WebKit website data
- Download history
- Favicons and touch-icon caches

Safari is quit and allowed to terminate before its databases and website data are modified.

Bookmarks and general Safari configuration are not intentionally removed.

> **Note:** Access to some Safari data may require the appropriate Full Disk Access configuration when the script is deployed through Jamf Pro.

---

### Mozilla Firefox

The utility detects and processes all Firefox profile directories.

Cleanup targets data including:

- Cache
- Browsing history
- Cookies
- Form history
- Session data
- Local website storage
- Offline cache
- Website data

Firefox is quit before its profile databases are modified.

The script does not intentionally remove Firefox extensions, saved-login files, or general profile configuration.

---

## Browser Shutdown

Browser data is not modified while the corresponding browser is intentionally left running.

For each selected browser, the utility:

1. Detects whether the application is running.
2. Requests that it quit.
3. Waits up to 10 seconds for the process to exit.
4. Stops cleanup for that browser if it cannot be closed safely.

This helps prevent active browser processes from writing back to databases while they are being cleaned.

---

## Logging

Logging is written to:

```text
<SUPPORT_DIR>/logs/ClearBrowserCache.log
```

The support directory can be configured using the managed defaults file.

The log records details including:

- Execution mode
- Browser selections
- Browser shutdown
- Profile discovery
- Backup and restore operations
- Cleanup operations
- Errors and warnings
- Final cleanup status

Force and interactive executions are identified separately in the log.

---

## SwiftDialog Configuration

The interactive interface supports configurable values from:

```text
/Library/Managed Preferences/com.gianteaglescript.defaults.plist
```

Supported settings include:

- Support file directory
- Banner image
- Banner subtitle
- Banner padding
- Banner title font color

Default values are used if settings are unavailable.

SwiftDialog 3.1.0 or later is required for interactive mode.

---

## Jamf Pro Deployment

The same script can support both interactive and unattended policies.

### Interactive / Self Service

Configure the script normally and leave Parameter 4 blank.

```text
Parameter 4:
```

The user receives the SwiftDialog browser-selection interface.

### Unattended / Remediation

Set Parameter 4 to:

```text
--force
```

The script bypasses all user interaction and attempts to clean all supported browsers.

This makes it possible to maintain separate Jamf policies while using the same script:

```text
Clear Browser Cache
    Interactive / Self Service
    Parameter 4: blank

Force Clear Browser Cache
    Unattended / remediation
    Parameter 4: --force
```

---

## Safety and Error Handling

Before destructive browser operations occur, the script validates that:

- It is running as root
- A valid console user was detected
- The console user is not `root`
- The console user is not `loginwindow`
- A valid user home directory was identified
- The user home directory is not `/`

Browser cleanup functions return individual success or failure results.

If one browser fails, the utility continues attempting the remaining selected browsers and reports the overall job as failed when processing is complete.

Temporary files and browser backup directories are removed as part of cleanup.

---

## Version History

| **Version**|**Notes**|
|:--------:|-----|
| 1.0 | Initial
| 1.1 | Remove the MAC_HADWARE_CLASS item as it was misspelled and not used anymore.
| 1.2 | Code cleanup / Added feature to read in defaults file / removed unnecessary variables.
||      Added feature to read in defaults file
||      removed unnecessary variables.
||       Fixed typos
| 1.3 | Fixed window layout for Tahoe & SD v3.0
| 1.4 | Changed JAMF 'policy -trigger' to 'JAMF policy -event'
||       Optimized "Common" section for better performance
||       Fixed variable names in the defaults file section
| 2.0 | Updated SD Version requirements to 3.1.0
||       Added ability to set subtitle, color, and padding from defaults file
| 2.1 | Added unattended force-clear mode using Jamf parameter 4
||       Added validation of the logged-in user and home directory before destructive operations
||      Added browser shutdown verification with timeout handling before clearing browser data
||      Added multi-profile support for Google Chrome and Microsoft Edge
||      Added preservation and restoration of Chrome and Edge bookmarks, preferences, favicons, and extensions
||      Added Microsoft Teams shutdown handling before clearing Microsoft Edge data
||      Reworked Safari cleanup to target Safari-specific cache, history, cookies, and website data
||      Reworked Firefox cleanup to support multiple profiles and targeted cache, history, cookie, session, and website data removal
||      Added structured SwiftDialog JSON response parsing using plutil
||      Added support for dynamically handling browsers that are not installed
||      Improved temporary file creation, cleanup, and permission handling
||      Improved browser cleanup error handling and propagation of failures to Jamf
||      Added separate logging for interactive and forced browser cleanup modes
||      Improved overall logging, validation, and cleanup workflow