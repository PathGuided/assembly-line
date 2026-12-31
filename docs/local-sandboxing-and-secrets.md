# Local Sandboxing, Secret Storage, and Cloud Parity

Assembly Line isolates local `factory-harness` runs and protects credentials **without requiring Docker Desktop or a background Linux VM on macOS**, while keeping the secret-delivery and egress-policy contract portable to Linux OpenShell hosts and cloud runners (Fly Machines).

## Security Model Overview

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ Assembly Line (Elixir / Phoenix on host, 127.0.0.1)                        │
│                                                                            │
│  Tier-2 Credentials (Keychain / ~/.local/share/factory-harness-ui/creds)   │
│         │                                                                  │
│         ├──▶ Inference Proxy (127.0.0.1:<app_port>/internal/inference/v1)  │
│         │      • Validates per-run opaque lease token (fhl_...)            │
│         │      • Injects real provider API key on outbound requests only   │
│         │      • Enforces per-run model allowlist & live SSE streaming     │
│         │                                                                  │
│         ├──▶ Per-Run Egress Proxy (127.0.0.1:<egress_port>, separate port) │
│         │      • HTTP + HTTPS CONNECT domain/port allowlist                │
│         │      • Host DNS resolution + public-IP-only SSRF guard           │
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
│    `/usr/bin/sandbox-exec -f <run_dir>/sandbox.sb`      │                  │
│                            ┌────────────────────────────┴────────────────┐ │
│                            │ Seatbelt-jailed child (`bash`, `file-tool`) │ │
│                            │  • Write ONLY: checkout, workbench, scratch │ │
│                            │    run tmp, workspace build cache           │ │
│                            │  • Read DENY: ~/.ssh, ~/.aws, ~/.pi,        │ │
│                            │    ~/.config/gh, Keychains, creds, siblings │ │
│                            │  • Network: loopback proxy only (or offline)│ │
│                            └─────────────────────────────────────────────┘ │
└────────────────────────────────────────────────────────────────────────────┘
```

## 1. Tier-2 Local Credential Storage

Assembly Line separates host credentials from disposable runtime state (`<state_dir>`) and user dotfiles (`~/.config`):

- **Canonical `credentials_dir` precedence** (`FactoryHarnessUi.RuntimeConfig.default_credentials_dir/1`):
  1. `FACTORY_HARNESS_UI_CREDENTIALS_DIR`
  2. `CREDENTIALS_DIRECTORY` (direct integration with Linux `systemd-creds` / `LoadCredentialEncrypted=`)
  3. `$XDG_DATA_HOME/factory-harness-ui/credentials` (when absolute)
  4. `~/.local/share/factory-harness-ui/credentials`
- **File permissions & symlink refusal:** `credentials_dir` is created as a physical non-symlink `0700` directory; secret files (`secret_key_base`, `providers.json`) are written atomically via `:exclusive` `0600` temp files and symlink targets are refused.
- **OS backend selection** (`FactoryHarnessUi.Credentials`):
  - **macOS:** macOS Keychain by default (stdin-only `security -i`, never CLI arguments), unless a credentials directory override is explicitly set.
  - **Linux desktop:** `secret-tool` (libsecret) when available in an interactive session.
  - **Headless Linux / `systemd-creds`:** `<credentials_dir>/providers.json` (`0600`), avoiding D-Bus keyring failures in unattended sessions.
- **Backwards-compatible migration:** Existing installs with `~/.local/state/factory-harness-ui/secret_key_base` or `~/.config/factory-harness-ui/credentials.json` continue to work seamlessly; `secret_key_base` migrates automatically into `<credentials_dir>` on first boot and new provider writes go to `<credentials_dir>/providers.json`.
- **Opaque in-memory wrapper:** `FactoryHarnessUi.Secret` wraps resolved credentials with a redacted `Inspect` implementation (`#FactoryHarnessUi.Secret<>`) and refuses `Jason.Encoder` serialization so raw secrets cannot accidentally leak into logs, crash dumps, or JSON payloads.

## 2. Per-Run Inference Proxy (Zero Raw API Keys in Harness)

When Assembly Line's HTTP endpoint is serving (all normal dev and `./bin/factory-ui` production runs):

1. `RunServer` mints an opaque per-run lease token (`fhl_<32 random bytes>`) via `FactoryHarnessUi.Runtime.InferenceLease` scoped to the run's builder and reviewer model IDs.
2. Only the **SHA-256 hash** of the lease token and its expiry are stored in ETS and persisted on `runs.inference_lease_hash` (so `:detached` runs survive `./bin/factory-ui-restart` and rehydrate via `Reconciler`).
3. `factory-harness` receives `FACTORY_OPENROUTER_URL=http://127.0.0.1:<app_port>/internal/inference/v1` and `OPENROUTER_API_KEY=<fhl_...>` — never the real provider key.
4. `InternalInferenceController` (`GET /internal/inference/v1/models/*path`, `POST /internal/inference/v1/chat/completions`, `log: false`) verifies the lease token, enforces the run's model allowlist, resolves the real key on the host, injects `Authorization: Bearer <real_key>` strictly on the upstream OpenRouter request, and streams SSE chunks back live.
5. On run completion, error, cancellation, or timeout, `InferenceLease.revoke_run/1` invalidates the lease immediately in ETS and SQLite.

