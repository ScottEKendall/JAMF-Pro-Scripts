# JAMFDDMManager

**JAMFDDMManager 1.0** brings together the device-level Declarative Device Management (DDM) troubleshooting capabilities of **JAMFGetDDMInfo v1.2** and the fleet-wide monitoring capabilities of **JAMFBlueprintDeployments** in one SwiftDialog-powered macOS administration utility.

Use it to inspect individual Macs, scan Blueprint assignments and Jamf Pro Smart/Static Groups, request DDM synchronization, and monitor deployed Blueprint health with CSV exports, filters, and historical comparisons.

> **Release lineage:** JAMFDDMManager 1.0 is the first release of the unified utility. The GetDDMInfo version history below is retained as the legacy project's history.

## What's new in JAMFDDMManager 1.0

- **Unified menu:** DDM troubleshooting and Blueprint deployment monitoring in one application.
- **Live Blueprint Deployment Dashboard:** Successful, failed, pending, and unavailable deployment statistics, with failure-first health indicators and progress updates.
- **Parallel Platform API reporting:** Concurrent Blueprint report retrieval with HTTP 429 backoff/retries and partial-report warnings.
- **Dashboard filtering and search:** Filter by failures, pending deployments, or fully deployed status; search by Blueprint name without retrieving the reports again.
- **CSV export:** Export the complete deployment report to the logged-in administrator's Desktop, then return to the existing dashboard.
- **Historical snapshots:** Automatically save complete deployment reports, compare two snapshots by local date/time, and identify improving, declining, unchanged, added, and removed Blueprints.
- **History retention:** Keep the newest 30 snapshots per Platform environment using each snapshot's internal UTC timestamp; tested with dry-run and controlled deletion.
- **Separate API authentication:** Jamf Pro authentication for device-level DDM operations; Jamf Platform authentication for deployment monitoring and Blueprint discovery.
- **Safer administration:** Atomic manual cross-reference file replacement, clearer error propagation, private temporary resources, and cleanup handling.
- **Updated Help and navigation:** Application-specific guidance, dedicated filter/search options, and direct access to history from the Options window.

## What's new in JAMFDDMManager 1.1

Enhancements
- Added Blueprint discovery totals to deployment progress reporting.
- Improved live progress messages showing processed versus total deployed Blueprints.
- Added individual Blueprint names to historical comparison results when Blueprints are added or removed.
- Improved historical comparison status descriptions and indicators.
- Refined deployment dashboard progress and completion messaging.

Fixes

- Fixed historical comparisons not displaying newly added or removed Blueprints in the results list, despite including them in summary counts.


## Blueprint Deployment Dashboard

Select **Blueprint Deployment Dashboard** from the main menu to retrieve deployment health for deployed Blueprints. The dashboard shows succeeded, failed, pending, and unavailable report counts. Use **Options** to search by name or filter by deployment health; select **View History** within Options to compare snapshots. **Export CSV** writes all retrieved results, even when the on-screen list is filtered, and returns to the dashboard without another API retrieval.

Snapshots are saved only when all deployed Blueprint reports are retrieved successfully. Historical files are stored in:

```text
<SupportFiles>/BlueprintDeployments/History/<Platform Environment UUID>/
```

The default retention limit is **30 snapshots per environment**. Partial reports remain viewable and exportable, but are not saved as authoritative historical snapshots.

**Current limitation:** The dashboard requires the complete Blueprint inventory in a single Platform API response and stops rather than silently reporting a partial inventory. The separate automatic cross-reference refresh supports paginated inventory retrieval.

## Main menu actions

![](./JAMFDDMManager-Welcome.png)

| Action | Purpose |
| --- | --- |
| Blueprint Deployment Dashboard | Monitor fleet-wide deployment health, export CSV, filter, search, and compare history. |
| Scan Blueprint ID | Scan managed computers for a selected Blueprint and its DDM states. |
| View Single System | Inspect one Mac's DDM, Blueprint, and software-update status; optionally export TXT. |
| Scan Smart/Static Group | Review DDM status across a Jamf Pro computer group, with filters and CSV output. |
| Force Sync Single System | Request a DDM sync for a selected managed Mac. |
| Manage Cross Reference File | Review and edit local Blueprint UUID-to-name mappings. |

## About Declarative Device Management

