# MoveDesktopDocs

**MoveDesktopDocs** is an administrator-run macOS utility for recovering a former user's **Desktop** and **Documents** files to a secure location under `/Users/Shared`.

It copies the available files, verifies the recovered data, and then, when the source is an eligible inactive account, lets the administrator choose whether to **keep or remove the originals**. Recovery from an orphaned home directory is supported, but its originals are always preserved.

## Example scenario

An employee has left the organization, and their Mac is being prepared for reassignment. Important documents may still be stored in that employee's Desktop or Documents folders.

An administrator runs MoveDesktopDocs locally, selects the former user's home directory, and recovers the files to `/Users/Shared/<shortname>/`. After verification, the administrator can preserve the originals or, for an eligible inactive existing account, explicitly authorize removal of the verified source contents. The original Desktop and Documents directories themselves remain in place.

## Features

- **SwiftDialog interface:** Select a source, confirm recovery, and review a clear completion or failure summary.
- **Existing and orphaned accounts:** Recover data from an existing local account or a home directory whose account record is no longer present.
- **Protected-account exclusions:** Configured administrator or service accounts are hidden from selection and blocked from source deletion.
- **Flexible folder recovery:** Recover Desktop, Documents, or both; missing or empty folders are handled gracefully.
- **Disk-space preflight:** Check available space before copying, with configurable reserve and buffer settings.
- **Verified copying:** Compare source and recovered file contents and supported macOS metadata before cleanup.
- **Secure destination:** Create a restricted recovery directory and validate its security and expected contents.
- **Optional source cleanup:** Offer deletion only after successful verification, explicit administrator confirmation, and an existing account passing the script's inactivity checks.
- **Orphaned-directory preservation:** Never delete original data from an orphaned home directory.
- **Clear reporting:** Distinguish successful recovery, preserved originals, completed removal, and partial failures requiring review.

## How it works

1. Run the script locally as an administrator with root privileges.
2. Select an eligible source home directory in SwiftDialog.
3. Review the available folders and confirm recovery.
4. MoveDesktopDocs copies and verifies the recoverable data under `/Users/Shared/<shortname>/`.
5. For eligible existing accounts, choose **Keep Originals** or **Delete Originals**. Deletion is blocked when interactive account activity is detected or the inspection is inconclusive.
6. Review the completion summary and recovery location.

> **Important:** The script's inactivity classification means no interactive login was detected by its checks. It does not guarantee that background services cannot access the files or that the account cannot log in later. Use the deletion option only for accounts that have genuinely left use of the Mac and with appropriate administrative authorization.

## Administrator configuration

Edit the **Administrator Configuration** section near the beginning of `MoveDesktopDocs.sh`:

| Setting | Default | Purpose |
|---|---|---|
| `DISK_SPACE_BUFFER_PERCENT` | `25` | Extra capacity allowance above estimated source size. |
| `DISK_SPACE_MIN_FREE_GB` | `10` | Minimum free-space reserve in GB. |
| `PROTECTED_ACCOUNTS` | `root`, `localmgr`, `admin` | Short names excluded from selection and permanent source deletion. |

Add any additional managed administrator or service accounts to `PROTECTED_ACCOUNTS`. This list does **not** automatically include every member of the local administrator group.

Variables in the **Internal Application State** section are managed by the script and should not be changed as deployment settings.

## Requirements

- macOS and SwiftDialog 3.1.0 or later.
- Local administrator execution with root privileges.
- Sufficient free space for the recovered data.
- A local interactive session for SwiftDialog prompts.

## Safety and limitations

- An existing destination is not automatically overwritten.
- Source deletion is optional, not part of the initial copy.
- Deletion applies to verified contents of Desktop and Documents, not the home directory or the Desktop/Documents root folders.
- Orphaned home directories are recovery-only; their originals are preserved.
- Source deletion is not an atomic transaction. If cleanup is interrupted or partially fails, inspect both source and destination before retrying.
- Recovery copies are restricted by default. Administrators can review and transfer recovered data using their organization's approved procedures.

## Screenshots 

Inital Welcome Screen
![Welcome](./MoveDesktopDocs-Welcome.png)

Confirmation of what is about to happen
![Confirmation](./MoveDesktopDocs-Confirmation.png)

What to do with the originals
![Originals](./MoveDesktopDocs-Originals.png)

Final confirmation
![Final](./MoveDesktopDocs-Final.png)

## Version history

| Version | Changes |
|---|---|
| **1.0** | Initial release. |
| **1.1** | Updated window layout for macOS Tahoe and SwiftDialog 3.0. |
| **1.2** | Updated Jamf policy invocation to `-event`; optimized common functions and defaults handling. |
| **2.0** | Updated SwiftDialog requirement to 3.1.0 and added configurable subtitle, text color, and padding. |
| **3.0** | Major recovery redesign: existing/orphaned account support, protected-account filtering, flexible folder recovery, content and metadata verification, secure destinations, optional verified cleanup for inactive existing accounts, and improved SwiftDialog reporting. |

