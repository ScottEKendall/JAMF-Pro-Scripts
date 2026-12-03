# Remove Adobe Apps

RemoveAdobeApps is a macOS/Jamf Pro utility for reviewing and selectively uninstalling older Adobe products. **Version 3.0** redesigns discovery around AdobeUninstaller's installed-product inventory instead of maintaining hardcoded application names, SAP codes, and release mappings.

> **Safety first:** Products are removable only when their AdobeUninstaller record can be uniquely associated with an installed application bundle and all configured protection checks pass. Products that cannot be resolved remain visible but disabled. Always test in dry-run mode before using live removal.

## How it works

1. Retrieve and strictly validate the `AdobeUninstaller --list` inventory.
2. Build a JSON product catalog keyed by `SapCode#BaseVersion`.
3. Match inventory records to application bundles and their `CFBundleShortVersionString` values. Ambiguous or unsupported layouts remain ineligible.
4. Protect the configured release year and newer, plus the newest installed release of each Adobe product family by default.
5. Show eligible and protected products in SwiftDialog, or select eligible products automatically in silent mode.
6. Revalidate inventory, catalog identity, and protection immediately before each uninstall.
7. For live removal, compare inventories before and after the operation. Stop the queue if the outcome is unexpected or cannot be verified.

The catalog broadens discovery beyond the four Adobe families used during development, but **does not guarantee removal support for every Adobe product or installation layout**. Adobe XD and Creative Cloud Desktop, for example, may be shown but excluded when their identity or release-year protections cannot be established.

## Execution modes

### Prompt method

Displays an Adobe application selection dialog, followed by explicit confirmation and a per-application progress dialog. Protected or unresolved entries are disabled. The final progress screen distinguishes dry-run validation from verified removal.

**Selection screen**

![Selection Screen](./RemoveAdobe_selection.png)

**Confirmation screen**

![Confirmation Screen](./RemoveAdobe_confirm.png)

**Removal progress**

![Removal](./RemoveAdobe_removal.png)

### Silent method

Processes only catalog entries that pass every eligibility and protection check, without user interaction. Intended for Jamf Pro policies and other unattended administration. Use dry-run mode to review the selected product identifiers before live deployment.

## Jamf Pro script parameters

| Parameter | Purpose | Accepted values | Default |
|---|---|---|---|
| 4 | Protected Adobe release year | Four-digit year | **Required** |
| 5 | Execution mode | `Prompt`, `Silent` | `Prompt` |
| 6 | Removal scope | `All`, `CConly` | `All` |
| 7 | Allow configured-year/newer removal | `Yes`, `No` | `No` |
| 8 | Dry run: validate without uninstalling | `Yes`, `No` | `No` |
| 9 | Protect latest installed version per Adobe product family | `Yes`, `No` | `Yes` |

**Recommended configuration:** Parameter 7 = `No`, parameter 8 = `Yes` for initial testing, and parameter 9 = `Yes`. With parameter 8 set to `No`, the script performs real uninstalls.

The release-year threshold is separate from the newest-installed safeguard. A product can be excluded by either rule. If a reliable release year is unavailable while year protection is enabled, the product remains ineligible. `CConly` requires a recognizable release year; `All` permits the broader catalog to be evaluated, but never bypasses identity or protection validation.

Existing Jamf parameter screenshot:

![Jamf parameters](./RemoveAdobe_parameters.png)

### Terminal examples

The first three empty arguments correspond to Jamf's reserved parameters 1 through 3 when testing locally.

**Interactive dry run:**

```zsh
sudo ./RemoveAdobeAlt.sh "" "" "" "2027" "Prompt" "All" "No" "Yes" "Yes"
```

**Silent dry run:**

```zsh
sudo ./RemoveAdobeAlt.sh "" "" "" "2027" "Silent" "All" "No" "Yes" "Yes"
```

**Silent live removal:**

```zsh
sudo ./RemoveAdobeAlt.sh "" "" "" "2027" "Silent" "All" "No" "No" "Yes"
```

Adjust the year to your organization's release policy. Replace `RemoveAdobe.sh` with your deployed script filename as appropriate.

## Requirements and Adobe uninstallers