Apple DDM (Declarative Device Management) is a modern, proactive approach for organizations to manage Apple devices, allowing them to autonomously enforce configurations, updates, and security policies by having devices manage themselves based on server-provided "declarations," improving efficiency, responsiveness, and reliability over traditional methods. It shifts from "server-pull" (traditional MDM) to "device-push" logic, where devices independently check their desired state, apply settings, and report back status, making management faster and more scalable. 

When you set your Blueprint settings...get your scoping down...and then deploy, and you get this:

![](./JAMFDDMManager-JAMF.png)

JAMFs reporting of Blueprint information is lacking on detailed information about deployments & failures.  This script is designed to extract all DDM information from any given machine and display active & failed blueprints as well as pending software update information.  You can view information by Blueprints, Individual System(s) or by groups.  The script takes advantage of macOS multitasking, and is optimized for large environments.  Approximately 1000 systems can be scanned in under 2 minutes.

JAMFDDMManager addresses those needs by providing:

* Individual device DDM inspection
* Blueprint deployment analysis
* Smart Group and Static Group reporting
* Force DDM Sync operations
* Software Update failure analysis
* Blueprint cross-reference support, automatic Platform API refresh, and name-based Blueprint selection
* CSV export capabilities
* Friendly graphical interface using SwiftDialog

## Features ##
#### Device-Level DDM Analysis ####

*Information displayed includes:*

* Device Model
* Current Operating System
* OS Build Number
* Battery Health
* Security Certificates
* DDM Supported Payloads
* DDM Supported Versions
* Active Blueprints
* Failed Blueprints
* Invalid Blueprints
* Inactive Blueprints
* Software Update Status
* Software Update Failures


## Legacy GetDDMInfo v1.2 improvements
- Jamf Platform API Integration: Added support for automatically retrieving Blueprint IDs and names using the Jamf Platform API.
- Automatic Blueprint Cross-Reference Updates: Automatically generates and refreshes DDMCrossRef.csv at startup when valid Platform API credentials are available.
- Blueprint Selection Dropdown: Administrators can now select Blueprints by name instead of manually entering Blueprint URLs or UUIDs.
- Optional Platform API Support: Administrators without Platform API credentials can continue using existing cross-reference files or manually enter Blueprint information.
- Improved Cross-Reference Management: Renamed Populate Cross Reference File to Manage Cross Reference File, allowing administrators to review and edit Blueprint mappings.
- Improved API Reliability: Added paginated Blueprint retrieval, response validation, and safeguards against incomplete API results.
- Safer File Updates: Automatic cross-reference refreshes use atomic file replacement, preserving existing mappings if retrieval fails.
- Interface Enhancements: Updated SwiftDialog workflows with Blueprint selection, manual-entry fallback, and improved instructions.

### Blueprint Scanning ###

Scan all managed devices for a specific Blueprint deployment.

![](./JAMFDDMManager-Blueprints.png)

Blueprint scans can identify:
| **Status**|**Description**|
|:--------:|-----|
|Active	| Blueprint is successfully deployed
|Inactive | Blueprint exists but is not actively applied
|Failed | Blueprint deployment reported a failure
|Invalid | Blueprint configuration is invalid
|Mixed | Blueprint appears in multiple deployment states
|Not Found | Blueprint does not exist on the device

![](./JAMFDDMManager-BPResults.png)

## Blueprint scans support: ##

* Full inventory scans
* CSV export
* Display filtering
* Friendly Blueprint names
* Progress tracking

## Blueprint Snapshot Comparison

The **Blueprint Snapshot Comparison** feature makes it easier to see how deployments change over time, rather than relying on a single point-in-time health report. JAMFDDMManager saves a historical snapshot after a **complete, successful** Blueprint deployment report and lets administrators compare two saved snapshots to identify changes in deployment health.

### How it works

1. Open **Blueprint Deployment Dashboard** and allow the deployment reports to finish.
2. Select **Options**, then **View History**.
3. Choose an earlier snapshot and a later snapshot from the available history.
4. Review the comparison summary and the per-Blueprint changes. Snapshot timestamps are presented in local time to make it easier to understand when each report was captured.
5. Close the comparison to return to the deployment dashboard. The existing deployment results are reused, so no additional API retrieval is needed.

### Understanding the comparison

The comparison highlights changes in successful deployment counts and organizes Blueprints into useful categories:

