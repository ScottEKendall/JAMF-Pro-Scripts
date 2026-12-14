# JAMF Blueprint Deployments

**A SwiftDialog-based utility for monitoring, reporting, and tracking Jamf Pro Blueprint deployments.**

## Overview

JAMF Blueprint Deployments provides Jamf Pro administrators with a convenient way to monitor Blueprint deployment status and track deployment progress over time.

As Apple continues its transition toward Declarative Device Management (DDM), Jamf Pro Blueprints are becoming an increasingly important part of managing macOS and other Apple devices. Understanding which Blueprints have deployed successfully, which are still pending, and which have encountered failures is essential for maintaining a healthy managed environment.

Using the Jamf Platform API and SwiftDialog, this utility retrieves deployment statistics and presents them in an interactive dashboard. Administrators can quickly identify deployment failures, search and filter Blueprints, export reports, and compare historical deployment snapshots to determine whether deployments are progressing.

For example, an administrator deploying a new configuration across hundreds of devices can run the utility in the morning, then return several hours later to compare deployment results and identify configurations that are progressing, stalled, or reporting failures.

## Features

### Blueprint Deployment Monitoring
- Retrieves deployed Blueprints and deployment statistics using the Jamf Platform API.
- Displays successful, failed, pending, and total reported device counts.
- Provides live reporting as deployment statistics are retrieved.
- Uses concurrent API requests to improve performance.
- Includes progress indicators and detailed execution logging.

### Deployment Health Dashboard
- Provides an at-a-glance summary of Blueprint deployment health.
- Prioritizes Blueprints with deployment failures.
- Uses native SwiftDialog status indicators to distinguish failed, pending, and successful deployments.
- Displays readable deployment counts and failure information.
- Supports searching by Blueprint name and filtering by deployment health.

### Historical Deployment Tracking
- Automatically saves timestamped JSON snapshots of completed deployment reports.
- Preserves Blueprint identifiers for reliable historical comparisons.
- Allows administrators to select earlier and later snapshots for comparison.
- Identifies improving, declining, and unchanged deployment statistics.
- Highlights inconsistent deployment data that may require investigation.
- Displays historical reporting periods using local timestamps.

### Reporting and Export
- Exports deployment statistics to CSV for additional analysis or recordkeeping.
- Preserves original Blueprint names and deployment counts.
- Organizes exported results with deployment failures prioritized.
- Provides detailed logging of API requests, deployment statistics, and reporting operations.

### Reliability and Error Handling
- Uses OAuth authentication with the Jamf Platform API.
- Supports bounded retries when API requests are throttled.
- Validates API responses and deployment statistics.
- Prevents incomplete reports from being saved as valid historical snapshots.
- Stores historical snapshots in a protected local directory.
- Includes temporary-file cleanup and error reporting.

## Requirements and Platform API Configuration

This utility requires **Jamf Pro Platform API credentials** with permission to read Blueprints and their deployment reports. Create an appropriate API client in your Jamf environment and provide its **Environment ID**, **Client ID**, and **Client Secret**. Use the least privileges needed for reporting; do not embed real credentials in the script or commit them to GitHub.

Getting stated with Platform API can be found [here](https://developer.jamf.com/platform-api/reference/getting-started-with-platform-api)

### Jamf Pro script parameters

When deploying through a Jamf Pro policy, configure the script parameters as follows:

| Jamf parameter | Value | Example |
|---|---|---|
| **4** | Jamf Cloud region (`us`, `eu`, or `ap`); defaults to `us` | `us` |
| **5** | Platform API Environment ID | `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx` |
| **6** | Platform API Client ID | `yyyyyyyy-yyyy-yyyy-yyyy-yyyyyyyyyyyy` |
| **7** | Platform API Client Secret | `<your-client-secret>` |

Parameters 1–3 are reserved for Jamf's standard script context. Parameter 3 may be used by the script to identify the logged-in user.

**Example policy configuration:** Set Parameter 4 to `us`, Parameter 5 to your Environment ID, Parameter 6 to your Client ID, and Parameter 7 to your Client Secret. These are example positions, not real credentials.

### Local execution

The script also accepts environment variables (`JAMF_REGION`, `JAMF_ENVIRONMENT_ID`, `JAMF_CLIENT_ID`, and `JAMF_CLIENT_SECRET`), which take precedence over the corresponding positional parameters. For a local administrator-run test, supply them securely in the execution environment rather than placing a real secret in a command line or saved shell history:

```zsh
sudo /bin/zsh ./JAMFBlueprintDeployments.zsh
```

Run that command only after the required environment variables are available to the elevated process. Alternatively, the script can receive the same values through parameters 4–7 when run by Jamf Pro.

> **Security:** Treat the Client Secret as sensitive. Restrict access to policy configuration and logs, avoid exposing credentials in terminal traces or repositories, and rotate any secret that has been disclosed. Confirm the API client has the required Blueprint read permissions in your Jamf environment.

### Screenshots

Process screen

![](./JAMFBlueprintDeployments-Welcome.png)

Options screen

![](./JAMFBlueprintDeployments-Options.png)

Compare History

![](./JAMFBlueprintDeployments-History.png)

Comparison Results

![](./JAMFBlueprintDeployments-Results.png)


### Version History

| **Version**|**Notes**|
|:--------:|-----|
| 1.0 | Jamf Pro Blueprint deployment reporting via the Jamf Platform API.
|| Live SwiftDialog dashboard with deployment statistics and progress.
|| Concurrent API requests with HTTP 429 retry handling.
|| Deployment health summaries, status indicators, and failures-first sorting.
|| Blueprint name searching and deployment-health filtering.
|| CSV export of deployment statistics.
|| Timestamped JSON snapshots for historical reporting.
|| Historical comparisons with administrator-selected reporting periods.
|| Local-time timestamps, detailed logging, and error handling.
