# Architecture

![Architecture](../assets/architecture.svg)

## Components

### Admin Session.app

Runs in the logged-in user's GUI session.

Responsibilities:

- validation and remediation
- user consent
- ScreenCaptureKit recording
- session-folder creation
- segment finalization
- initial OneDrive copy

### Root watchdog

Runs as a LaunchDaemon.

Responsibilities:

- revoke administrator access after 15 minutes
- force-stop the application after 30 minutes
- revoke again as a safety check
- remain effective if the app is force-quit

### Protected queue

Stored under:

```text
/Library/Application Support/AdminSession/UploadQueue
```

The queue retains finalized recording segments until the configured retention conditions are met.

### Upload LaunchAgent

Runs as the logged-in user so it can access:

```text
~/Library/CloudStorage
```

Responsibilities:

- locate the synced upload folder
- retry missing destination copies
- keep OneDrive delivery independent from the root watchdog
- update copy-status telemetry

### OneDrive and SharePoint

The user signs in with the existing M365 account. OneDrive synchronizes the hidden local upload location to SharePoint.
