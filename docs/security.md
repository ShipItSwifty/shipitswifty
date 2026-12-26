# ShipItSwifty — Security Model

> **DocC mirror:** Security guidance is folded into the `CodeSigningAndVault` article in the `ShipItKit` DocC archive.

## Secrets management

| Secret | Storage |
|---|---|
| **ASC Private Key (`.p8`)** | Env var `ASC_PRIVATE_KEY` in CI; local file path outside version control for dev machines |
| **Vault Passphrase** | Env var `VAULT_PASSWORD` — encrypts/decrypts the cert repo |
| **Slack Webhook URL** | Env var |
| **Keychain Password** | Auto-generated per CI run, stored in memory only |

## Principles

- **Never log secrets** — actions keep credentials out of their own log lines. Error output, both human and JSON, masks URL credentials, webhook URLs, private keys, bearer tokens and `name=value` pairs with a sensitive name, and a failed tool is reported by name and exit status without its command line. Output that a tool prints itself is not filtered.
- **Evidence arguments are redacted** — `command.json` in test evidence stores recorded command arguments with secret values replaced by `[REDACTED]`; the command itself runs unchanged. Logs (`stdout.log`, `stderr.log`), device logs, screenshots and result bundle attachments are stored as produced and can contain sensitive content, so treat evidence artifacts as sensitive.
- **Temporary keychains** — CI runs create and destroy ephemeral keychains scoped to the process
- **Minimal token scope** — JWT `scope` claim limits API surface per operation
- **Short token lifetime** — default 15-minute JWT lifetime with auto-refresh
- **Encrypted at rest** — cert vault storage uses AES-256-GCM with a key derived from the team passphrase via scrypt (N=2^17, r=8, p=1) and a random per-file salt
- **No telemetry** — ShipItSwifty collects zero usage data

## Threat mitigations

| Threat | Mitigation |
|---|---|
| `.p8` key leakage | CI secrets vault; local `.p8` paths outside version control; never commit key material |
| JWT theft | 15-min expiry; scoped tokens; HTTPS-only |
| Cert repo exposure | AES-256-GCM encryption; scrypt key derivation with per-file salt resists offline brute force of the passphrase |
| `.p8` exposure to other local users | Staged altool key written with `0600` permissions inside a `0700` directory |
| `.p8` left on disk after an upload | Each upload stages its own temporary copy and deletes it when `altool` exits. A process killed during `altool` leaves it until a later upload by the same user, with the same `TMPDIR` and at least a minute on. ShipIt 0.8.0 and earlier staged it at `~/.appstoreconnect/private_keys/`: after an interrupted upload there, delete `AuthKey_<KEY_ID>.p8` unless you put it there yourself |
| CI log exposure | Workflow JSON previews redact option values. Treat external logs and evidence as sensitive. |

## Code signing storage (encrypted vault)

Certificates and provisioning profiles are stored encrypted in a shared Git repository. The AES-256 encryption key is derived from the `VAULT_PASSWORD` passphrase with scrypt and a random per-file salt stored in the file header. Only teammates who know the passphrase can decrypt assets.

`shipit sign sync --ci` creates a temporary keychain for the CI process lifetime and removes it on `shipit sign cleanup`. Without `--ci`, certificates are imported into the login keychain and the key partition list is not set, so macOS may prompt before `codesign` can use the key.

`shipit sign import` is not implemented and fails without changing anything.

## Local run records

The CLI records step names, status and duration under `build/workflow-artifacts/<UUID>`. Run summaries omit action payloads. Protect the directory and restrict CI artifact access. Declared files, test reports and tool output can still contain sensitive data. Treat run records as local diagnostics. Only resume from a trusted checkout after reviewing changes to ignored files, credentials and external tools. Git revision and workflow matching cannot detect all environment changes.
