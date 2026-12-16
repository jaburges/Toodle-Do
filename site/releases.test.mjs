import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { insertReleases, loadReleases, renderReleases, selectReleases } from "./releases.mjs";

const base = "https://github.com/jaburges/Toodle-Do/releases";
function release(tag, published_at, extra = {}) {
  const version = tag.slice(1);
  return {
    tag_name: tag,
    published_at,
    draft: false,
    prerelease: false,
    html_url: `${base}/tag/${tag}`,
    assets: ["macOS.zip", "Windows-x64.zip", "Windows-arm64.zip", "iOS-unsigned.ipa", "SHA256SUMS.txt"].map(
      (suffix) => ({
        name: suffix === "SHA256SUMS.txt" ? suffix : `Toodle-Do-${version}-${suffix}`,
        browser_download_url: `${base}/download/${tag}/Toodle-Do-${version}-${suffix}`,
      }),
    ),
    ...extra,
  };
}
const fixture = [
  release("v26.12.1", "2026-12-16T19:00:00Z"),
  release("v27.1.1", "2027-01-05T08:00:00Z"),
  release("v27.1.2", "2027-01-09T08:00:00Z", { draft: true }),
  release("v27.2.1", "2027-02-01T08:00:00Z", { prerelease: true }),
  release("backend-1", "2027-02-02T08:00:00Z"),
];

test("lists published client releases newest first with each platform", () => {
  const releases = selectReleases(fixture);
  assert.deepEqual(
    releases.map((r) => [r.version, r.date]),
    [
      ["27.1.1", "2027-01-05"],
      ["26.12.1", "2026-12-16"],
    ],
  );
  assert.deepEqual(
    releases[1].assets.map((a) => [a.label, a.name]),
    [
      ["Mac", "Toodle-Do-26.12.1-macOS.zip"],
      ["Windows x64", "Toodle-Do-26.12.1-Windows-x64.zip"],
      ["Windows ARM64", "Toodle-Do-26.12.1-Windows-arm64.zip"],
      ["iPhone (sideload)", "Toodle-Do-26.12.1-iOS-unsigned.ipa"],
    ],
  );
  assert.equal(releases[1].notes, `${base}/tag/v26.12.1`);
});

test("renders versions, dates, direct links and release notes", () => {
  const html = renderReleases(selectReleases(fixture));
  assert.match(html, /Toodle-Do 27\.1\.1<\/h3>\s*<time datetime="2027-01-05">January 5, 2027<\/time><span class="latest">Latest/);
  assert.match(html, /<time datetime="2026-12-16">December 16, 2026<\/time>\s*<\/div>/);
  assert.ok(html.includes(`href="${base}/download/v26.12.1/Toodle-Do-26.12.1-macOS.zip" download`));
  assert.ok(html.includes(`href="${base}/tag/v26.12.1">Release notes for 26.12.1`));
  assert.ok(!html.includes("SHA256SUMS"));
});

test("escapes text and refuses downloads outside GitHub", () => {
  const hostile = release("v26.12.1", "2026-12-16T19:00:00Z");
  hostile.assets[0].name = 'Toodle-Do-<b>"x"</b>-macOS.zip';
  assert.ok(renderReleases(selectReleases([hostile])).includes("Toodle-Do-&lt;b&gt;&quot;x&quot;&lt;/b&gt;-macOS.zip"));
  hostile.assets[0].browser_download_url = "https://downloads.example.com/a.zip";
  assert.throws(() => selectReleases([hostile]), /Unexpected download host/);
});

test("explains an empty list", () => {
  assert.match(renderReleases([]), /No app releases are published yet/);
});

test("loads from the API with an optional token", async () => {
  let seen;
  const data = await loadReleases({
    token: "test-token",
    fetchImpl: async (url, options) => {
      seen = { url, options };
      return { ok: true, json: async () => fixture };
    },
  });
  assert.equal(data, fixture);
  assert.equal(seen.url, "https://api.github.com/repos/jaburges/Toodle-Do/releases?per_page=30");
  assert.equal(seen.options.headers.Authorization, "Bearer test-token");
  await assert.rejects(
    loadReleases({ fetchImpl: async () => ({ ok: false, status: 403 }) }),
    /returned 403/,
  );
});

test("replaces only the marked block", () => {
  const page = "<p>a</p><!-- releases:start --><p>old</p><!-- releases:end --><p>b</p>";
  const html = insertReleases(page, "<ol>new</ol>");
  assert.match(html, /^<p>a<\/p><!-- releases:start -->\s*<ol>new<\/ol>\s*<!-- releases:end --><p>b<\/p>$/);
  assert.throws(() => insertReleases("<p>no markers</p>", ""), /missing the releases markers/);
});

test("build writes the Downloads list into the published page", () => {
  const dir = mkdtempSync(join(tmpdir(), "toodle-site-"));
  const file = join(dir, "releases.json");
  writeFileSync(file, JSON.stringify(fixture));
  const site = new URL(".", import.meta.url).pathname;
  execFileSync(process.execPath, ["build.mjs"], {
    cwd: site,
    env: { ...process.env, TOODLE_RELEASES_FILE: file, TOODLE_RELEASES_REQUIRED: "1" },
    stdio: "pipe",
  });
  const html = readFileSync(join(site, "dist/index.html"), "utf8");
  assert.ok(html.includes('id="downloads"'));
  assert.ok(html.includes("Toodle-Do-27.1.1-Windows-x64.zip"));
  assert.ok(!html.includes("Find the latest builds and release notes"));
});
