## Wallpaper Picker

This nifty little script will allow your users to pick from a selection of custom wallpaper using the carousel effect built into Swift Dialog.  The users can optionally choose which display the wallpaper can be set on.

This uses the free "Desktoppr" app found here: https://github.com/scriptingosx/desktoppr. So you will need to have this packaged up and made available from your MDM server.

The wallpapers can be either .PNG or .JPG (this can be changed in the script) and needs to be available in the location of your choosing.  If the Wallpaper directory doesn't exist, it will install it via a JAMF policy trigger during execution.

By default the window opens again after a wallpaper is set, so users can try another picture or set a different one on each display. Set script parameter 4 to `Yes` to close the window once a wallpaper is set.

| **Parameter** | **Purpose** | **Values** | **Default** |
|:--:|---|---|:--:|
| 4 | Close the window after setting a wallpaper | `Yes`, `No` | `No` |

![](./WallpaperPicker.png)

| **Version**|**Notes**|
|:--------:|-----|
| 1.0 | Initial
| 1.1 | Changed JAMF 'policy -trigger' to 'JAMF policy -event'
||       Optimized "Common" section for better performance
||       Fixed variable names in the defaults file section
| 2.0 | Updated SD Version requirements to 3.1.0
||       Added ability to set subtitle, color, and padding from defaults file
| 2.1 | Added option to close the window after a wallpaper is set (parameter 4)

