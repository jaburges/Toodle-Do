import { copyFileSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { insertReleases, loadReleases, renderReleases, selectReleases } from "./releases.mjs";

// Only publish the static guide, never the checkout, build scripts or environment.
const output = new URL("./dist/", import.meta.url);
rmSync(output, { recursive: true, force: true });
mkdirSync(new URL("assets/", output), { recursive: true });

for (const file of [
  "style.css",
  "demo.js",
  "staticwebapp.config.json",
  "assets/agents.webp",
  "assets/daybreak.svg",
  "assets/evening.webp",
  "assets/icon.png",
  "assets/instrument-serif-license.txt",
  "assets/instrument-serif.woff2",
  "assets/manrope-license.txt",
  "assets/manrope.woff2",
  "assets/steps.webp",
  "assets/today.webp",
]) {
  copyFileSync(new URL(file, import.meta.url), new URL(file, output));
}

// TOODLE_RELEASES_FILE renders a saved Releases API response (offline builds and tests).
// A failed lookup keeps the static fallback that links to GitHub Releases.
let releases = null;
try {
  releases = selectReleases(
    await loadReleases({
      file: process.env.TOODLE_RELEASES_FILE,
      token: process.env.GITHUB_TOKEN,
      readFile,
    }),
  );
  console.log(`Listed ${releases.length} release(s) under Downloads.`);
} catch (error) {
  if (process.env.TOODLE_RELEASES_REQUIRED === "1") throw error;
  console.warn(`Downloads list not refreshed: ${error.message}`);
}
const page = readFileSync(new URL("index.html", import.meta.url), "utf8");
writeFileSync(
  new URL("index.html", output),
  releases ? insertReleases(page, renderReleases(releases)) : page,
);
