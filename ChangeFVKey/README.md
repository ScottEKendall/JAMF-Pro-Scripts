## Create / Change FileVault Recovery Key

 If your MDM server shows that a user doesn't have a key assigned, you can have the user run this script and it will create (or change) the key and escrow it to the server.

Message if a user doesn't have a FV Key

![](./ChangeFVKey-Create.png)

Message if a key exists, with the option to change it

![](./ChangeFVKey-Change.png)

Successful completion

![](./ChangeFVKey-Success.png)

| **Version**|**Notes**|
|:--------:|-----|
| 1.0 | Initial
| 1.1 | Code cleanup
||       Added feature to read in defaults file
||       removed unnecessary variables.
||       Bumped min version of SD to 2.5.0
||       Fixed typos
| 1.2 | Changed JAMF 'policy -trigger' to 'JAMF policy -event'
||       Optimized "Common" section for better performance
||       Fixed variable names in the defaults file section
| 2.0 | Updated SD Version requirements to 3.1.0
||       Added ability to set subtitle, color, and padding from defaults file
| 2.1 | Improved FileVault recovery key generation and escrow workflow
||      Added validation and error handling for fdesetup key regeneration
||      Added validation of Jamf inventory submission
||      Added explicit Jamf binary availability checks
||      Added FileVault Personal Recovery Key status validation
||      Improved logged-in user password validation and retry handling
||      Added XML escaping for credentials passed to fdesetup
||      Improved handling of SwiftDialog exit codes and returned password data
||      Added contextual help explaining password requirements and FileVault recovery keys
||      Improved success, failure, and logging messages
||      Improved credential handling and removal of sensitive command output from logs
||      Improved function return-code handling throughout the workflow
||      General code cleanup and reliability improvements
