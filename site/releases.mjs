// Renders the Downloads list from GitHub Releases when the site is built.
// The published page stays static: no script and no API calls in the browser.

export const REPOSITORY = "jaburges/Toodle-Do";
export const RELEASES_PAGE = `https://github.com/${REPOSITORY}/releases`;
const LIMIT = 8;

const PLATFORMS = [
  { pattern: /-macOS\./i, label: "Mac" },
  { pattern: /-Windows-x64\./i, label: "Windows x64" },
  { pattern: /-Windows-arm64\./i, label: "Windows ARM64" },
  { pattern: /-Windows\./i, label: "Windows" },
  { pattern: /-iOS-unsigned\.ipa$/i, label: "iPhone (sideload)" },
  { pattern: /-iOS\./i, label: "iPhone" },
];

function escape(text) {
  return String(text).replace(
    /[&<>"']/g,
    (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c],
  );
}

function downloadUrl(url) {
  const parsed = new URL(url);
  if (parsed.protocol !== "https:" || parsed.hostname !== "github.com") {
    throw new Error(`Unexpected download host: ${url}`);
  }
  return parsed.href;
}

/** Keeps published, non-prerelease client releases (tags like v26.12.1), newest first. */
export function selectReleases(releases) {
  return releases
    .filter((r) => !r.draft && !r.prerelease && /^v\d+\.\d+\.\d+$/.test(r.tag_name))
    .sort((a, b) => Date.parse(b.published_at) - Date.parse(a.published_at))
    .slice(0, LIMIT)
    .map((r) => ({
      version: r.tag_name.slice(1),
      date: r.published_at.slice(0, 10),
      notes: downloadUrl(r.html_url),
      assets: PLATFORMS.flatMap(({ pattern, label }) =>
        r.assets
          .filter((a) => pattern.test(a.name))
          .slice(0, 1)
          .map((a) => ({ label, name: a.name, url: downloadUrl(a.browser_download_url) })),
      ).filter((a, i, all) => all.findIndex((b) => b.name === a.name) === i),
    }));
}

function formatDate(date) {
  return new Date(`${date}T00:00:00Z`).toLocaleDateString("en-US", {
    year: "numeric",
    month: "long",
    day: "numeric",
    timeZone: "UTC",
  });
}

export function renderReleases(releases) {
  if (releases.length === 0) {
    return `<p class="releases-empty">No app releases are published yet. Check <a href="${RELEASES_PAGE}">GitHub Releases</a> or build from source.</p>`;
  }
  const items = releases.map((release, index) => {
    const assets = release.assets
      .map(
        (a) =>
          `<li><a href="${escape(a.url)}" download>${escape(a.label)}<small>${escape(a.name)}</small></a></li>`,
      )
      .join("");
    return `<li>
            <div class="release-head">
              <h3>Toodle-Do ${escape(release.version)}</h3>
              <time datetime="${escape(release.date)}">${escape(formatDate(release.date))}</time>${index === 0 ? '<span class="latest">Latest</span>' : ""}
            </div>
            ${assets ? `<ul class="assets">${assets}</ul>` : ""}
            <a class="text-link" href="${escape(release.notes)}">Release notes for ${escape(release.version)}</a>
          </li>`;
  });
  return `<ol class="releases">\n          ${items.join("\n          ")}\n        </ol>`;
}

/** Reads a saved Releases API response when given a file, otherwise asks the GitHub API. */
export async function loadReleases({ file, token, fetchImpl = fetch, readFile } = {}) {
  if (file) return JSON.parse(await readFile(file, "utf8"));
  const headers = { Accept: "application/vnd.github+json", "User-Agent": "toodle-do-site" };
  if (token) headers.Authorization = `Bearer ${token}`;
  const response = await fetchImpl(
    `https://api.github.com/repos/${REPOSITORY}/releases?per_page=30`,
    { headers },
  );
  if (!response.ok) throw new Error(`GitHub Releases API returned ${response.status}`);
  return response.json();
}

export function insertReleases(html, rendered) {
  const pattern = /(<!-- releases:start -->)[\s\S]*?(<!-- releases:end -->)/;
  if (!pattern.test(html)) throw new Error("index.html is missing the releases markers");
  return html.replace(pattern, (_, start, end) => `${start}\n        ${rendered}\n        ${end}`);
}
