# Validation Framework

![Validation](../assets/validation-flow.svg)

## Blocking checks

| Check | Failure behavior |
|---|---|
| Console user | Block |
| Existing admin account | Block |
| Managed profile | Block |
| OneDrive installed | Block or invoke Jamf install policy |
| OneDrive running | Auto-launch, then retry |
| Signed-in CloudStorage root | Guide user |
| Shared folder | Open SharePoint setup URL |
| Write/read/delete test | Contact IT |
| External display | Wait for disconnect |
| Screen Recording | Open Privacy settings |
| Free disk space | Open Storage settings |
| Watchdog | Contact IT |
| Queue limit | Block and retry delivery |
| Recording test | Contact IT |

## Runtime checks

During the session:

- external-display state
- recorder health
- session deadline
- segment finalization
- destination-copy result
- queue integrity

Any recorder failure or external-display attachment should immediately end privilege.