- **Improving:** The number of successful deployments increased between snapshots.
- **Declining:** The number of successful deployments decreased.
- **Unchanged:** No change in successful deployment count was detected.
- **Added:** A Blueprint appears in the newer snapshot but not the older one.
- **Removed:** A Blueprint appears in the older snapshot but not the newer one.
- **Data warnings:** The comparison identifies data that cannot be reliably compared.

![](./JAMFDDMManager-BPCompare.png)

For example, if a Blueprint reports **120 successful deployments** in an earlier snapshot and **165** in a later one, the comparison shows **+45 successful deployments**. This helps administrators see deployment progress, spot regressions, and identify Blueprints that may warrant closer investigation.

> **Important:** A change in successful deployment counts is not necessarily a device-by-device transition. Scope changes, newly enrolled devices, or changes to Blueprint assignments can also affect totals. Use the device-level DDM tools when investigating specific computers.

### Automatic snapshots and retention

- Snapshots are saved automatically only when **all deployed Blueprint reports are retrieved successfully**. If an API request fails after retries, the partial report can still be viewed or exported, but it is not added to history.
- Snapshots are stored as JSON under `BlueprintDeployments/History/<Platform Environment UUID>/` in the application's support directory, keeping environments separate.
- The application retains the **30 newest snapshots per environment**, ordered by the UTC timestamp stored inside each snapshot rather than filesystem modification time.
- Historical comparisons use previously saved data. Administrators can review changes without rerunning earlier deployment queries.

This feature is particularly useful for monitoring rollout progress after a Blueprint change, checking whether failures are improving, and reviewing deployment health across multiple reporting sessions.


### Smart Group & Static Group Reporting ###
Analyze DDM health across an entire groups (Smart or Static) of devices.

![](./JAMFDDMManager-Group.png)

Filter results by:

* Everything
* Failed Only
* Invalid Only
* Inactive Only
* Mixed Only
* No Errors Only


### Force DDM Sync ###

Request an immediate DDM synchronization for a specific device through the Jamf DDM API.

![](./JAMFDDMManager-Sync.png)
Useful when:

* Validating new deployments
* Troubleshooting Blueprint assignments
* Testing Software Update declarations
* Verifying DDM state reporting


### Blueprint Friendly Names and Selection (v1.2) ###

GetDDMInfo can associate Blueprint UUIDs with human-readable names using `~/Documents/DDMCrossRef.csv`. With **optional Jamf Platform API credentials**, the app automatically retrieves Blueprint IDs and names at startup, validates the complete paginated inventory, and safely refreshes the cross-reference file. If retrieval fails, the existing file is retained.

When a valid cross-reference file is present, **View DDM info from Blueprints** offers a name-based dropdown, plus **Manual Blueprint URL/ID** for a Blueprint not listed. Without a cross-reference file, the original manual URL/UUID entry remains available. Administrators can review and edit mappings through **Manage Cross Reference File**.

The cross-reference format is one `UUID,Blueprint Name` pair per line (without a header):

```text
8bb536f0-140a-44e5-8e88-fe88523e9742,macOS Sequoia Update
28fc7d80-ff53-4aed-8541-e2458b5dbf5f,Security Baseline
```

![](./JAMFDDMManager-CrossRef.png)

Blueprint names also appear in reports and device views where a mapping exists. Automatic refresh replaces local mappings with current names from the Platform API; manually customized names may be overwritten at the next successful refresh.

### API Configuration: Jamf Pro and Jamf Platform API

**JAMFDDMManager uses two API services:**

- **Jamf Pro API (required for DDM operations):** Uses the selected Jamf Pro server (for example, `https://your-server.jamfcloud.com`) for device inventory, DDM status, and Force Sync. Existing credentials are supplied as script parameters **4** (client ID or account identifier) and **5** (secret/password), with optional server override in **6**. Keep your existing Jamf Pro API permissions and configuration.
- **Jamf Platform API (required for the Deployment Dashboard; optional for legacy DDM-only operations):** Uses `https://<region>.api.jamfcloud.com` to list Blueprints for the cross-reference and dropdown. It has a **separate OAuth client ID, client secret, and environment UUID**. The Platform API credential needs the **`blueprints:read`** permission. It does not replace the Jamf Pro API credentials.

#### Set up Platform API access