- macOS with zsh, `jq`, and AdobeUninstaller available. The script checks for required dependencies and can invoke configured Jamf policies for missing support components.
- `AdobeUninstaller` executable at `/usr/local/bin/AdobeUninstaller`.
- SwiftDialog for Prompt mode; Silent mode does not display dialogs.
- Root execution for uninstall and lock management.
- Configured support assets (such as banner and icons) for the branded dialog experience.

The original package also used the `Adobe_CC_and_below` support files for legacy cleanup. **Version 3.0 no longer automatically removes CS applications, Flash plugins, old Reader, or Acrobat installations through those legacy deletion routines.** Any separate legacy cleanup should be handled independently.

**Adobe inventory example**

![AdobeUninstaller inventory](./RemoveAdobe_Terminal_Base_codes.png)

**Earlier Finder testing**

![Finder tests](./RemoveAdobe_FinderTests.png)

## Safety and operational behavior

- **Exact identity:** Uninstall requests use the validated SAP code and BaseVersion from AdobeUninstaller.
- **Fail-closed matching:** An ambiguous or unmatched product is excluded rather than guessed.
- **Latest-installed protection:** When enabled, protection considers the highest BaseVersion within each SAP code, highest installed version within each recognized product family, and latest resolved release year within each family. Administrators should validate version ordering for unfamiliar products.
- **Inventory verification:** Successful exit status alone is insufficient. The target must disappear from the refreshed inventory while unrelated inventory records remain unchanged.
- **Critical failures:** The remaining queue stops when inventory refresh, catalog construction, or post-removal verification fails critically. The script reports a nonzero exit status and leaves unattempted products pending.
- **Single-instance lock:** Prevents overlapping runs; stale locks require careful manual inspection.
- **Secure temporary files:** Uses restrictive permissions and removes temporary files on normal completion and cancellation.
- **Dry-run mode:** Exercises discovery, selection, protection, and product validation without uninstalling.

Inventory verification confirms Adobe's product registration changes, **not every filesystem or shared-component change**. Some Adobe products use unusual bundle layouts or version conventions and may remain unresolved.

## Release notes

Version History

### Version 3.1.0 | December 3, 2026

- Added running Adobe application detection using installation-specific executable paths.
- Added safeguards to prevent uninstalling actively running Adobe applications.
- Added version-aware process detection to distinguish multiple installed releases.
- Added running-state validation before AdobeUninstaller execution.
- Added conservative failure handling when running-state detection is inconclusive.
- Added support for reporting skipped applications separately from uninstall failures.
- Improved logging for running-application detection and skipped removals.
- Preserved latest-installed-version protection and existing inventory validation safeguards.
- Improved safety for silent and unattended Adobe application removal.

### Version 3.0 | December 3, 2026

**Major update: inventory-driven Adobe application discovery and safer removal**

Version 3.0 redesigns product discovery, eligibility evaluation, and removal around AdobeUninstaller's installed-product inventory. It reduces dependence on hardcoded mappings while retaining fail-closed safeguards for ambiguous or unsupported installations.

#### Dynamic product discovery

- Replaced static application, SAP-code, and release mappings with a validated JSON catalog derived from `AdobeUninstaller --list`.
- Associates inventory records with installed bundles using product names, SAP codes, BaseVersions, installed versions, and bundle metadata.
- Improved resolution of directories containing multiple `.app` bundles, including After Effects and its separate Render Engine.
- Keeps products with unresolved or ambiguous identities visible but ineligible rather than guessing an uninstall target.

#### Version protection and administrator controls

- Added latest-installed-version protection (Jamf parameter **9**, default **Yes**) alongside the existing configured-year restriction.
- Protection considers the highest BaseVersion for a SAP code, highest installed version for a recognized application family, and latest resolved release year for that family.
- Preserved independent configured-year protection (parameter **7**); either protection can exclude a product.
- Added dry-run validation (parameter **8**) to review eligibility and exact uninstall targets without executing removal.

#### Unified removal and verification

