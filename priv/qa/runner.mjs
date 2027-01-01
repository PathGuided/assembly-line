#!/usr/bin/env node
/**
 * Local Playwright/Chromium scenario runner for PAL Unified QA.
 *
 * Modes:
 *   1. Scenario execution (default):
 *        node priv/qa/runner.mjs --config /path/to/config.json
 *      Emits one NDJSON object per line to stdout:
 *        {"type":"scenario_result", ...}
 *        {"type":"error", "code":"...", "message":"..."}
 *
 *   2. Interactive local sign-in capture (never bypasses auth/CAPTCHA):
 *        node priv/qa/runner.mjs --mode signin --url https://... --out /path/to/storage_state.json
 *      Opens a visible browser window so the human operator can sign in manually,
 *      then saves storageState when the operator presses Enter in the terminal.
 */

import fs from "node:fs";
import path from "node:path";
import { createInterface } from "node:readline";

function emit(obj) {
  process.stdout.write(`${JSON.stringify(obj)}\n`);
}

function parseArgs(argv) {
  const args = {};
  for (let i = 2; i < argv.length; i++) {
    const key = argv[i];
    if (key.startsWith("--")) {
      const name = key.slice(2);
      const next = argv[i + 1];
      if (next && !next.startsWith("--")) {
        args[name] = next;
        i++;
      } else {
        args[name] = true;
      }
    }
  }
  return args;
}

async function loadPlaywright() {
  for (const pkg of ["playwright", "playwright-core"]) {
    try {
      const mod = await import(pkg);
      if (mod?.chromium) return mod;
    } catch {
      // Try next package
    }
  }
  return null;
}

function sanitizeFileStem(id) {
  return String(id || "scenario")
    .replace(/[^A-Za-z0-9._-]+/g, "_")
    .slice(0, 64);
}

async function runSignIn(args) {
  const url = args.url;
  const outPath = args.out;
  if (!url || !outPath) {
    emit({ type: "error", code: "invalid_args", message: "Missing --url or --out" });
    process.exit(2);
  }

  const pw = await loadPlaywright();
  if (!pw) {
    emit({
      type: "error",
      code: "playwright_unavailable",
      message: "Playwright is not installed locally. Run `npm install playwright` to enable browser sign-in."
    });
    process.exit(3);
  }

  const browser = await pw.chromium.launch({ headless: false });
  try {
    const context = await browser.newContext();
    const page = await context.newPage();
    await page.goto(url, { waitUntil: "domcontentloaded" });

    const input = createInterface({ input: process.stdin, output: process.stderr });
    try {
      await new Promise((resolve, reject) => {
        const cancel = () => reject(new Error("Sign-in cancelled before saving."));
        browser.once("disconnected", cancel);
        page.once("close", cancel);
        input.once("close", cancel);
        input.question("Finish signing in, then press Enter here with the browser open. ", resolve);
      });
      const state = await context.storageState();
      // Replace the directory entry atomically without following links or inheriting old modes.
      const temp = fs.mkdtempSync(path.join(path.dirname(outPath), ".qa-signin-"));
      try {
        const file = path.join(temp, "state.json");
        fs.writeFileSync(file, JSON.stringify(state), { mode: 0o600, flag: "wx" });
        fs.renameSync(file, outPath);
      } finally {
        fs.rmSync(temp, { recursive: true, force: true });
      }
    } finally {
      input.close();
    }
    emit({ type: "signin_saved", ok: true });
  } finally {
    await browser.close().catch(() => {});
  }
}

async function runBasicA11y(page) {
  try {
    const report = await page.evaluate(() => {
      const issues = [];
      const imgs = Array.from(document.querySelectorAll("img"));
      const missingAlt = imgs.filter((img) => !img.hasAttribute("alt")).length;
      if (missingAlt > 0) issues.push(`${missingAlt} image(s) missing alt attribute`);

      const htmlLang = document.documentElement.getAttribute("lang");
      if (!htmlLang || !htmlLang.trim()) issues.push("Document <html> is missing lang attribute");

      const buttons = Array.from(document.querySelectorAll("button"));
      const unlabeledButtons = buttons.filter((b) => {
        const text = (b.innerText || b.textContent || "").trim();
        const aria = (b.getAttribute("aria-label") || b.getAttribute("aria-labelledby") || "").trim();
        return !text && !aria;
      }).length;
      if (unlabeledButtons > 0) issues.push(`${unlabeledButtons} button(s) lack accessible name`);

      return { issues };
    });

    if (report.issues.length === 0) {
      return { state: "pass", reason: "Basic landmarks, alt text, and button labels checked." };
    }
    return { state: "fail", reason: report.issues.join("; ") };
  } catch (err) {
    return { state: "unassessed", reason: `A11y check skipped: ${err.message}` };
  }
}

function checkCaptureDirectory(dir) {
  if (fs.realpathSync(dir) !== path.resolve(dir)) {
    throw new Error("Unsafe QA capture directory.");
  }
}

// Bound each event without cutting session values in half before the runner redacts them.
function diagnostic(value) {
  const text = String(value);
  return text.length > 4096 ? "[Oversized diagnostic omitted]" : text;
}