1. In your Jamf Platform API administration/configuration workflow, provision an OAuth client with the **`blueprints:read`** scope/permission for the intended environment. Record its **client ID** and **client secret**. Use an appropriately restricted read-only client; do not put secrets in a public repository.
2. Obtain the **environment UUID** for the same Jamf environment you intend to scan and determine its Platform API **region** (`us`, `eu`, or `apac`).
3. Supply the following **additional script parameters** when deploying/running `JAMFGetDDMInfo.sh`:

   | Parameter | Value | Example |
   | --- | --- | --- |
   | **7** | Platform API region (defaults to `us`) | `us` |
   | **8** | Platform environment UUID | `YOUR-ENVIRONMENT-UUID` |
   | **9** | Platform OAuth client ID | `YOUR-PLATFORM-CLIENT-ID` |
   | **10** | Platform OAuth client secret | `YOUR-PLATFORM-CLIENT-SECRET` |

   Alternatively, the script accepts environment variables `JAMF_REGION`, `JAMF_ENVIRONMENT_ID`, `JAMF_PLATFORM_CLIENT_ID`, and `JAMF_PLATFORM_CLIENT_SECRET`. These override parameters 7–10 respectively. For Jamf Pro policy deployment, configure parameters 7–10 in the policy/script configuration; keep the secret protected and restrict access to its configuration.

4. Launch JAMFDDMManager. With valid Platform credentials, startup logs should include `SUCCESS: Platform API authentication completed.` and `SUCCESS: Blueprint cross-reference automatically updated.` The file is written to the logged-in user's `~/Documents/DDMCrossRef.csv`.
5. Open **View DDM info from Blueprints** and select a friendly Blueprint name from the dropdown. **Manage Cross Reference File** allows review or manual edits.

![](./JAMFDDMManager-Parms.png)

**Without Platform API access:** Leave parameters 7–10 unset. Existing Jamf Pro DDM functions continue to work, but the Blueprint Deployment Dashboard will not be available. If a cross-reference file already exists, the Blueprint dropdown uses it; otherwise the admin can paste a Blueprint URL or UUID. Platform API errors do not prevent the normal DDM workflow.

**Multi-server note:** The current cross-reference path is shared across Jamf Pro server selections. Ensure that the Platform environment UUID matches the Jamf Pro server being scanned; do not reuse a file populated for a different environment without checking its mappings.

## Software Update Reporting ##

Retrieve DDM software update information including:

* Pending Updates
* Install Status
* Failure Reasons
* Failure Timestamps

This provides significantly more visibility than traditional MDM command reporting.

## CSV Export ##

Export analysis results for:

Blueprint Scans
Smart Groups
Static Groups

CSV output includes:
```
System
Management ID
Current OS
Last Update Time
Status
Blueprint Failed IDs
Blueprint Inactive IDs
Blueprint Mixed IDs
Inactive Reason
Blueprint Invalid IDs
Invalid Reason
Software Update Failures
Show more lines
```

## High Performance Design ##

Designed for large Jamf environments.

Features include:

* Parallel worker processing
* Background inventory retrieval
* Thread-safe CSV writing
* Thread-safe SwiftDialog updates
* Inventory pagination
* Low memory usage

This allows scanning thousands of devices significantly faster than traditional sequential processing.

## Robust Error Handling ##

JAMFDDMManager includes extensive validation and resiliency features:

### Jamf API Validation ###
* Authentication validation
* HTTP response validation
* JSON validation
* Privilege checking
* Connection testing

### Data Validation ###
* Blueprint UUID validation
* Null value protection
* Missing DDM handling
* Missing Management ID handling

### Runtime Protection ###
* Cleanup traps
* Temporary file management
* Worker failure detection
* Progress synchronization

Jamf Pro API required permissions include:
```
Read Computers
Read Computer Groups
Read Mobile Devices
Send Declarative Management Command
```

## Gemini results of what can be extracted from JAMF about DDM: ##

