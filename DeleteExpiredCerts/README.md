### Delete Expired Certificates

`DeleteExpiredCerts.sh` scans the logged-in user's login keychain and the macOS System keychain for expired certificates. It can run interactively in **VERBOSE** mode or without user interaction in **SILENT** mode for MDM workflows.

> [!CAUTION]
> Certificate removal is destructive. An expired certificate is not automatically safe to delete. Expired certificate authorities, identities paired with private keys, Apple certificates, System Identity certificates, and other operational certificates may still be required for trust validation, historical signatures, encrypted content, authentication, or application workflows.

The script uses several safeguards before a certificate is eligible for removal:

- The certificate must be a valid X.509 certificate and must be expired.
- Certificates matching a protected subject or issuer pattern are skipped.
- Certificate authorities identified through the X.509 `Basic Constraints` extension as `CA:TRUE` are skipped.
- Certificates associated with a private key identity are skipped.
- A PEM backup is created before deletion.
- The backup SHA-1 fingerprint must match the certificate selected for deletion.
- Deletion targets the exact SHA-1 fingerprint in the exact keychain.
- The keychain is checked afterward to confirm that the certificate is gone.

A protected certificate may still be counted as expired, but it is not shown as eligible for removal and is not deleted.

### Silent / Verbose Mode

The script runs in **VERBOSE** mode by default. In Jamf Pro, use **Script Parameter 4** to select **SILENT** mode.

![Jamf Pro script parameters](./DeleteExpiredCerts-Parameters.png)

In VERBOSE mode, the user is shown the certificates that passed all safety checks and are eligible for removal.

![Verbose mode welcome screen](./DeleteExpiredCerts-Welcome.png)

Before using SILENT mode, test the script in VERBOSE mode or an audit-only workflow across representative Macs. Review the expired, protected, candidate, deleted, and failed counts in the log before enabling unattended deletion.

### Review Certificate Subjects and Issuers

Before modifying the protection arrays, inventory both the user and System keychains. The following commands are read-only. They export each public certificate to OpenSSL and display its subject, issuer, expiration date, and SHA-1 fingerprint. They do not export private keys or modify the keychain.

#### User login keychain

Run this command as the logged-in user:

```zsh
/usr/bin/security find-certificate -a -p "$HOME/Library/Keychains/login.keychain-db" |
/usr/bin/awk '
    /-----BEGIN CERTIFICATE-----/ { cert = "" }
    { cert = cert $0 ORS }
    /-----END CERTIFICATE-----/ {
        cmd = "/usr/bin/openssl x509 -noout -subject -issuer -enddate -fingerprint -sha1"
        printf "%s", cert | cmd
        close(cmd)
        print "---"
    }
'
```

Do not escape the tilde if you use the shorter path form:

```zsh
~/Library/Keychains/login.keychain-db
```

Writing `\~/Library/...` prevents the shell from expanding the tilde to the user's home directory. Using `$HOME`, as in the full command above, avoids that problem.

#### System keychain

```zsh
/usr/bin/security find-certificate -a -p /Library/Keychains/System.keychain |
/usr/bin/awk '
    /-----BEGIN CERTIFICATE-----/ { cert = "" }
    { cert = cert $0 ORS }
    /-----END CERTIFICATE-----/ {
        cmd = "/usr/bin/openssl x509 -noout -subject -issuer -enddate -fingerprint -sha1"
        printf "%s", cert | cmd
        close(cmd)
        print "---"
    }
'
```

Typical output resembles:

```text
subject= /CN=Example Device Certificate/O=Example Corporation
issuer= /CN=Example Issuing CA/O=Example Corporation
notAfter=Jul 13 23:39:01 2027 GMT
SHA1 Fingerprint=AA:BB:CC:DD:...
---
```

The `CN=` value is the certificate's **Common Name**. Do not select a protection pattern from the CN alone. Review the complete `subject=` and `issuer=` distinguished names and the certificate's purpose before changing the script.

### List Unique Issuers

Use these commands when you only need a sorted list of issuer distinguished names.

#### User login keychain issuers

```zsh
/usr/bin/security find-certificate -a -p "$HOME/Library/Keychains/login.keychain-db" |
/usr/bin/awk '
    /-----BEGIN CERTIFICATE-----/ { cert = "" }
    { cert = cert $0 ORS }
    /-----END CERTIFICATE-----/ {
        cmd = "/usr/bin/openssl x509 -noout -issuer"
        printf "%s", cert | cmd
        close(cmd)
    }
' |
/usr/bin/sort -u
```

