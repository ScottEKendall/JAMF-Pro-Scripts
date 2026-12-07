# ViewLogs

**A SwiftDialog-based log viewer and diagnostic sharing utility for macOS administrators using Jamf Pro.**

ViewLogs makes it easier to inspect a selected portion of a macOS log without opening Terminal or manually copying diagnostic output. Administrators can configure the log path and number of lines to display through a Jamf Pro policy. When additional assistance is needed, users can create a prepopulated message in **Microsoft Outlook for Mac**, choosing either a readable HTML report or the selected log entries as a `.log` attachment. Messages are opened for review and **are never sent automatically**.

## Highlights

- **Simple log viewing:** Display selected log entries in a SwiftDialog window.
- **Jamf Pro integration:** Configure the log and presentation using policy parameters and supported defaults.
- **Two email formats:** Choose **Inline HTML** or **File Attachment** from the email dialog.
- **Useful diagnostic context:** Include computer name, serial number, logged-in user, macOS version, source log path, and requested line count.
- **Readable HTML reports:** Preserve line breaks, indentation, Unicode, and literal special characters through HTML escaping.
- **Safe, user-controlled sharing:** Validate the recipient address, open an Outlook compose window, and require the user to review and send.
- **Size safeguards:** Limit inline log content to 100,000 bytes; use attachment mode for larger selections, subject to the configured attachment limit.
- **Cancellation and cleanup:** Handle Close/Escape and cancelled email prompts without initiating an email; manage temporary log storage.

## Screenshots

### Log viewer

![ViewLogs log viewer](./ViewLogs.png)

### Email workflow

![ViewLogs email workflow](./ViewLogs_Email.png)

> The existing screenshots are retained. Consider updating `ViewLogs_Email.png` to show the new **Include Log As** dropdown and Outlook attachment option.

## How it works

1. Launch ViewLogs from a Jamf Pro policy or an authorized local invocation.
2. View the requested log entries in the SwiftDialog window.
3. Select **Create Email** if the log needs to be shared.
4. Enter a recipient address and choose **Include Log As**:
   - **Inline HTML (default):** Adds the selected entries to a styled, monospaced section of the email body. Best for shorter logs.
   - **File Attachment:** Adds the selected entries as a `.log` file and keeps a concise diagnostic summary in the email body. Best for longer logs or when a text file is preferable.
5. Review the generated Outlook message, including the recipient and any sensitive log content, before choosing whether to send it.

**Cancel** or **Escape** closes the relevant dialog without creating an email. ViewLogs does not send messages automatically.

## Email options and limits

| Option | Content | Size behavior |
| --- | --- | --- |
| Inline HTML | Diagnostic summary plus HTML-escaped log text in the body | Rejects selections above **100,000 bytes** rather than silently truncating them |
| File Attachment | Diagnostic summary in the body plus a `.log` attachment containing the selected entries | Supports larger selections, up to the configured **10 MiB** attachment limit |

The attachment contains the **imported selection**, not necessarily the entire original source log. Outlook attachment creation uses AppleScript in the logged-in user's session. Attachment files are staged with restricted permissions; verify that the integrated cleanup behavior is enabled and tested before production deployment.

**Privacy:** System logs can contain usernames, paths, tokens, identifiers, or other sensitive information. Review the message and attachment before sending, and use an approved recipient.

## Requirements

- macOS with a supported installation of **SwiftDialog** (the existing version history notes a minimum of **3.1.0**).
- **Microsoft Outlook for Mac** for the email workflow, with AppleScript automation permitted in the user's session.
- **Jamf Pro** for policy-based deployment (or appropriate permissions for local execution).
- macOS command-line utilities used by the script, including `jq`, `perl`, and `osascript`.

Outlook automation and permissions should be tested in the target management environment, especially when ViewLogs is launched as root through Jamf.

## Jamf Pro configuration

### Script parameters

![ViewLogs script parameters](./ViewLogs_Params.png)

### Example policy

![Sample Jamf Pro policy with customized parameters](./ViewLogs_Example.png)

Configure the source log, number of lines, and available display settings to suit your environment. Validate any user-supplied log path before deploying a policy broadly.


| **Version**|**Notes**|
|:--------:|-----|
| 1.0 | Initial
| 1.1 | Remove the MAC_HADWARE_CLASS item as it was misspelled and not used anymore...
| 1.2 | Made the variable EMAIL_APP to choose while mail app you want to use and automatically pasted the log contents into the body
| 1.3 | Code cleanup
||       Added feature to read in defaults file
||       removed unnecessary variables.
||       Fixed typos
| 1.4 | Changed JAMF 'policy -trigger' to 'JAMF policy -event'
||       Optimized "Common" section for better performance
||       Fixed variable names in the defaults file section
| 2.0 | Updated SD Version requirements to 3.1.0
||       Added ability to set subtitle, color, and padding from defaults file
| 3.0 | Added Microsoft Outlook for Mac email integration using AppleScript.
||       Added user-selectable Inline HTML and File Attachment email options.
||       Added formatted HTML diagnostic reports with computer information.
||       Added HTML escaping to preserve log contents and special characters.
||      Added support for attaching selected log entries as .log files.
||      Added email size validation and attachment staging safeguards.
||      Improved SwiftDialog navigation, cancellation, and Escape handling.
||      Enhanced log validation, import handling, and temporary-file cleanup.
||      Improved error handling and diagnostic logging throughout.
||      Email messages open for review and are never sent automatically.