The information you can extract from the Jamf Pro server regarding DDM (Declarative Device Management) contents using the API is granular and device-centric. The API primarily provides status items, declaration identifiers, and raw configuration payloads rather than high-level blueprint definitions.
### Here are the specific types of information you can extract: ###
1. #### Declaration Status Items (Per Device) ####
This is the most common and detailed information available. By querying a specific device's status items (```GET /v1/declarative-device-management/{clientManagementId}/status-items```), you can extract:
* **Active/Inactive Status**: Whether a specific declaration is currently active (```active=true``` or ```active=false```) on the device.
* **Validity Status**: Whether the device successfully parsed the configuration (```valid=valid``` or ```valid=invalid```).
* **Server Tokens**: Hashes used internally by DDM to determine if a configuration has been updated on the server.
* **Error Codes/Reasons**: If a declaration is inactive or failed, the API provides the specific ```code``` (e.g., ```Error.MissingConfigurations```) and a human-readable ```description``` of why it failed to apply.
* **Identifiers** (UUIDs): The unique UUIDs that represent the specific declaration components.
2. #### Raw Declaration Payloads ####
Once you extract a specific declaration identifier (UUID) from the status items above, you can retrieve the actual configuration data using the dss-declarations endpoint (```GET /v1/dss-declarations/{id}```).
This allows you to extract the raw contents of the DDM configuration, which will be in a YAML or JSON format:
* **Configuration Profile Data**: The specific settings you defined (e.g., Wi-Fi SSID and password, passcode requirements).
* **Asset References**: Pointers to other assets stored on the server that the declaration uses.
* **Predicates (Activation Logic)**: The exact conditions the device is checking to determine if a configuration should be active.
3. #### Managed Software Update Plan Declarations ####
If you are using Managed Software Updates, you can list all declarations associated with a specific software update plan ID using ```GET /v1/managed-software-updates-plans/{id}/declarations```. From this, you can extract:
* **Target OS Versions**: The specific OS version the plan is targeting (e.g., ```15.7.2```).
* **Target Date/Time**: When the update is scheduled to run (```target-local-date-time```).

### Summary of What You Can't Easily Get ###

It's important to note that the Jamf API does not offer simple endpoints to:
* List all human-readable Blueprint names using the **Jamf Pro API alone**. The optional **Jamf Platform API** now provides this inventory for GetDDMInfo v1.2.
* Get a top-level aggregate "Status of Blueprint X" across all devices in one request.
* Manage or edit the blueprint definitions themselves via API calls (this is done in the GUI).


## Legacy GetDDMInfo version history

