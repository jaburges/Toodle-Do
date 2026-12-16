import { copyFileSync, mkdirSync, rmSync } from "node:fs";

// Only publish the static guide, never the checkout, build scripts or environment.
const output = new URL("./dist/", import.meta.url);
rmSync(output, { recursive: true, force: true });
mkdirSync(new URL("assets/", output), { recursive: true });

for (const file of [
  "index.html",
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
