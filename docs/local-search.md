# Local repository search

Open **Search → Search settings** and turn on **Repository search**. The first use installs a private Bun runtime and the locked native dependencies from the npm registry. Allow about 500 MiB of free space for the engine on Apple Silicon, additional space for indexes and about 134 MB for the shared model. Keyword matches work without the model. Select **Download model** in Search to add semantic ranking.

The engine supports Apple Silicon and glibc Linux on x64 and ARM64. The pinned LanceDB dependency has no Intel Mac build. Existing thread search remains independent. Git must be on PATH.

## Search a workspace

**All** interleaves ranked thread and repository results. **Threads** includes conversation titles and messages. **Specs** searches thread files. **Files** finds filenames and paths across the current workspace repositories even with indexing off. **Code**, **Architecture** and **Documents** search the enabled checkouts. Documents also includes thread specs. Switching scopes keeps the query. Use the arrow keys to move through matches and Enter to open one.

Thread matches open the original message or file. Repository matches open the current file. The reader highlights the matched range when the content still matches the index. If a file changed or disappeared, expand **Indexed excerpt** to see the earlier match. Use **← Search** to return to the same query and scope.

## Workspace files and guides

**Files**, **Changes** and **Architecture** share the checkout selector. A run number identifies an isolated checkout. Use **Refresh** after an external edit or branch change. The explorer skips Git internals, ignored paths, symlinks and common credential filenames. Open only trusted repositories. Filename filters cannot detect secrets inside ordinary source files.

- **Files** opens UTF-8 text up to 1 MiB and supported raster images up to 5 MiB. Use Ctrl or Command with G to go to a line. Edit text and select **Save** or use Ctrl or Command with S. Saves update the selected checkout, including a run checkout if selected. If the file changed, compare the disk version with your draft before explicitly replacing it or reloading from disk. Copy the draft before closing the browser.
- **Changes** shows Git diffs up to 1 MiB and links to the working file when available. This view leaves the Git index alone.
- **Architecture** lists eligible Markdown and groups source files into modules. Choose a module to generate or refresh its guide. Review the provider, model and file list. **Send and generate** sends the module name, relative paths and up to 2,000 bytes from each of at most eight files to the configured utility model. This can incur provider charges. Browsing and searching never trigger generation.
- Manual guides are samples of a checkout. Check the source references before relying on them. A failed refresh retains the last successful guide. Guides live in the app state directory under `architecture/`, outside the repository and search indexes. Deleting indexes leaves guides intact. **All** and **Architecture** include local text matches from generated guides for selected workspace repositories when repository search is enabled.

## Maintain architecture after merges

In **Architecture**, select a workspace repository and choose **Set up analysis**. Review the Git source and utility model before choosing **Enable analysis**. This is optional for each repository. Isolated run checkouts only support manual guides.

The app checks the default branch of `origin` at startup and every five minutes while running. **Check now** starts an immediate check. Without an origin, the app follows local `main` or `master`. For a remote, use SSH or HTTPS with credentials configured outside the URL. Analysis fetches a temporary, shallow snapshot in private app storage. It leaves the working tree and its Git refs alone.

The workspace utility provider receives eligible committed paths, component names and source excerpts. Requests may incur charges. Supported source files up to 1 MiB contribute up to their first 48,000 bytes. The app skips ignored paths, common secret filenames, symlinks, binary data and recognized generated files. These checks cannot detect every secret. Only enable analysis for source you can share with that provider. Changing the origin or utility model requires another review.

The model groups files by responsibility. A local manifest tracks ownership, Git blob IDs and reported dependencies. The worker maps new files, retires empty components and revisits changed components and their consumers. It compares snapshots, so several merges can be covered together. The published commit identifies the snapshot. Source links open the current checkout, which can differ from that commit.

The app publishes a complete overview and component guides together under `architecture/` in app state. During a refresh or after a failed request the previous publication remains available. Use **Check now** to retry a model failure. Completed requests for the same snapshot can be reused. **Turn off** stops future analysis and keeps the published guides. An already sent request may still incur charges.

Repository search is independent. For selected repositories, the local engine indexes published guides for **All**, **Architecture** and planner search under `analysis/components/`. Opening a component result shows the guide. Index deletion leaves the source guides intact.