#### System keychain issuers

```zsh
/usr/bin/security find-certificate -a -p /Library/Keychains/System.keychain |
/usr/bin/awk '
    /-----BEGIN CERTIFICATE-----/ { cert = "" }
    { cert = cert $0 ORS }
    /-----END CERTIFICATE-----/ {
        cmd = "/usr/bin/openssl x509 -noout -issuer"
        printf "%s", cert | cmd
        close(cmd)
    }
' |
/usr/bin/sort -u
```

### How to Protect Organization-Specific Certificates

The script contains two arrays:

```zsh
typeset -a PROTECTED_SUBJECT_PATTERNS=(
    "O=System Identity"
    "O=Apple Inc."
    "OU=Apple Certification Authority"
)

typeset -a PROTECTED_ISSUER_PATTERNS=(
    "O=Apple Inc."
    "OU=Apple Certification Authority"
)
```

A certificate is protected when its subject contains any entry in `PROTECTED_SUBJECT_PATTERNS` or its issuer contains any entry in `PROTECTED_ISSUER_PATTERNS`. Matching is case-insensitive.

Add organization-specific values only after reviewing the inventory output. For example:

```zsh
typeset -a PROTECTED_SUBJECT_PATTERNS=(
    "O=System Identity"
    "O=Apple Inc."
    "OU=Apple Certification Authority"
    "CN=Example Legacy Signing Certificate"
)

typeset -a PROTECTED_ISSUER_PATTERNS=(
    "O=Apple Inc."
    "OU=Apple Certification Authority"
    "CN=Example Corporate Issuing CA"
)
```

Use the exact formatting produced by OpenSSL on the Macs being managed. Depending on the installed OpenSSL version, a distinguished name may appear as:

```text
/CN=Example Corporate Issuing CA/O=Example Corporation
```

or:

```text
CN = Example Corporate Issuing CA, O = Example Corporation
```

A pattern such as `CN=Example Corporate Issuing CA` will not match output containing `CN = Example Corporate Issuing CA`. Validate the formatting used in your environment before deployment.

#### Choosing safe patterns

Use narrow, purpose-specific patterns:

```zsh
"CN=Example Corporate Issuing CA"
"OU=Managed Device Certificates"
"CN=JSS Built-In Signing Certificate"
```

Avoid broad patterns:

```zsh
"Apple"
"Root"
"Certificate"
"Corporate"
"Example Corporation"
```

Broad values can protect far more certificates than intended. While over-protection is safer than accidental deletion, it can also prevent the cleanup workflow from finding legitimate candidates.

The protected-pattern arrays are additional guardrails. They do not replace the script's automatic protections for CA certificates and identities.

### Recommended Validation Workflow

1. Run the inventory commands on representative Macs from each deployment group.
2. Identify certificates that must never be automatically removed.
3. Compare their complete `subject=`, `issuer=`, `notAfter=`, and SHA-1 output.
4. Add only stable, organization-specific subject or issuer patterns to the protection arrays.
5. Run the script in VERBOSE or audit-only mode.
6. Confirm that expected certificates are logged as protected and never appear as removal candidates.
7. Test with a disposable expired leaf certificate in a lab keychain before enabling deletion.
8. Enable SILENT mode only after reviewing fleet-wide logs and confirming that candidate certificates are safe to remove.

If a certificate's purpose is uncertain, protect it and consult the PKI, security, application, or identity team responsible for the issuing CA. Do not infer that a certificate is disposable solely because it is expired.

### Version History

| Version | Notes |
|---|---|
| 1.0 | Initial release. |
| 1.1 | Added support for expired certificates in the System keychain as well as the user login keychain. |
| 1.2 | Added additional logging. |
| 1.3 | Changed the Jamf command from `policy -trigger` to `policy -event`. |
| 2.0 | Updated the SwiftDialog requirement to version 3.1.0. Added support for configuring the subtitle, color, and padding from a defaults file. |
| 2.1 | Refactored certificate scanning and removal workflows
||       Added protected certificate, CA, and private-key identity safeguards
||      Added fail-closed certificate classification and keychain processing
||      Added verified certificate backups with SHA-1 fingerprint validation
||      Added exact certificate deletion and post-removal verification
||      Added detailed expired, protected, candidate, deleted, and failed certificate tracking
||      Improved SILENT / VERBOSE workflows, SwiftDialog messaging, and removal safeguards
||      Removed unused jq dependency
