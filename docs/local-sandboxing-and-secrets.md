# Local Sandboxing, Secret Storage, and Cloud Parity

Assembly Line isolates local `factory-harness` runs and protects credentials **without requiring Docker Desktop or a background Linux VM**, while keeping the secret-delivery and egress-policy contract portable to Linux OpenShell hosts and cloud runners (Fly Machines).

## Security Model Overview

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Assembly Line (Elixir / Phoenix on host, 127.0.0.1)                        │
│                                                                            │
│  Tier-2 Credentials (~/.local/share/assembly-line/credentials & Keychain)  │
│    • Provider keys + CloudAuth session (Keychain / 0600 providers.json)    │
│    • LocalVault AES-256-GCM master key (vault.key) & workspace secrets     │
│    • Ed25519 verification signing keys (verification-keys/)                │
│         │                                                                  │
│         ├──▶ Inference Proxy (127.0.0.1:<app_port>/internal/inference/v1)  │
│         │      • Loopback-only, rejects browser Origin headers             │
│         │      • Validates per-run opaque lease token (fhl_...)            │
│         │      • Injects real provider API key on outbound requests only   │
│         │      • Enforces per-run model allowlist & live SSE streaming     │
│         │                                                                  │
│         ├──▶ Per-Run Egress Proxy (127.0.0.1:<egress_port>, separate port) │
│         │      • HTTP + HTTPS CONNECT domain/port allowlist (443, 80)      │
│         │      • Host DNS resolution + public-IP-only SSRF guard           │
│         │      • Surfaces blocked domains on run summary & thread notice   │
│         │                                                                  │
│         └──▶ GitPr (host `git push` / `gh pr create` — outside harness)    │
└──────────────────────────▲──────────────────────────────▲──────────────────┘
                           │ fhl_... lease token          │ HTTP_PROXY /
                           │ (no raw API keys)            │ HTTPS_PROXY
┌──────────────────────────┴──────────────────────────────┼──────────────────┐
│ factory-harness (Rust coordinator)                      │                  │
│  • Talks to Inference Proxy via FACTORY_OPENROUTER_URL  │                  │
│  • Owns <run_dir>/{events,control}.jsonl                │                  │
│  • Wraps EVERY tool (`bash`, `file-tool`, tests) via    │                  │
│    macOS Seatbelt (--sandbox-profile) or Linux bwrap    │                  │
│    (--sandbox-bwrap); strips keys & proxy URL from env  │                  │
│                            ┌────────────────────────────┴────────────────┐ │
│                            │ OS-jailed child (`bash`, `file-tool`)       │ │
│                            │  • Write ONLY: checkout, workbench, scratch,│ │
│                            │    sidecar tmp (TMPDIR), workspace cache    │ │
│                            │  • Read DENY: ~/.ssh, ~/.aws, ~/.pi,        │ │
│                            │    ~/.config/gh, Keychains, creds, siblings │ │
│                            │  • Network: single-port TCP pin to egress   │ │
│                            │    proxy (cannot even reach port 4000!)     │ │
│                            └─────────────────────────────────────────────┘ │
└────────────────────────────────────────────────────────────────────────────┘
```

## 1. Config-File-First Setup & Tier-2 Credential Storage

Assembly Line uses sensible defaults and a non-secret local config file rather than requiring custom environment variables:

- **Non-secret local config (`FactoryHarnessUi.LocalConfig`):** `~/.config/assembly-line/config.json` (`0700` dir, `0600` file, symlink-refused; respects standard `XDG_CONFIG_HOME`). Holds optional local overrides (`credentials_dir`, `default_sandbox_mode`, `harness_bin`) and explicitly refuses secret-looking keys.
- **Canonical Tier-2 `credentials_dir` precedence (`FactoryHarnessUi.RuntimeConfig.default_credentials_dir/1`):**
  1. `CREDENTIALS_DIRECTORY` (OS-standard Linux `systemd-creds` / `LoadCredentialEncrypted=`)
  2. `credentials_dir` in `~/.config/assembly-line/config.json`
  3. `$XDG_DATA_HOME/assembly-line/credentials` (when absolute)
  4. `~/.local/share/assembly-line/credentials` (default)
- **What lives in Tier-2 `<credentials_dir>` (`0700` physical non-symlink dir, `0600` atomic `:exclusive` files):**
  - `secret_key_base` — Phoenix endpoint signing secret (automatically migrated from legacy `<state_dir>/secret_key_base`)
  - `providers.json` — local file fallback for inference provider keys (Keychain service `com.pathguided.assembly-line` is default on macOS, with seamless read fallback from archived `com.pathguided.factory-harness-ui` and legacy `~/.config/factory-harness-ui/credentials.json`)
  - `vault.key` — 32-byte AES-256-GCM master wrapping key ring (`LocalVault`)
  - `disconnected-<account>` — disables fallback to the archived app for a removed provider without deleting its entry
  - `vault/workspace-<vault_id>.json` — AAD-bound encrypted workspace secret envelopes (`WorkspaceSecrets`)
  - `verification-keys/` — Ed25519 receipt signing keypair (`VerificationKeys`, automatically migrated from legacy `<state_dir>/verification-keys`)
- **Opaque in-memory wrapper:** `FactoryHarnessUi.Secret` hides values from `Inspect` (`#FactoryHarnessUi.Secret<>`) and refuses `Jason.Encoder` serialization.

