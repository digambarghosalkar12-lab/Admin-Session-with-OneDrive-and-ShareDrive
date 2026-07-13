# OneDrive and SharePoint Setup

## One-time user setup

1. Sign into Company Portal.
2. Sign into OneDrive with the company M365 account.
3. Open the recording SharePoint library.
4. Select **Sync** or **Add shortcut to My files**.
5. Approve opening OneDrive.
6. Confirm the configured upload folder appears under:

```text
~/Library/CloudStorage
```

## Validation command

```bash
find "$HOME/Library/CloudStorage" \
  -maxdepth 6 \
  -type d \
  -name ".AdminSessionUpload"
```

The app requires exactly one matching writable folder.
