# Admin Session — OneDrive Final Project

<p align="center">
  <img src="assets/architecture.svg" alt="Admin Session architecture" width="100%">
</p>

A Jamf-oriented macOS project for granting a standard user temporary administrator access while recording the built-in display, validating all required services at launch, and copying finalized recording segments into a OneDrive-synced SharePoint location.

> **Project status:** design-complete reference implementation. The endpoint-build model requires final macOS compilation, code-signing and pilot validation before production deployment.

## Why this project exists

Temporary administrator access is often necessary for support, engineering and infrastructure work. Traditional elevation tools usually grant privilege without confirming that the session can be audited or safely recovered after connectivity problems.

This project combines:

- mandatory launch validation
- guided user remediation
- explicit recording consent
- native-resolution screen recording at 10 FPS
- 15-minute administrator access
- 30-minute maximum session
- root-owned recovery queue
- OneDrive-based SharePoint delivery
- Jamf inventory reporting

## Core workflow

<p align="center">
  <img src="assets/validation-flow.svg" alt="Validation flow" width="100%">
</p>

Administrator access is granted only after every critical requirement passes.

```text
Jamf Self Service
        ↓
Mandatory validation
        ↓
Guided remediation
        ↓
Consent and recording readiness test
        ↓
Temporary administrator access
        ↓
60-second MP4 segments
        ↓
Protected local recovery queue
        ↓
Hidden OneDrive-synced SharePoint folder
```

## Session behavior

<p align="center">
  <img src="assets/session-timeline.svg" alt="Session timeline" width="100%">
</p>

| Setting | Default |
|---|---:|
| Admin duration | 15 minutes |
| Maximum session | 30 minutes |
| Segment duration | 60 seconds |
| Frame rate | 10 FPS |
| Resolution | Native display resolution |
| Audio | Disabled |
| Local retention | 72 hours |
| Minimum free space | 2 GB |

## SharePoint folder structure

```text
.AdminSessionUpload/
└── 20260713_214530_DG395_KY92YK9QQ3/
    ├── segment-001.mp4
    ├── segment-002.mp4
    ├── segment-003.mp4
    └── session-metadata.json
```

Folder naming format:

```text
YYYYMMDD_HHMMSS_LoggedInUser_ComputerSerialNumber
```

## Launch validation

Every application launch checks:

- logged-in console user
- standard-user eligibility
- managed configuration profile
- OneDrive installation
- OneDrive running state
- OneDrive CloudStorage availability
- synced SharePoint upload folder
- folder write/read/delete test
- external-display state
- Screen Recording permission
- free disk space
- queue-size health
- root watchdog status
- recording pipeline readiness

The application blocks temporary administrator access when any critical requirement fails.

## Guided remediation

| Failure | User action |
|---|---|
| OneDrive stopped | Launch OneDrive |
| OneDrive signed out | Open OneDrive and sign in |
| Shared folder missing | Open SharePoint setup URL |
| Sync paused | Resume sync from OneDrive |
| Screen Recording missing | Open Privacy & Security |
| External monitor connected | Disconnect monitor |
| Disk space low | Open Storage settings |
| Missing watchdog/profile | Contact IT |

## Repository structure

```text
Admin-Session-OneDrive-GitHub/
├── README.md
├── LICENSE
├── SECURITY.md
├── CONTRIBUTING.md
├── ROADMAP.md
├── assets/
├── docs/
├── wiki/
├── src/
├── jamf/
│   ├── scripts/
│   ├── profiles/
│   └── extension-attributes/
└── .github/
```

## Jamf deployment model

1. Create the dedicated SharePoint library/folder.
2. Have users sync or add the shared location to OneDrive.
3. Deploy the managed settings profile.
4. Deploy the PPPC profile.
5. Run the installer policy.
6. Add Extension Attributes.
7. Publish the Self Service policy.
8. Pilot before expanding scope.

Detailed instructions: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)

## Important limitations

### OneDrive completion

Copying a file into the local OneDrive folder confirms local placement, not authoritative SharePoint completion. The project therefore keeps protected recovery copies for a configured retention period and reports stale queues through Jamf.

### Code signing and PPPC

The endpoint-compilation approach is useful for proof-of-concept work, but stable production Screen Recording identity requires a centrally signed application with a fixed code requirement.

### Privacy

This solution must use visible consent, a clear recording indicator, restricted recording access and a defined retention policy. Review with Legal, Privacy, HR and Security before deployment.

## Future companion project

A separate Graph API version is planned. It will provide authoritative upload completion, resumable SharePoint uploads and remote item IDs. That work is intentionally kept separate from this OneDrive-based project.

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Deployment](docs/DEPLOYMENT.md)
- [Validation](docs/VALIDATION.md)
- [OneDrive setup](docs/ONEDRIVE-SETUP.md)
- [Troubleshooting](docs/TROUBLESHOOTING.md)
- [Security model](SECURITY.md)
- [Wiki home](wiki/Home.md)

## License

MIT. See [LICENSE](LICENSE).