## 3. macOS Seatbelt (`sandbox-exec`) Process Isolation

On macOS, `FactoryHarnessUi.Runtime.SandboxPolicy` compiles a per-run Seatbelt profile (`<run_dir>/sandbox.sb`, mode `0600`) with canonicalized paths (`/var` → `/private/var`, `/tmp` → `/private/tmp`) and passes `--sandbox-profile <path>` to `factory-harness`.

Because macOS Seatbelt profiles cannot be nested, `factory-harness` applies `sandbox-exec` inside `Identity::command_in_group` rather than around the outer coordinator binary. That keeps the trusted Rust coordinator able to manage `<run_dir>` and call the Inference Proxy, while every model-controlled tool (`bash`, `file-tool`, tests, checks, and subagent tool calls) is kernel-restricted:

- **Write allowlist:** Only `<checkout_dir>`, `<run_dir>/workbench`, `<run_dir>/scratch`, `<run_dir>/tmp` (`TMPDIR`), `<state_dir>/caches/workspace-<id>` (`MIX_HOME`, `HEX_HOME`, `CARGO_HOME`, `npm_config_cache`), and `/dev/null`, `/dev/tty`, `/dev/dtracehelper`. Writing to `<run_dir>/events.jsonl`, `<run_dir>/control.jsonl`, `$HOME`, or other repositories is denied by the kernel.
- **Sensitive read denies:** Explicitly denies reads of `~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.kube`, `~/.config/gh`, `~/.config/gcloud`, `~/.pi`, `~/.claude`, `~/.codex`, `~/Library/Keychains`, `<credentials_dir>`, `~/.config/factory-harness-ui`, `<state_dir>`, and `~/Documents` outside `<checkout_dir>`.
- **Isolation modes** (configured per workspace on `/workspaces/:workspace_id/environment`):
  - `auto` *(default)* — enables macOS Seatbelt when `/usr/bin/sandbox-exec` and `factory-harness --sandbox-profile` are available; falls back to unsandboxed host execution on unsupported platforms.
  - `seatbelt` — requires Seatbelt and **fails closed** if `/usr/bin/sandbox-exec` or harness support is unavailable.
  - `disabled` — disables local process sandboxing for the workspace.

## 4. Per-Run Loopback Egress Allowlist Proxy

When `egress_mode` is `proxy_allowlist` (the default), `RunServer` starts a per-run supervised `FactoryHarnessUi.Runtime.EgressProxy` on an ephemeral loopback port (`127.0.0.1:<egress_port>`, recorded on `runs.egress_proxy_port` so `Reconciler` can re-bind it for live detached runs) and sets `HTTP_PROXY` / `HTTPS_PROXY` in the sandboxed environment.

- **Allowed destinations:** Controlled by workspace presets (`package_registries` for npm/Hex/Crates/PyPI/RubyGems/Go, `github_readonly` for GitHub tarballs without the GitHub API) plus user-approved custom public hostnames configured on `/workspaces/:workspace_id/environment`.
- **Ports:** Restricted to `443` and `80`.
- **SSRF & DNS-rebinding defense:** The proxy resolves DNS on the host, rejects any non-public IP (loopback `127.0.0.0/8` & `::1`, RFC1918, CGNAT/Tailscale `100.64.0.0/10`, link-local / cloud metadata `169.254.0.0/16` & `fe80::/10`, ULA `fc00::/7`, multicast, and IPv4-mapped IPv6 equivalents), and connects directly to the verified IP tuple.
- **No TLS MITM required:** HTTPS traffic tunnels end-to-end via HTTP `CONNECT`, avoiding custom CA bundle injection issues in local macOS toolchains.

## 5. Local-to-Cloud Transfer Map

| Concern | Local macOS (default) | Linux Execution Host | Cloud (`restory-backend` + Fly) |
| --- | --- | --- | --- |
| **Secret storage** | macOS Keychain / `<credentials_dir>` (`0600`) | `<credentials_dir>` / `systemd-creds` | `CredentialVault` (AES-256-GCM + AAD) + Fly Secrets |
| **Inference auth** | `fhl_...` lease → local `InternalInferenceController` | `fhl_...` lease → local or broker proxy | `fhl_...` lease → `restory-backend` broker/proxy |
| **Process / FS isolation** | Seatbelt (`sandbox-exec`) via `SandboxPolicy.compile_seatbelt/2` | OpenShell + rootless Podman via `SandboxPolicy.compile_openshell/2` | Per-org Fly microVM + `6PN` network + ephemeral volume |
| **Egress control** | Per-run loopback `EgressProxy` (`CONNECT` + public-IP guard) | OpenShell declarative egress policy (`public_ips_only: true`) | Org egress proxy / OpenShell gateway (zero public IPs) |
| **GitHub / PRs** | Host `GitPr` (`gh`) outside sandbox | Host `spec_git` outside sandbox | `restory-backend` `GitHubBroker` outside runner |
| **Container image** | Optional (`Containerfile` on `/environment`) | `Containerfile` / Podman | Digest-pinned OCI archive uploaded via `RunnerImages` |
