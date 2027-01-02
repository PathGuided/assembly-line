<p>
  <img src="priv/static/images/logo.svg" alt="PathGuided Assembly Line (PAL)" width="64" height="64" />
</p>

# PathGuided Assembly Line (PAL)

PathGuided Assembly Line (PAL) is a local-first web application for spec-driven development built on top of [Factory Harness](https://github.com/PathGuided/factory-harness).

## Quickstart

Launch Factory Harness UI locally in production mode with zero environment variables required and no LiveView hot-reloading:

```bash
./bin/factory-ui
```

What this does automatically:
- Creates `~/.local/state/factory-harness-ui` (`0700`), a local SQLite database, and a `0600` `secret_key_base` on first launch.
- Binds strictly to `127.0.0.1` (default port `4000`, automatically picking the next available loopback port if `4000` is already in use) and prints the URL (`http://127.0.0.1:<port>`).
- Piggybacks on existing local credentials automatically: GitHub CLI (`gh`), local planning CLIs (`claude`, `codex`, `agy`), and Pi settings (`~/.pi/agent/auth.json` / `models.json`). Keys added in the UI are stored securely in macOS Keychain (or Linux Secret Service / `0600` local file fallback) — never in SQLite.
- Runs in `MIX_ENV=prod` with digested assets and no `Phoenix.LiveReloader`, so active threads, drafts, and self-hosted runs are never interrupted by hot reloads.

### Restarting and conditional rebuilds

After pulling updates or editing `pi-modulator`, `decision-requests`, `factory-harness` (Rust), or `assembly-line`, restart cleanly with:

```bash
./bin/factory-ui-restart
```

When local `pi-modulator` and `decision-requests` checkouts are present alongside `factory-harness`, restart compares both checkouts with `factory-harness/engine/versions.json`. If one checkout is ahead and the other is current or ahead, it runs `scripts/update-engine.sh` before rebuilding `factory-harness`. If either checkout is behind, has diverged, or lacks the history to verify the update, restart warns and keeps the existing bundle. Use `--force` to rebuild from both local checkouts anyway.

Useful flags:
- `--dry-run` / `--check` — show what would be updated, rebuilt, or stopped without making changes.
- `--force` — force a Modulator bundle refresh and rebuild of both `factory-harness` and `assembly-line`.
- `--pull` — run `git pull --ff-only` in `assembly-line` (requires a clean tree) and fast-forward clean sibling repos (`factory-harness`, `pi-modulator`, `decision-requests`).
- `--no-harness` — skip checking/updating the Modulator bundle and rebuilding the local `factory-harness` Rust repo.
- `--no-modulator` — skip checking/updating the bundled Modulator engine while still checking `factory-harness`.
- `-d` / `--background` — start detached, logging to `~/.local/state/factory-harness-ui/factory-ui.log`.

Environment overrides for sibling checkouts: `FACTORY_HARNESS_REPO`, `PI_MODULATOR_REPO`, and `DECISION_REQUESTS_REPO`.

### Development mode

```bash
mix setup
mix phx.server
```

Live reload is disabled by default even in dev; opt in explicitly with `DEV_RELOAD=true mix phx.server`.

For opt-in code and document search across local workspace checkouts, see
[Local repository search](docs/local-search.md). It uses the
same BGE model as thread search and runs a supervised Bun search server.

The formatted document editor uses a committed browser bundle at `assets/vendor/tiptap.mjs`, so `mix setup`, `mix assets.build`, `mix assets.deploy` and `bin/factory-ui` need neither Node nor `assets/node_modules`. Contributors updating that bundle need Node and npm; run from the repository root:

```bash
npm ci --ignore-scripts --prefix assets
mix esbuild tiptap_vendor
node --test assets/js/markdown_document.test.mjs
```

Package versions are pinned in `assets/package.json` / `assets/package-lock.json`; license notices are in `assets/vendor/tiptap.LICENSES.txt`. The browser voice bundle below is also committed; contributors refreshing either vendor bundle need Node and npm.

## Spoken Planner summaries

Completed Planner replies in the main feed of Research, Design and Spec threads can offer a **Play summary** button below the written reply. It appears only for saved Planner chat messages that finished with integer exit code `0`, have no `run_id`, are not handoffs, and contain speakable text. Older eligible replies remain playable while a new planning job runs. Run Thread, previews, errors and empty answers have no playback control. Activation is always explicit: nothing plays on page load, message updates, navigation, reconnect or elapsed time.

The button is a native secondary control usable with pointer, Enter and Space, with a visible focus ring, at least a 44 × 44 CSS-pixel target and an adjacent polite status. It speaks up to two sentences in English, using at most 280 Unicode graphemes. The same button changes to **Stop** while preparing or playing and to **Retry** after a failure. Controls are inserted by the browser hook and stay hidden until it mounts.

Extraction is deterministic and English-only. It uses only the active message body: the first qualifying `Summary` or `TL;DR` section is preferred; otherwise opening prose and ordinary (including nested) list items are used. Headings are boundaries and are never narrated; code, quotes, task items, tables, raw HTML blocks, images (including alt text), inline code, strikethrough and link destinations/titles are omitted. Tokens containing `@` or beginning with `http://`, `https://`, `www.` or `mailto:` are dropped. Leading CLI diagnostics are ignored narrowly, general `Warning:` text is preserved, and ambiguous Codex startup banners disable the control. Bodies larger than 65,536 bytes, blank bodies, `Planning finished.` and malformed input produce no control.

The written reply is authoritative and remains available if speech fails. Synthesis and playback run entirely in the browser: the voice engine is the pinned [Kanti Tiny 1.0.0 browser package](https://registry.npmjs.org/kanti-tts/-/kanti-tts-1.0.0.tgz), dynamically imported only from this origin at `/voice/kanti-1.0.0/index.js` on a valid play or retry gesture. The three pinned JavaScript modules, license, notice and dictionary terms ship in `priv/static/voice/kanti-1.0.0/`; only these static voice files may be cached across page loads. Message text and synthesized samples never leave the browser and are not sent to a server or external service. There is no microphone access, upload, credential use, analytics, logging or browser-storage write; playback never changes messages, search data, drafts, pins or files.

Playback requires Web Audio (`AudioContext` or `webkitAudioContext`), Web Worker, WebAssembly and `DecompressionStream`. Missing support disables the button with **Voice unavailable in this browser.** Denied audio, a rejected or invalid module, blocked Blob worker creation, rejected synthesis, invalid samples, or audio start/playback errors fail only that row with **Couldn’t play summary. Check browser audio and try again.** Retry is manual. Each tab allows one preparing or playing selection; activation cancels any previous one, and Stop, teardown, navigation, LiveView disconnect or `pagehide` releases audio and timers immediately. Preparation, including audio permission, import, worker queue and synthesis, has a hard 10,000 ms deadline; playback that has already started may continue past it. These controls follow Kanti Tiny's English voice, so names may be mispronounced and no translation, language detection, voice picker, OS speech fallback, background queue or full transcript mode is provided.

To refresh the committed vendor files from the locked package, run from the repository root and copy the six listed package members (including the license and notices) into the versioned directory, then compare every member byte-for-byte:

```bash
npm ci --ignore-scripts --prefix assets
mkdir -p priv/static/voice/kanti-1.0.0
for file in index.js core.js voice.js LICENSE NOTICE CMUDICT-LICENSE; do
  cp "assets/node_modules/kanti-tts/$file" "priv/static/voice/kanti-1.0.0/$file"
done
for file in index.js core.js voice.js LICENSE NOTICE CMUDICT-LICENSE; do
  cmp "assets/node_modules/kanti-tts/$file" "priv/static/voice/kanti-1.0.0/$file" || exit 1
done
node --test assets/js/readback.test.mjs
```

Keep the package pin (`1.0.0`), versioned directory, notices and `/voice/kanti-1.0.0/index.js` import in sync when upgrading. Neither ordinary nor digested app builds install or require `assets/node_modules`; the esbuild profile externalizes `/voice/*` and the endpoint serves the `voice` static directory.

## Dictate prompts and messages

Use the microphone beside a thread prompt, message composer, or follow-up prompt to dictate into its draft. Select it again to stop, then review and edit the text before sending. If you try to send while dictation is active, the microphone stops so the browser can finish the last phrase. Review the draft and send again.

Dictation requires a browser with [Web Speech recognition support](https://developer.mozilla.org/en-US/docs/Web/API/SpeechRecognition) and microphone permission. The browser may send audio to its speech recognition service, depending on the browser and device. Factory Harness UI receives the resulting text through the same draft updates as typing.

## Overview

Factory Harness UI organizes work around Slack-like **agent threads** inside multi-repository workspaces:

- **Plan with a frontier model:** Draft and revise specs and supporting spec files with a model from your local `claude`, `codex`, or `agy` CLI (models are discovered and cached in the background), or plan with a workhorse model through Pi—or click any pinned spec file to edit it directly. Pinned files open in a formatted Document tab with a toolbar, keyboard shortcuts and Markdown paste, alongside an Edit Markdown tab for the raw source. Both tabs edit the same Markdown buffer and save `.md` files, preserving unedited blocks exactly.
- **Implement & review with workhorse models:** Run Factory Harness in isolated checkouts using OpenRouter, DeepSeek, or SubQ accounts, with per-channel **Planner**, **Builder**, and **Reviewer** settings that carry forward as defaults for new threads.
- **Models page and per-role reasoning:** Open `/models` from the workspace rail to star preferred models (shared across workspaces) and set each workspace's default model and reasoning level for Planner, Builder, and Reviewer. The composer shows one model and reasoning control per role; new threads inherit the workspace defaults, each choice saves immediately for the thread and workspace, and changes made during active work apply to the next run.
- **Smart message routing:** The main composer sends to the Planner or starts a run; messages to a live Builder are sent from that run's Run Thread.
- **Merge-ready proof & multi-repo PRs:** Inspect requirement-level evidence posted to the thread when runs finish, then open, fix, or merge associated pull requests across one or more repositories right from chat.
- **Non-blocking concurrency:** Switch freely across workspaces and threads without interrupting running planning CLIs or Factory Harness processes.

## Design systems and screens

1. Open **Design systems** in the workspace rail. Link a local package or select individual repository files. A Markdown guide, HTML specimens and CSS tokens can be used together or separately. Use **Assignments** to choose a workspace default or a system for a particular repository.
2. Create a **Design** thread. Leave the package path blank to create a folder under the app's state directory, or link an existing folder you want to edit. A new package contains `brief.md`, `design.json` and `screens/`. Ask the Designer for a screen or add a file such as `screens/checkout.html` and an optional companion `screens/checkout.md`.
3. Open the canvas and double-click a screen to focus it. Use **?** for shortcuts. Compare breakpoints and color modes, pick an element, sketch a change or attach a reference to your next message. **Play flow** follows links such as `data-pg-link-screen="checkout"`. Compare variants before promoting one to the working file.
4. Use **Reload** after external edits. **History** tracks screen HTML in SQLite and keeps 50 versions per screen by default. Restoring a version leaves shared CSS, images and other files alone. Keep a separate backup of the entire package.
5. Open **Handoff readiness** to check token use. Snapping changes the matching HTML files and can be undone as a batch. You can proceed with unresolved findings. Creating a linked Spec saves `handoff-contract.json` in its spec directory with the selected screens, digests, flow links, tokens and audit results.

Preview pages run in sandboxed frames. Reference local styles and scripts from each HTML file. For Tailwind browser compilation, provide a local `tailwindcss-browser.js` and reference it from the page. New packages copy that file when available in the app's static files or a workspace repository.

**Start from URL** passes a public HTTPS URL to the configured planner's browser tool. For a local development server, enable **Capture local app** and enter an HTTP loopback URL with a port. Capture depends on the tool enforcing the requested network restrictions. The planner and its provider may receive the URL, captured content, design files and attached references. Only use material you can share with them.

## Workspace files

Use **Files** in the thread sidebar to select a repository or isolated run checkout, browse folders, preview images and Markdown, and edit text. **Changes** shows staged, unstaged and untracked paths for that checkout. **Architecture** opens existing documents and offers optional module guides with source references. All three views work with repository indexing off. See [Workspace files and guides](docs/local-search.md#workspace-files-and-guides) for limits and how to review what a guide shares.

## Local semantic search

Select **Search** above **Needs you** in the thread sidebar to search the current workspace's thread titles, messages and spec Markdown files. Search covers thread titles/slugs, message bodies (chat, decision, result, PR and error messages) and the spec files listed by the app; decision details and individual review findings are stored only in message metadata and are **not searchable**. Choose **Threads** or **Specs** to narrow the results. Turn on **Repository search** in **Search settings** to include code, architecture and documents in **All** or search them separately.

Thread keyword search runs locally through SQLite FTS5 and works immediately. The optional repository engine installs on first use and publishes keyword matches before it computes vectors. To add semantic ranking, select **Download model** in Search: the app fetches the local embedding model `BAAI/bge-small-en-v1.5` (about 134 MB) into `<state_dir>/models` (by default `~/.local/state/factory-harness-ui/models`) and loads it with Bumblebee on EXLA. Search runs locally. If an agent uses search, it can send matches to its model provider. See [local repository search](docs/local-search.md) for installation and privacy details.

Semantic search requires a platform with precompiled EXLA/XLA native packages (for example macOS on Apple Silicon/Intel or Linux x86_64/aarch64). On a machine without compatible precompiled packages, building or starting the app may fail.

When upgrading an existing install, run `bin/factory-ui-restart`: it fetches changed dependencies (including the search dependencies) and rebuilds the release before restarting.

If the app stops while loading the search model, delete `<state_dir>/models` and start it again. Search returns to keyword only.

## Architecture

- **Stack:** Elixir, Phoenix, LiveView, Tailwind CSS v4, and local SQLite (`ecto_sqlite3`).
- **Supervision:** OTP `GenServer` + `Port` supervision per active run broadcasting over `Phoenix.PubSub`, with the compiled `factory-harness` binary discovered locally or bundled in `priv/bin/`.
- **Local-first security:** Loopback-only (`127.0.0.1`), zero required env vars, OS keychain / `0600` credential storage outside SQLite.
- **Browser profile images:** Each browser profile gets a signed, installation-scoped profile cookie (scoped to the configured database and signing identity, so independent installations on one host stay separate; the port never affects it). A portrait chosen in **Accounts & credentials** is visible to everyone viewing the same running instance, across workspaces, beside that participant's new messages. Anyone sharing the same browser profile can edit it. Switching browsers or losing the cookie can leave the old image beyond the sender's control, since editing follows the cookie identity, not the GitHub login. After upgrading, open pages may need a reload once so the new scoped session/profile cookies are established.

## Shared workspaces

Open **Accounts & credentials** to sign in to PathGuided. An approved account
with access to a subscribed workspace can link a local workspace. Linking queues
its existing timeline for sharing and matches each cloud repository to a local
checkout by Git origin. Unlinked workspaces use the local editor and SQLite
without a collaboration connection.

The desktop uses `https://pathguided.com` by default. Set `PATHGUIDED_URL` to
an HTTPS backend origin or to a loopback HTTP origin for local development.
The backend needs its credential vault and a private S3-compatible bucket before
a shared workspace can exchange encrypted content.

Shared Builder runs keep team control off by default. A teammate can watch a
run as soon as its timeline arrives. Opening its Run Thread fetches retained
trace chunks. Shared Fly runs require an enabled backend and a runner image that
implements the shared callback contract.

### Publish a runner image

In **Accounts & credentials → Runner images**, select a subscribed PathGuided
organization with image uploads enabled and a local checkout that contains a
`Containerfile` or `Dockerfile`. Install and start Podman before selecting
**Build and upload**. The desktop builds for Linux AMD64 and sends the archive
using the upload URL from PathGuided. Select **Refresh images** to see when
Restory has registered the image and to copy its digest-pinned registry reference.

## License

Assembly Line is source-available. The [license](LICENSE.md) applies PolyForm
Internal Use 1.0.0 to work and business use and PolyForm Strict 1.0.0 to other
uses. It includes additional permission for client work.

Bundled third-party software retains its own licenses and notices.