## 2. Encrypted Workspace Secrets (`LocalVault` + `WorkspaceSecrets`)

Project/setup/test secrets (e.g., private registry `NPM_TOKEN` or test API keys) can be managed per workspace on `/workspaces/:workspace_id/environment` without storing plaintext in SQLite or repository `.env` files:

- **Authenticated encryption (`LocalVault`):** AES-256-GCM with 12-byte random IV, 16-byte tag, versioned envelope framing, key-ring rotation support (`key_id`), and canonical length-prefixed domain-separated AAD (`%{domain: "workspace_secret", workspace_id: ..., name: ...}`) matching `RestoryBackend.CredentialVault`.
- **Strict variable hygiene:** Only uppercase identifiers (`^[A-Z][A-Z0-9_]{1,63}$`) are accepted; runtime-critical and OS names (`PATH`, `HOME`, `LD_*`, `DYLD_*`, `GIT_*`, `HTTP_PROXY`, `OPENROUTER_API_KEY`, `FACTORY_*`, etc.) are rejected.
- **Scoped delivery:** Secrets default to `host_only` (never passed into runs). Secrets explicitly marked `run_env` are injected into `RunServer` (forwarded via `--allow-env <NAME>` when supported by `factory-harness` so secret-named test tokens reach build/test tools without relaxing ambient host stripping) and automatically compiled into the output redaction pattern so any accidental echo in stdout, stderr, or events is scrubbed to `[REDACTED]`.

## 3. Per-Run Inference Proxy (Zero Raw API Keys in Harness)

When Assembly Line's HTTP endpoint is serving (all dev and `./bin/factory-ui` runs):

1. `RunServer` mints an opaque per-run lease token (`fhl_<32 random bytes>`) via `FactoryHarnessUi.Runtime.InferenceLease` scoped to the run's builder and reviewer models.
2. Only the **SHA-256 hash** and expiry are stored in ETS and persisted on `runs.inference_lease_hash` (so `:detached` runs survive `./bin/factory-ui-restart` and rehydrate via `Reconciler`).
3. `factory-harness` receives `FACTORY_OPENROUTER_URL=http://127.0.0.1:<app_port>/internal/inference/v1` and `OPENROUTER_API_KEY=<fhl_...>` — never the real API key. Both variables are stripped from child `bash`/tool environments by `factory-harness`.
4. `InternalInferenceController` (`GET /internal/inference/v1/models/*path`, `POST /internal/inference/v1/chat/completions`, `log: false`) enforces loopback-only `remote_ip`, rejects any browser `Origin` header, validates the lease, checks the model allowlist, injects the real key strictly on the outbound upstream request, and streams SSE chunks live.
5. On run completion, error, or cancellation, `InferenceLease.revoke_run/1` invalidates the lease immediately.

## 4. OS-Native Process Sandboxing (macOS Seatbelt & Linux `bubblewrap`)

Per-workspace sandbox and egress policies live in SQLite (`workspaces.sandbox_policy`, configured on `/workspaces/:workspace_id/environment`) via `FactoryHarnessUi.Runtime.SandboxPolicy`:

- **Modes:**
  - `auto` *(default)* — uses **macOS Seatbelt** (`/usr/bin/sandbox-exec`) on macOS when `factory-harness --sandbox-profile` is supported, or **Linux `bubblewrap`** (`/usr/bin/bwrap`) on Linux when `factory-harness --sandbox-bwrap` is supported.
  - `seatbelt` / `bwrap` — requires that specific backend and **fails closed** if unavailable.
  - `disabled` — host process only.