| **Version**|**Notes**|
|:--------:|-----|
| 0.1 | Initial Release |
| 0.2 | had to add "echo -E $1" before each of the jq commands to strip out non-ascii characters (it would cause jq to crash) - Thanks @RedShirt |
|| Script can now perform functions based on SmartGroups
| 0.3 | Put error trap in JAMF API calls to see if returns "INVALID_PRIVILEGE""
| 0.4 | Optimized some loop routines and put in more error trapping.  
|| Add feature to include DDM Software Failures in CSV report
|| Optimized JAMF functions for faster processing
| 0.5 | Added support for both smart & static groups (had to use the Classic API to do this)
||       Added Verbal description of Blueprint activation failures
||      Took advantage of some AI Tools to optimize the "common" section and optimize more JAMF functions
||      Removed the extra verbiage at the end of the Blueprint IDs
||      Added button to open the Blueprint links in your browser
| 0.6 | Add more safety net around the JQ command to make sure it won't error out.
||       More detailed reporting in CSV file
||       Reported if DDM is not enabled on a system.
| 0.7 | Background processing!  Major speed improvement (can process about 1000 records in less than 2 mins)
||      Progress during list items to show actual progress
| 0.8 | Preliminary support for blueprints
|| Several GUI enhancements, including verbage and typos
|| Ability to choose export location for Individual systems
|| Report on more DDM fields
| 0.9 | Got the scan for blueprints feature working (fully multitasking aware)
||       Added option to show success and/or failed on blueprint scan
||       Made minor GUI changes
||       Show dialog notification during long inventory retrievals
| 1.0RC1 | Added more DDM reporting details (current Model #, Current OS, Security Certificates)
||       More JQ error trapping
| 1.0RC2 | more JQ error trapping
||       Added Current OS to CSV reports
||       Moved JAMF Token process inside of main loop to make sure it gets renewed after each selection
||       Added BP Name (optional) so you can name your CSV file
||       Cleaned up the output TXT file for individual systems
| 1.0RC3 | Added more JAMF error trapping
||       Add option to Force Sync DDM commands
||       Converted the output of the DDM Supported Payloads into a more readable format
| 1.0RC4 | Fixed reporting for blueprint not found when scanning for blueprint IDs
||       Add invalid blueprint information to system display and CSV output file
||      Significant rework of logic to determine valid, invalid or unknown deployments
| 1.0RC5 | Fixed issue of failed blueprints not returning correct results when doing a blueprint scan
||       Added option for cross reference file so you can associate Blueprint IDs to Names and it will show the name results during scans
| 1.0RC6 | Added extensive logging and comments
||       Added centralized cleanup traps
||       Added thread-safe CSV writes
||       Added thread-safe SwiftDialog command writes
||       Added background worker failure tracking
||       Added reliable dialog process waiting
||       Added HTTP and JSON validation for DDM API calls
||       Added Force Sync support
||       Added Blueprint friendly-name cross-reference support
||       Added Failed, Invalid, Active, Inactive, Conditional, and Not Found result classifications
||       Added result-specific Blueprint filtering
||       Added display-only-matching behavior
||       Added consistent CSV and display classifications
||       Added CSV field escaping
||       Improved Jamf group dropdown construction
||       Corrected initial SwiftDialog list-item status values
||       Prevented empty progress commands during list updates
||       Improved handling of missing DDM data and management IDs
| 1.0 | Production release
||       Finalized Blueprint Active, Inactive, Mixed, Failed, Invalid, and Not Found classifications
||       Finalized Blueprint and group filtering
||       Finalized thread-safe CSV and SwiftDialog output
||       Finalized result counters, API validation, cleanup, and error handling
| 1.1 | Added support for mulitple JAMF servers
||       Finalized Blueprint and Smart/Static Group filtering and result counts
||       Improved DDM, Blueprint, and Software Update parsing and error handling
||       Added handling for missing Blueprint configuration data and DDM status
||       Added Parse Error reporting to distinguish parsing failures from valid empty results
||       Updated computer inventory retrieval to the Jamf Pro API v4 endpoint
||       Improved Jamf API authentication, token validation, renewal, and cleanup
||       Improved paginated inventory retrieval and parallel processing
||       Added thread-safe CSV and SwiftDialog command-file writes
||       Added background worker failure tracking and reliable progress reporting
||       Improved CSV escaping, filename sanitization, file ownership, and permissions
||       Improved individual DDM reporting for device, OS, Software Update, and Blueprint information
||       Improved Blueprint cross-reference, invalid, inactive, and Mixed status reporting
||       Improved SwiftDialog list, dropdown, progress, and result handling
||       Added safer temporary files, locking, cleanup, and startup validation
||       Improved logging and error handling throughout
| **1.2** | Added optional Jamf Platform API Blueprint inventory retrieval (`blueprints:read`) with separate credentials and environment configuration. |
| | Automatically refreshes the Blueprint cross-reference at startup when Platform API access is configured; validates pagination and preserves existing mappings on retrieval failure. |
| | Added name-based Blueprint dropdown with manual URL/UUID fallback; works with a previously saved cross-reference even without Platform API access. |
| | Renamed **Populate Cross Reference File** to **Manage Cross Reference File** and improved cross-reference review/editing. |
| | Added safer atomic replacement for automatic cross-reference updates and updated SwiftDialog instructions. |

## JAMFDDMManager version history

| Version | Changes |
| --- | --- |
| **1.0** | Initial unified release combining GetDDMInfo v1.2 device-level DDM administration with Blueprint deployment dashboard, CSV export, local filtering/search, automatic snapshots, history comparisons, API separation, and improved cleanup/file safety. |
| **1.1** | Enhanced Blueprint deployment progress reporting.
||       Added total deployed Blueprint counts to live progress updates.
||       Improved report completion status messaging.
||       Fixed historical comparisons to display newly added and
||       removed Blueprints alongside existing deployment changes.
||       Refined historical comparison status descriptions.
| **1.2** | Changed display of blueprints in Single System function to show Blueprint name (Blueprint ID)


## Operational notes

- The script requires **macOS**, **zsh**, **SwiftDialog**, **jq**, and access to the appropriate Jamf APIs. It is designed to run with administrator/root privileges in an interactive console session.
- Jamf Pro API credentials remain separate from Jamf Platform API credentials. Supply the Platform region, environment UUID, client ID, and client secret through parameters 7–10 or their documented environment variables.
- The application automatically refreshes `~/Documents/DDMCrossRef.csv` at startup when valid Platform API credentials are configured. **Manual name edits may be overwritten on the next successful startup refresh.** Opening the manual editor within the same session reads the local file.
- Protect API secrets in Jamf policy configuration or another approved credential mechanism; do not commit them or paste them into public command examples.
- Blueprint deployment reporting can complete with partial results if individual API requests exhaust retries; those results can be reviewed/exported, but historical snapshot creation is skipped.
- Before a production rollout, validate device lookup, group scans, Blueprint scans, and Force Sync against a controlled test device.
