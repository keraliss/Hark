import { execFileSync } from "node:child_process";
import { appendFileSync, readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

const day = 86400;
const weights = {
  "beta:fix": 2,
  "beta:performance": 2,
  "beta:feature": 3,
  "beta:transcription": 4,
  "beta:critical": 5,
  release: 5,
};

export function score(files, labels) {
  const app = files.some((file) =>
    /^(Sources\/|Package\.(swift|resolved)$|Support\/(Info\.plist|Hark\.icns|build-app|Install-Hark\.command|LICENSE\..+)$|LICENSE$|NOTICES\.md$)/.test(
      file,
    ),
  );
  if (!app) return 0;
  return Math.max(
    1,
    ...Object.keys(weights)
      .filter((k) => labels.includes(k))
      .map((k) => weights[k]),
  );
}

export function plan(changes, previous, now, manual = false) {
  const waiting = changes.filter((c) => c.points > 0);
  const points = waiting.reduce((sum, c) => sum + c.points, 0);
  if (!points) return "No app changes";
  if (manual || waiting.some((c) => c.points === 5)) return "Ready · priority";
  if (previous && now - previous < 2 * day) return "Wait · 48-hour cooldown";
  if (points >= 5) return "Ready · threshold reached";
  if (waiting.some((c) => now - c.time >= 14 * day))
    return "Ready · oldest change is 14 days old";
  return "Wait · below threshold";
}

const git = (...args) => execFileSync("git", args, { encoding: "utf8" }).trim();

async function labelsFor(sha) {
  const { GITHUB_REPOSITORY, GITHUB_TOKEN } = process.env;
  if (!GITHUB_TOKEN || !GITHUB_REPOSITORY) return [];
  const response = await fetch(
    `https://api.github.com/repos/${GITHUB_REPOSITORY}/commits/${sha}/pulls`,
    { headers: { Authorization: `Bearer ${GITHUB_TOKEN}` } },
  );
  if (!response.ok)
    throw Error(`Cannot load labels for ${sha}: HTTP ${response.status}`);
  const pr = (await response.json()).find(
    (p) => p.merge_commit_sha === sha && p.merged_at,
  );
  return pr?.labels.map((label) => label.name) ?? [];
}

async function report() {
  const version = readFileSync("Support/Info.plist", "utf8").match(
    /CFBundleShortVersionString<\/key>\s*<string>(\d+\.\d+\.\d+)<\/string>/,
  )[1];
  const ref = process.env.GITHUB_ACTIONS ? "HEAD" : "main";
  const tags = git("tag", "--merged", ref, "--sort=-v:refname", "--list", "v*")
    .split("\n")
    .filter((tag) => /^v\d+\.\d+\.\d+-beta\.[1-9]\d*$/.test(tag));
  const last = tags[0];
  const next = last?.startsWith(`v${version}-beta.`)
    ? Number(last.split(".").at(-1)) + 1
    : 1;
  const previous = last
    ? Number(
        git(
          "for-each-ref",
          "--format=%(creatordate:unix)",
          "refs/tags/" + last,
        ),
      )
    : 0;
  const changes = [];
  const range = last ? last + ".." + ref : ref;
  for (const line of git(
    "log",
    "--first-parent",
    "--min-parents=1",
    "--format=%H %ct",
    range,
  )
    .split("\n")
    .filter(Boolean)) {
    const [sha, time] = line.split(" ");
    const files = git(
      "diff",
      "--no-renames",
      "--name-only",
      "-z",
      sha + "^1",
      sha,
    ).split("\0");
    const labels = score(files, []) ? await labelsFor(sha) : [];
    changes.push({ sha, time: Number(time), points: score(files, labels) });
  }
  const decision = plan(
    changes,
    previous,
    Date.now() / 1000,
    process.env.GITHUB_EVENT_NAME === "workflow_dispatch",
  );
  const summary =
    [
      "## Hark beta preview · " + decision,
      `Candidate v${version}-beta.${next} · ${changes.reduce((n, c) => n + c.points, 0)}/5 points since ${last ?? "initial import"}`,
      ...changes.map((c) => `- ${c.sha.slice(0, 7)} · ${c.points} pt`),
      "Preview only. Nothing was published.",
      ...(!process.env.GITHUB_TOKEN
        ? ["Local main snapshot. No GitHub labels loaded."]
        : []),
    ].join("\n") + "\n";
  console.log(summary);
  if (process.env.GITHUB_STEP_SUMMARY)
    appendFileSync(process.env.GITHUB_STEP_SUMMARY, summary);
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) await report();