## What the controls do

- Repository search is off by default. Enabling it selects this workspace. Review the checkboxes to choose other workspaces and individual repositories. Newly added paths require selection.
- Pause indexing keeps the service available. Resume continues from completed batches. Turning off the service retains its data. Changing the set of selected repositories replaces the workspace index and invalidates prior readers.
- Rebuild indexes discards repository indexes across workspaces and starts over. Delete indexes turns off repository search and deletes those indexes. Both ask for confirmation. Neither removes source files, thread search or the downloaded model.
- The app polls Git for changes every 15 seconds and reacts to workspace updates. Set `LOCAL_SEARCH_POLL_MS` to adjust the interval. One worker runs at a time. The active workspace goes first. The worker publishes keywords before computing embeddings, adds a delay between embedding batches on battery power and keeps the previous checkpoint searchable during updates. New results appear as indexes become ready. Large projects can take many minutes to finish semantic indexing.

## Data and agent access

Search indexes up to the first 1 MiB of each eligible source or Markdown file, ending on a complete UTF-8 character. It skips files over 16 MiB, binary data and invalid UTF-8. The original files stay intact. Search settings reports how many repository and document files were trimmed or skipped for size. **Files** can still find a visible path when content search skips it.

The index contains source excerpts and embeddings. It follows the selected working tree, including eligible untracked and modified files. It skips ignored files, symlinks, common secret paths, detected generated code and dependency folders such as `node_modules`. It also skips minified and vendored JavaScript and CSS bundles while keeping `.entry.` source files. Filters cannot identify every secret. Choose only repositories suitable for your agents.

Architecture includes root `README.md`, `arch.md`, `architecture.md` and Markdown under docs and SpecOps. The engine prefixes paths with `analysis/` and the UI shows checkout-relative paths. Workspace documents include Markdown under plans, research and specs, with repository aliases inserted after the first directory, and thread spec Markdown under `specs/threads/`. Clean code snapshots report the Git commit. Dirty snapshots report a digest. Check the source before acting on a hit.

Claude and Codex planners receive a local MCP tool. Pi receives a tool extension and Antigravity can call a scoped helper. A read credential applies to a single workspace and service lifetime. Results may be included in requests to the chosen model. Indexing and retrieval use a loopback service and require no hosted search account. The shared BGE model uses 384 coordinates with a 512-token limit. Keyword retrieval also sees the rest of a long chunk.

Builders and reviewers get a read-only tool when Factory Harness advertises `--local-search` on run or resume. The tool checks file hashes in the isolated checkout before reporting line numbers and returns paths without snippets. Delegated runs and runs with a separate shell user use ordinary file inspection. Older harness versions continue working without the tool. After changing the repository selection or restarting the search service, start a new turn or resume to obtain a fresh reader.

## Installation and troubleshooting

The release includes the engine source, client, contract and dependency lock. Independent installations reside in `local-search/runtime` inside the UI state directory. The installer verifies the pinned Bun archive, installs frozen dependencies without lifecycle scripts, and checks native modules before switching versions. Updates preserve the existing runtime until staging succeeds. Index data lives under `local-search/data` and settings under `local-search/settings.json`. Keep the state directory private and use one app instance per state directory.

To prepare the runtime before disconnecting, run `mix run --no-start scripts/install_search.exs` in the UI checkout on the target machine with the same state directory. For a release, use the release executable's `eval 'IO.inspect(FactoryHarnessUi.LocalSearch.Runtime.install())'`. Download the model in Search once. The same app version can restart offline. After an interrupted installation check network access, permissions and free space, then retry from settings.

For a focused evaluation run `PHX_SERVER=true mix run --no-start scripts/bench_local_search.exs -- "$UI_TARGET"` with a separate, clean checkout named `assembly-line` as `UI_TARGET`. The command uses a dedicated database and indexes under `search-benchmark/`. The first run installs its own runtime. It scores ten questions by the first expected file among five chunks. Hybrid runs first. The vector pass reuses cached query embeddings. Set `SEARCH_BENCH_LOAD=1` for a separate run with synthetic background embedding traffic. See stderr for indexing and resource telemetry and stdout for the final JSON.
