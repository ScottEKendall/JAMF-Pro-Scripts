## Delete Printers

We have removed admin rights from users, but if they want to delete an individual printer, they will still need elevated rights to do that, so I wrote this handy utility that can be run from JAMF Self Service (or any MDM) from a controlled environment, so that the users don't need elevated rights.

Welcome Screen

![](./DeletePrinters-Welcome.png)

Confirmation Screen

![](./DeletePrinters-Confirm.png)

## History ##

| **Version**|**Notes**|
|:--------:|-----|
| 1.0 |  Initial Release |
| 2.0 | Updated SD Version requirements to 3.1.0
||       Added ability to set subtitle, color, and padding from defaults file
| 3.0 | Redesigned printer selection and removal workflow
||       Added SwiftDialog printer status display and confirmation before removal
||      Added printer queue validation before executing lpadmin removal
||      Added secure temporary JSON and command file handling with automatic cleanup
||      Improved SwiftDialog installation/version validation and support-file handling
||      Added JSON-safe list item and dropdown generation
||      Improved CUPS printer status detection and error handling