- **Sidecar layout (`<run_dir>.sandbox/`):** Generated profiles (`sandbox.sb` / `sandbox-bwrap.json`, mode `0600`) and run `TMPDIR` live in a sibling `<run_dir>.sandbox/` directory so `<run_dir>` remains empty before `factory-harness run` starts and write-protected from sandboxed child commands.
- **Strict write allowlist:** Only `<checkout_dir>`, `<run_dir>/workbench`, `<run_dir>/scratch`, `<run_dir>.sandbox/tmp` (`TMPDIR`, where `factory-harness` also places isolated review/subagent copies when sandboxed), and `<state_dir>/caches/workspace-<id>` (`MIX_HOME`, `HEX_HOME`, `CARGO_HOME`, `npm_config_cache`). Writing to `<run_dir>/events.jsonl`, `<run_dir>/control.jsonl`, `$HOME`, or sibling repositories is denied by the OS kernel.
- **Sensitive read denies (Seatbelt) / empty home tmpfs (`bwrap`):** Blocks access to `~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.kube`, `~/.config/gh`, `~/.config/gcloud`, `~/.pi`, `~/.claude`, `~/.codex`, `~/Library/Keychains`, `<credentials_dir>`, `~/.config/assembly-line`, `<state_dir>`, and `~/Documents` outside `<checkout_dir>`.
- **Single-port TCP loopback pin (default):** Because macOS Seatbelt does not allow subtracting a single port from `localhost:*`, `allow_loopback_tests` defaults to `false`, emitting `(allow network-outbound (remote tcp "localhost:<egress_port>"))`. Sandboxed tool commands cannot open TCP sockets to Assembly Line's UI/Inference Proxy port, local databases, or any other localhost service — only the run's dedicated `EgressProxy` port. Workspaces whose tests require local TCP test servers can opt into `allow_loopback_tests: true` in `/environment`.

## 5. Per-Run Loopback Egress Allowlist Proxy

When `egress_mode` is `proxy_allowlist` (the default), `RunServer` starts a per-run supervised `FactoryHarnessUi.Runtime.EgressProxy` on a dedicated loopback port (`127.0.0.1:<egress_port>`, persisted on `runs.egress_proxy_port` for detached-run re-binding on restart) and injects `HTTP_PROXY` / `HTTPS_PROXY`.

- **Allowlist:** Configurable presets (`package_registries` for npm/Hex/Crates/PyPI/RubyGems/Go, `github_readonly` for GitHub tarballs without the GitHub API) plus user-approved custom public hostnames.
- **SSRF & DNS-rebinding defense:** Resolves DNS on the host, rejects any non-public IP (loopback, RFC1918, CGNAT/Tailscale `100.64.0.0/10`, link-local / cloud metadata `169.254.0.0/16` & `fe80::/10`, ULA `fc00::/7`, multicast, and IPv4-mapped IPv6), and connects directly to the verified public IP tuple on ports `443` or `80`.
- **Blocked-egress visibility:** When a run finishes, `RunServer` attaches a `"sandbox"` summary (`mode`, `blocked_egress_count`, `blocked_domains`) to `run.result_json` and posts a system notice in the thread if any outbound requests were blocked.

## 6. Local-to-Cloud Transfer Map

| Concern | Local macOS (default) | Local Linux | Cloud (`restory-backend` + Fly) |
| --- | --- | --- | --- |
| **Secret storage** | Keychain (`com.pathguided.assembly-line`) / `<credentials_dir>` (`0600`) | `<credentials_dir>` / `systemd-creds` | `CredentialVault` (AES-256-GCM + AAD) + Fly Secrets |
| **Workspace secrets** | `LocalVault` (AES-256-GCM + AAD) in `<credentials_dir>/vault/` | Same `LocalVault` | `CredentialVault` in `restory-backend` |
| **Inference auth** | `fhl_...` lease → `InternalInferenceController` | Same local proxy | `fhl_...` lease → `restory-backend` broker/proxy |
| **Process / FS isolation** | Seatbelt (`--sandbox-profile`) | `bubblewrap` (`--sandbox-bwrap`) or OpenShell (`compile_openshell/2`) | Per-org Fly microVM + `6PN` network + ephemeral volume |
| **Egress control** | Per-run loopback `EgressProxy` (`CONNECT` + public-IP guard) | Same `EgressProxy` or OpenShell egress policy | Org egress proxy / OpenShell gateway (zero public IPs) |
| **GitHub / PRs** | Host `GitPr` (`gh`) outside sandbox | Host `GitPr` (`gh`) outside sandbox | `restory-backend` `GitHubBroker` outside runner |
| **Container image** | Optional (`Containerfile` on `/environment`) | `Containerfile` / Podman | Digest-pinned OCI archive uploaded via `RunnerImages` |
