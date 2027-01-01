// ==============================================================
// worker-edge-scripts.js - Serves edge-resources scripts by platform
// Edge Integrated - Edge Tools
//
// Notes:
//   PowerShell gets the "win" file, curl/wget get the "mac" file,
//   and browsers go to GitHub: the "shared" file if there is one,
//   otherwise the script for their platform.
//
//   If a script has a "shared" file, its {{NAME}} placeholders are
//   filled in with the values from that file, and {{CHANGELOG}}
//   with its changelog. If anything is missing or looks wrong, an
//   error is returned, so curl -f and irm stop instead of running
//   a broken script.
//
//   Add /dev to any address to get the DEV_BRANCH version:
//     curl -fsSL netscan.vcc.net/dev | bash
//
//   GitHub can keep serving the old files for about 5 minutes
//   after a push.
//
// Changelog:
//   1.1 - Browsers open the shared file when there is one
//   1.0 - First version
// ==============================================================

// ---- CONFIG --------------------------------------------------
const GH_USER    = "aluders";
const GH_REPO    = "edge-resources";
const BRANCH     = "main";
const DEV_BRANCH = "restyle";

// One line per address. "shared" is optional.
const SCRIPTS = {
  "netscan.vcc.net": { win: "network-scan.ps1", mac: "network-scan.sh", shared: "network-scan.shared" },
  // "chrome.vcc.net": { win: "win-chrome-search.ps1", mac: "mac-chrome-search.sh" },
};

// CLI tools usually used for downloading scripts (lowercase)
const winAgents = ["powershell"];
const macAgents = ["curl", "wget", "python-requests"];
// --------------------------------------------------------------

const rawUrl = (branch, file) => `https://raw.githubusercontent.com/${GH_USER}/${GH_REPO}/${branch}/${file}`;
const gitHubUiUrl = (branch, file) => `https://github.com/${GH_USER}/${GH_REPO}/blob/${branch}/${file}`;

async function getFile(branch, file) {
  const response = await fetch(rawUrl(branch, file));
  if (!response.ok) throw new Error(`GitHub returned ${response.status} for ${file} (${branch})`);
  return response.text();
}

// "NAME = value" lines, then everything after [changelog]
function parseShared(text) {
  const [settings, changelog = ""] = text.replace(/\r/g, "").split(/^\[changelog\]\n/m);
  const values = {};
  for (const line of settings.split("\n")) {
    const match = line.match(/^([A-Z_]+)\s*=\s*(.*?)\s*$/);
    if (!match) continue;
    // These end up inside quotes in both languages, so keep them plain
    if (!/^[\w .|-]+$/.test(match[2])) throw new Error(`${match[1]} has characters that are not allowed`);
    values[match[1]] = match[2];
  }
  values.CHANGELOG = changelog.trimEnd();
  if (values.CHANGELOG.split("\n").some(line => !line.startsWith("#"))) {
    throw new Error("every changelog line must start with #");
  }
  return values;
}

function fillIn(script, values) {
  return script
    .replace(/^.*\{\{CHANGELOG\}\}.*$/m, () => values.CHANGELOG)
    .replace(/\{\{([A-Z_]+)\}\}/g, (_, name) => {
      if (!(name in values)) throw new Error(`no value for ${name}`);
      return values[name];
    });
}

export default {
  async fetch(request) {
    const url = new URL(request.url);
    const script = SCRIPTS[url.hostname];
    if (!script) return new Response("Unknown address\n", { status: 404 });

    const branch = /^\/dev\/?$/.test(url.pathname) ? DEV_BRANCH : BRANCH;
    const userAgent = (request.headers.get("User-Agent") || "").toLowerCase();
    const matches = (agents) => agents.some(agent => userAgent.includes(agent));

    let file = null;
    if (matches(winAgents)) file = script.win;
    else if (matches(macAgents)) file = script.mac;

    // Browser -> GitHub page (shared file if there is one, otherwise by platform)
    if (!file) {
      const page = script.shared || (userAgent.includes("macintosh") ? script.mac : script.win);
      return Response.redirect(gitHubUiUrl(branch, page), 302);
    }

    try {
      let text = await getFile(branch, file);
      if (script.shared && /\{\{[A-Z_]+\}\}/.test(text)) {
        text = fillIn(text, parseShared(await getFile(branch, script.shared)));
      }
      return new Response(text, {
        headers: {
          "Content-Type": "text/plain; charset=utf-8",
          "Cache-Control": "no-store",
          "X-Script": `${file} (${branch})`,
        },
      });
    } catch (error) {
      return new Response(`Script not available: ${error.message}\n`, { status: 502 });
    }
  },
};