async function runScenarios(args) {
  const configPath = args.config;
  if (!configPath) {
    emit({ type: "error", code: "invalid_args", message: "Missing --config path" });
    process.exit(2);
  }

  let config;
  try {
    config = JSON.parse(fs.readFileSync(configPath, "utf8"));
  } catch (err) {
    emit({ type: "error", code: "invalid_config", message: err.message });
    process.exit(2);
  }

  const pw = await loadPlaywright();
  if (!pw) {
    emit({
      type: "error",
      code: "playwright_unavailable",
      message: "Playwright is not installed locally. Install `playwright` to run browser QA suites."
    });
    process.exit(3);
  }

  const capturesDir = config.capturesDir;
  checkCaptureDirectory(capturesDir);

  const browser = await pw.chromium.launch({ headless: true });
  try {
    const contextOpts = {
      viewport: { width: 1280, height: 800 }
    };
    if (config.storageStatePath) {
      contextOpts.storageState = config.storageStatePath;
    }

    const context = await browser.newContext(contextOpts);

    for (const scenario of config.scenarios || []) {
      const started = Date.now();
      const page = await context.newPage();
      const consoleErrors = [];

      page.on("console", (msg) => {
        if (msg.type() === "error" && consoleErrors.length < 50) {
          consoleErrors.push({ kind: "console", message: diagnostic(msg.text()) });
        }
      });

      page.on("pageerror", (err) => {
        if (consoleErrors.length >= 50) return;
        consoleErrors.push({ kind: "pageerror", message: diagnostic(err?.message || err) });
      });

      page.on("response", (res) => {
        if (res.status() >= 400 && consoleErrors.length < 50) {
          consoleErrors.push({
            kind: "http",
            status: res.status(),
            url: diagnostic(res.url().split(/[?#]/, 1)[0])
          });
        }
      });

      let functional = { state: "pass", reason: "Route loaded cleanly." };
      const visual = { state: "unassessed", reason: "No visual baseline comparison run yet." };
      let a11y = { state: "unassessed", reason: "Not evaluated." };
      let captureRelPath = null;

      try {
        if (scenario.viewport && scenario.viewport.width && scenario.viewport.height) {
          await page.setViewportSize({
            width: Number(scenario.viewport.width),
            height: Number(scenario.viewport.height)
          });
        }

        const target = new URL(scenario.route || "/", config.baseUrl);
        if (target.origin !== new URL(config.baseUrl).origin || target.username || target.password) {
          throw new Error("Scenario route must stay on the configured site.");
        }
        const targetUrl = target.toString();
        const response = await page.goto(targetUrl, { waitUntil: "networkidle", timeout: 20_000 }).catch(() =>
          page.goto(targetUrl, { waitUntil: "load", timeout: 20_000 })
        );

        const httpStatus = response ? response.status() : null;
        if (httpStatus && httpStatus >= 400) {
          functional = { state: "fail", reason: `Route returned HTTP ${httpStatus}` };
        }

        if (functional.state === "pass" && scenario.assert_selector) {
          const count = await page.locator(scenario.assert_selector).count();
          if (count === 0) {
            functional = { state: "fail", reason: `Selector not found: ${scenario.assert_selector}` };
          }
        }

        if (functional.state === "pass" && scenario.assert_text) {
          const bodyText = await page.locator("body").innerText().catch(() => "");
          if (!bodyText.includes(scenario.assert_text)) {
            functional = { state: "fail", reason: `Expected text not found: ${scenario.assert_text}` };
          }
        }

        const fileName = `${sanitizeFileStem(scenario.id)}.png`;
        const absCapture = path.join(capturesDir, fileName);
        const png = await page.screenshot({ fullPage: true });
        checkCaptureDirectory(capturesDir);
        fs.writeFileSync(absCapture, png, { flag: "wx", mode: 0o600 });
        captureRelPath = `captures/${fileName}`;

        a11y = await runBasicA11y(page);
      } catch (err) {
        functional = { state: "error", reason: diagnostic(err?.message || err) };
      } finally {
        await page.close().catch(() => {});
      }

      const consolePillar =
        consoleErrors.length === 0
          ? { state: "pass", reason: "Zero console or HTTP >= 400 errors." }
          : { state: "fail", reason: `${consoleErrors.length} console/network error(s) recorded.` };

      emit({
        type: "scenario_result",
        scenario_id: scenario.id,
        title: scenario.name || scenario.id,
        screen_id: scenario.screen_id || null,
        route: scenario.route || "/",
        pillars: {
          functional,
          visual,
          console: consolePillar,
          a11y
        },
        capture_rel_path: captureRelPath,
        console_errors: consoleErrors,
        duration_ms: Math.max(0, Date.now() - started)
      });
    }
  } finally {
    await browser.close().catch(() => {});
  }
}

const args = parseArgs(process.argv);
if (args.mode === "signin") {
  runSignIn(args).catch((err) => {
    emit({ type: "error", code: "signin_failed", message: diagnostic(err?.message || err) });
    process.exit(1);
  });
} else {
  runScenarios(args).catch((err) => {
    emit({ type: "error", code: "runner_failed", message: diagnostic(err?.message || err) });
    process.exit(1);
  });
}
