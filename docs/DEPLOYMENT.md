# Jamf Deployment

## Prerequisites

- macOS 13 or later
- Jamf Pro Cloud
- OneDrive installed
- user signed into OneDrive with the company account
- shared SharePoint library synced or added as a OneDrive shortcut
- Xcode Command Line Tools or Xcode for endpoint compilation
- standard user account for testing

## SharePoint preparation

Create a library or folder for recordings and add:

```text
.AdminSessionUpload
```

Users require write access.

## Configuration profile

Deploy settings for:

```text
com.company.adminsession
```

Recommended values:

```xml
<key>AdminDurationSeconds</key><integer>900</integer>
<key>MaximumSessionSeconds</key><integer>1800</integer>
<key>SegmentDurationSeconds</key><integer>60</integer>
<key>FramesPerSecond</key><integer>10</integer>
<key>OneDriveUploadFolderName</key><string>.AdminSessionUpload</string>
<key>MinimumFreeSpaceGB</key><integer>2</integer>
<key>MaximumQueueSizeMB</key><integer>4096</integer>
<key>LocalRetentionHours</key><integer>72</integer>
```

## Jamf policies

### Install Admin Session

- trigger: enrollment complete, recurring check-in or custom trigger
- frequency: once per computer
- script: `jamf/scripts/install-admin-session.sh`

### Temporary Administrator Access

- trigger: Self Service
- frequency: ongoing
- script: `jamf/scripts/self-service-launch.sh`

### Uninstall Admin Session

- trigger: IT-only custom trigger
- script: `jamf/scripts/uninstall-admin-session.sh`

## PPPC

Use the final signed application code requirement. The template in this repository is not a substitute for a production requirement.

## Pilot test

Test:

1. OneDrive stopped
2. OneDrive signed out
3. shared folder missing
4. shared folder read-only
5. external display attached
6. Screen Recording denied
7. insufficient disk space
8. app force-quit
9. network disconnected
10. 15-minute revocation
11. 30-minute hard stop
