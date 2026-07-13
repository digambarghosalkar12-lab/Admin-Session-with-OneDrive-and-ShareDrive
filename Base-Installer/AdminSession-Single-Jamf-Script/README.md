# Admin Session — Single Jamf Installation Script

This version implements the requested “Option 2”: Jamf runs one shell script, and that script
writes the Swift source code, compiles the application locally, generates the icon, installs
the application and helper daemons, and creates the Self Service launcher and Extension
Attribute scripts.

## Hard requirement

Every managed Mac must have:

- macOS 13 or later
- Xcode Command Line Tools or Xcode
- `swiftc`
- a macOS SDK containing ScreenCaptureKit

The installer stops safely when those components are missing.

## Files

- `AdminSession-OneScript-Installer.sh` — the complete Jamf installation script
- `AdminSession-Managed-Settings.mobileconfig` — managed settings template

## Jamf installer parameters

- Parameter 4: reverse-DNS prefix, such as `com.example`
- Parameter 5: signing identity; use `-` for ad-hoc development signing
- Parameter 6: organization name

## Self Service

After installation, create a Self Service policy that runs:

```bash
"/Library/Application Support/AdminSession/bin/request-admin-session.sh"
```

The root Self Service launcher:

1. identifies the console user;
2. refuses users who are already administrators;
3. launches the Swift recorder in the user session;
4. waits until recording has actually started;
5. grants administrator membership;
6. creates a root-owned watchdog marker;
7. removes membership after 15 minutes;
8. force-terminates the overall session after 30 minutes.

## Signing warning

Ad-hoc signing is suitable only for development. Screen Recording privacy identity is tied to
the app's code identity. For production, compile/sign using a stable certificate and create the
PPPC payload from the final signed code requirement.

Installing a Developer ID private key across the fleet is not recommended. A central build and
signed artifact remains safer than endpoint compilation, even though this script supports the
requested endpoint-build model.

## Credential warning

The managed profile includes a Graph `ClientSecret` field for lab testing. Managed preferences
are not a secure vault. Production should use an upload broker or another short-lived
device-authentication design rather than placing a permanent Graph secret on every Mac.

## Swift compiler fix

Both embedded Swift executables use an `@main` entry point. The installer compiles them with
`-parse-as-library` to prevent Swift from treating the source file as a top-level script.
This fixes:

```text
'main' attribute cannot be used in a module that contains top-level code
```