- Unified Prompt and Silent modes around the same eligibility checks and processing engine.
- Refreshes AdobeUninstaller inventory, rebuilds the catalog, and rechecks exact SAP-code/BaseVersion identity and eligibility before processing each selected product.
- For live removal, compares before-and-after inventories; a successful uninstaller exit alone does not prove removal.
- Detects unexpected inventory changes and treats unverifiable outcomes as critical failures.

#### Reliability and SwiftDialog

- Stops the remaining queue when a critical inventory refresh, catalog construction, or removal-verification failure makes continued processing unsafe.
- Propagates a nonzero exit status for critical failures; applications not attempted after an abort remain **Pending** rather than **Failed**.
- Updated JSON-safe selection, confirmation, and progress displays with Adobe icons, product identifiers, and per-application statuses.
- Added explicit dry-run messaging and improved separation of user cancellation from operational failures.
- Added single-instance execution locking, secure temporary files, cleanup, and clearer diagnostic logging.
- Removed obsolete legacy removal paths and duplicated product-specific processing logic.

#### Validation performed

- Discovered **18** Adobe inventory records and classified **9** as eligible under the tested configuration (2027 threshold, current-year removal disabled, latest-version protection enabled).
- Successfully dry-run validated After Effects 2025, InDesign 2025, and Photoshop 2025, with refreshed inventory and catalog evaluation before each product (**3 passed, 0 failed**).
- Verified controlled catalog-construction failure handling: the first application failed critically, the remaining two were not attempted, the execution lock was released, and the script exited with status **2**.
- Verified the SwiftDialog selection, confirmation, progress display, and selection-dialog cancellation behavior in the reported tests.

**Testing scope:** These results demonstrate the dry-run and controlled-failure paths. They do not establish successful live uninstallation of every dynamically discovered Adobe product. Live-removal results from earlier development should be evaluated separately.

**Before publishing:** Confirm the confirmation-dialog cancellation fix is present and tested, and ensure test-only failure hooks are absent from the production script.

## Version history

| **Version**|**Notes**|
|:--------:|-----|
| 1.0 | Initial
| 1.1 | Changed buttons to "Next" and "Remove" on the appropriate screens
| 1.2 | Change find command to exclude Adobe Experience Manager and Adobe Acrobat DC
| 1.3 | Add option for "silent" remove (no prompt) and which apps than can be removed 3D & CC or CC only
| 1.4 | Move some functions calls to the top to make sure they get execute for both types of removal
| 1.5 | Remove the MAC_HADWARE_CLASS item as it was misspelled and not used anymore...
| 1.6 | Modified section headers for better organization
| 1.7 | Fix line #468 to force check lowercase parameter
| 1.8 | Added option to allow deletion of current year / fixed Bridge 2025 version #
| 1.9 | Code cleanup
||       Added feature to read in defaults file
||       removed unnecessary variables.
||       Fixed typos
| 1.10 | Changed JAMF 'policy -trigger' to 'JAMF policy -event'
||       Optimized "Common" section for better performance
| 2.0 | Updated SD Version requirements to 3.1.0
||       Added ability to set subtitle, color, and padding from defaults file
| 3.0 | Dynamic AdobeUninstaller JSON catalog; multi-bundle resolution; SAP-code, family-version, and release-year safeguards; dry-run mode; unified Prompt/Silent processing; before/after inventory verification; critical queue abort and nonzero exit propagation; JSON-safe SwiftDialog progress; secure temporary files and single-instance locking. |
| 3.1 | Added running-application detection to prevent removal of Adobe applications that are actively in use.
||       Added installation-specific process detection to distinguish between multiple installed versions of the same Adobe product.
||      Added automatic skipping of running applications without terminating their processes or interrupting the removal queue.
||      Added separate return codes for successful, failed, skipped, and critical removal operations.
||      Enhanced removal tracking with separate successful, skipped, and failed application counters.
||      Updated SwiftDialog progress reporting to display skipped applications with a yellow warning indicator.
||      Improved completion summaries to report verified removals, skipped applications, and failures independently.
||      Preserved latest-installed-version protection and refreshed inventory validation before each removal.
||      Improved logging for running-application detection, skipped removals, and final workflow results.
||      Verified dry-run and live removal workflows, including post-removal inventory comparison and cleanup.
