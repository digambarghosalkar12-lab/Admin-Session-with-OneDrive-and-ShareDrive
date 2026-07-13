# Troubleshooting

## OneDrive is not running

Open OneDrive and rerun validation.

## Shared folder is missing

Open the configured SharePoint setup URL and add the library to OneDrive.

## Sync is paused

Open the OneDrive menu and resume synchronization.

## Multiple upload folders found

Remove duplicate shortcuts or libraries. The app intentionally blocks ambiguous destinations.

## Screen Recording permission is missing

Open:

```text
System Settings → Privacy & Security → Screen Recording
```

Enable Admin Session and reopen it.

## Admin was not removed

Check:

```bash
launchctl print system/com.company.adminsession.watchdog
```

Review:

```text
/var/log/adminsession-watchdog.log
```

## Pending queue is growing

Confirm OneDrive is running and the shared folder is writable. Review the Jamf pending-recordings Extension Attribute.
