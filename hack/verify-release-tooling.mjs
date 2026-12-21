// Verifies that the semantic-release dependency set in package.json can still
// produce a release. Steps 1 and 2 drive the two plugins whose contract has
// broken before (commit-analyzer and release-notes-generator, each loading the
// conventionalcommits preset) through the exact plugin configuration in
// .releaserc.json, against a synthetic commit set. Step 3 runs semantic-release
// itself with the same configuration, from verifyConditions to publish, against
// a local git remote and a local stand-in for the GitHub API.
//
// Why this exists: the release job is the only place the npm dependencies are
// exercised, and it runs on pushes to main - after a Renovate bump has merged.
// package.json pinned @semantic-release/release-notes-generator 14.1.1, which
// ships conventional-changelog-writer 8, while
// conventional-changelog-conventionalcommits 10 needs writer 9. With preset
// 10.3.0 the notes rendered silently empty (v1.6.25, 2026-10-05); after the
// Renovate bump to 10.4.1 on 2026-10-10 every release failed in generateNotes
// with a handlebars "Missing helper" error until 2026-12-07, while all PR
// checks were green. This script reproduces that step - rendering release
// notes with the writer the release job loads - so an incompatible bump goes
// red in PR CI instead of on main.
//
// Step 3 exists because Renovate merges majors on its own once the required
// checks pass: @semantic-release/git and @semantic-release/github run in no
// other PR check, so without it their majors would be green untested.
//
// Run via: make test-release-tooling (CI: the release-tooling job).

import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { Writable } from "node:stream";
import { fileURLToPath, pathToFileURL } from "node:url";

const RELEASERC_URL = new URL("../.releaserc.json", import.meta.url);
const NVMRC_URL = new URL("../.nvmrc", import.meta.url);
const REPOSITORY = "guided-traffic/jinja-template-operator";
const REPOSITORY_URL = `https://github.com/${REPOSITORY}.git`;

// Both workflow jobs that run Node install the version pinned in .nvmrc, so a
// run on another major tests a runtime the release job never uses: the plugins'
// engine ranges and the shared libraries a Node binary links change by major
// (Node 26 needs libatomic.so.1, which Node 24 did not). Same major passes; the
// exact versions are printed so a CI log names the one it ran.
const pinnedNode = (await readFile(NVMRC_URL, "utf8")).trim();
console.log(`    node ${process.version} (.nvmrc pins ${pinnedNode})`);
if (process.versions.node.split(".")[0] !== pinnedNode.split(".")[0]) {
  fail(
    `node ${process.version} runs this check, but .nvmrc pins ${pinnedNode} - use the pinned major (nvm use, fnm use) or update .nvmrc`,
  );
}

// semantic-release 26 loads a plugin through @semantic-release/core, from the
// core's own install first and from the project only when that finds nothing
// (@semantic-release/core lib/plugins/utils.js:
// resolveFrom.silent(__dirname, name) || resolveFrom(cwd, name)). A copy nested
// under the core wins over the project's; a copy nested under
// node_modules/semantic-release is never seen, so there a project pin wins over
// the version semantic-release depends on. This check resolves the plugins the
// same way, or it renders with a copy the release job never loads. package.json
// pins neither plugin, so both paths reach the versions semantic-release
// brings; a root pin of either plugin would win and is what this check catches.
const projectRequire = createRequire(import.meta.url);
const semanticReleaseRequire = createRequire(
  projectRequire.resolve("semantic-release/package.json"),
);
const pluginLoaderRequire = createRequire(
  join(
    dirname(semanticReleaseRequire.resolve("@semantic-release/core")),
    "lib",
    "plugins",
    "utils.js",
  ),
);

async function loadPlugin(name) {
  let path;
  try {
    path = pluginLoaderRequire.resolve(name);
  } catch {
    path = projectRequire.resolve(name);
  }
  const { version } = JSON.parse(
    await readFile(join(dirname(path), "package.json"), "utf8"),
  );
  console.log(`    ${name} ${version} from ${path.replace(process.cwd() + "/", "")}`);
  return import(pathToFileURL(path).href);
}

// One commit per release type the analyzer must distinguish, subjects chosen
// so the rendered notes can be asserted on.
const COMMITS = [
  {
    hash: "1111111111111111111111111111111111111111",
    message: "fix(controller): requeue on a missing source",
  },
  {
    hash: "2222222222222222222222222222222222222222",
    message: "feat(api): add a RawObject output kind",
  },
  {
    hash: "3333333333333333333333333333333333333333",
    message:
      "feat(api)!: rename spec.output.key\n\nBREAKING CHANGE: spec.output.key moved",
  },
  {
    hash: "4444444444444444444444444444444444444444",
    message: "chore(deps): update dependency example to v2",
  },
];

const logger = {
  log: () => {},
  error: () => {},
  success: () => {},
  warn: () => {},
};

function fail(message, cause) {
  console.error(`FAIL: ${message}`);
  if (cause) console.error(cause);
  process.exit(1);
}

// Take the plugin configs from .releaserc.json itself so this check cannot
// drift from what the release job actually loads.
function pluginConfigFrom(releaserc, pluginName) {
  for (const entry of releaserc.plugins) {
    if (entry === pluginName) return {};
    if (Array.isArray(entry) && entry[0] === pluginName) return entry[1] ?? {};
  }
  return fail(`${pluginName} is not configured in .releaserc.json`);
}

const releaserc = JSON.parse(await readFile(RELEASERC_URL, "utf8"));

const context = {
  commits: COMMITS,
  logger,
  cwd: process.cwd(),
  options: { repositoryUrl: REPOSITORY_URL },
  lastRelease: { gitTag: "v1.0.0", gitHead: COMMITS[0].hash, version: "1.0.0" },
  nextRelease: { gitTag: "v2.0.0", gitHead: COMMITS[3].hash, version: "2.0.0" },
};

// Step 1: the analyzer must load the preset and classify the commit set.
const { analyzeCommits } = await loadPlugin("@semantic-release/commit-analyzer");
const analyzerConfig = pluginConfigFrom(
  releaserc,
  "@semantic-release/commit-analyzer",
);

let releaseType;
try {
  releaseType = await analyzeCommits(analyzerConfig, context);
} catch (error) {
  fail("analyzeCommits threw - the commit-analyzer/preset pair is broken", error);
}
if (releaseType !== "major") {
  fail(
    `analyzeCommits returned "${releaseType}" for a commit set containing a BREAKING CHANGE - expected "major"`,
  );
}

// Step 2: the notes generator must render the notes with the writer it ships.
// This is the step that failed from 2026-10-10 to 2026-12-07: the preset's handlebars template
// called a helper the installed conventional-changelog-writer does not
// register, so rendering threw "Missing helper".
const { generateNotes } = await loadPlugin(
  "@semantic-release/release-notes-generator",
);
const notesConfig = pluginConfigFrom(
  releaserc,
  "@semantic-release/release-notes-generator",
);

let notes;
try {
  notes = await generateNotes(notesConfig, context);
} catch (error) {
  fail(
    "generateNotes threw - the release-notes-generator/preset/writer set is broken",
    error,
  );
}

// A render that silently drops sections is as broken as one that throws:
// assert the type sections and the commit subjects actually appear.
const mustContain = [
  "Features",
  "Bug Fixes",
  "requeue on a missing source",
  "add a RawObject output kind",
  "rename spec.output.key",
];
function assertNotes(rendered, origin) {
  for (const needle of mustContain) {
    if (!rendered?.includes(needle)) {
      fail(
        `${origin} are missing "${needle}" - the writer/preset pair renders incomplete notes\n--- rendered notes ---\n${rendered}`,
      );
    }
  }
}
assertNotes(notes, "rendered release notes");

console.log("OK: release tooling renders release notes");
console.log(`    analyzeCommits -> ${releaseType}`);
console.log(`    generateNotes  -> ${notes.length} chars, all sections present`);

// Step 3: a whole release, the way the semantic-release job runs it. Only the
// two ends are replaced: git rewrites https://github.com/ to a bare repository
// in a temporary directory, and GITHUB_API_URL points at an HTTP server in this
// process. GIT_ALLOW_PROTOCOL makes git refuse every transport but file://, so
// this run cannot push to the real repository whatever a plugin does.
const BADGE = ".github/badges/coverage.json";
const sandbox = mkdtempSync(join(tmpdir(), "verify-release-"));
process.on("exit", () => rmSync(sandbox, { recursive: true, force: true }));

const remote = join(sandbox, "remote", `${REPOSITORY}.git`);
const work = join(sandbox, "work");
const gitEnv = {
  PATH: process.env.PATH,
  HOME: sandbox,
  GIT_ALLOW_PROTOCOL: "file",
  GIT_CONFIG_GLOBAL: "/dev/null",
  GIT_CONFIG_SYSTEM: "/dev/null",
  GIT_CONFIG_COUNT: "1",
  GIT_CONFIG_KEY_0: `url.${pathToFileURL(join(sandbox, "remote")).href}/.insteadOf`,
  GIT_CONFIG_VALUE_0: "https://github.com/",
  GIT_AUTHOR_NAME: "verify-release-tooling",
  GIT_AUTHOR_EMAIL: "verify@example.invalid",
  GIT_COMMITTER_NAME: "verify-release-tooling",
  GIT_COMMITTER_EMAIL: "verify@example.invalid",
};
const git = (cwd, ...args) =>
  execFileSync("git", args, { cwd, env: gitEnv, encoding: "utf8" }).trim();

mkdirSync(remote, { recursive: true });
git(remote, "init", "--quiet", "--bare", "--initial-branch=main");
mkdirSync(join(work, dirname(BADGE)), { recursive: true });
writeFileSync(join(work, ".releaserc.json"), JSON.stringify(releaserc));
writeFileSync(join(work, BADGE), "{}\n");
git(work, "init", "--quiet", "--initial-branch=main");
git(work, "remote", "add", "origin", REPOSITORY_URL);
git(work, "add", ".releaserc.json", BADGE);
git(work, "commit", "--quiet", "--message=chore: initial commit");
git(work, "tag", "v1.0.0");
for (const { message } of COMMITS) {
  git(work, "commit", "--quiet", "--allow-empty", `--message=${message}`);
}
git(work, "push", "--quiet", "--tags", "origin", "main");
// The release job overwrites the badge with the one the coverage job measured;
// @semantic-release/git commits that change.
writeFileSync(join(work, BADGE), '{"message":"100%"}\n');
// Plugins and presets that are not found next to the core resolve from the cwd.
symlinkSync(
  fileURLToPath(new URL("../node_modules", import.meta.url)),
  join(work, "node_modules"),
);

const requests = [];
let published;
const api = createServer(async (request, response) => {
  let body = "";
  for await (const chunk of request) body += chunk;
  const route = `${request.method} ${request.url}`;
  requests.push(route);
  const reply = (status, data) => {
    response.writeHead(status, { "content-type": "application/json" });
    response.end(JSON.stringify(data));
  };
  if (route === `GET /repos/${REPOSITORY}`) {
    reply(200, {
      full_name: REPOSITORY,
      clone_url: REPOSITORY_URL,
      permissions: { push: true },
    });
  } else if (route === `POST /repos/${REPOSITORY}/releases`) {
    published = JSON.parse(body);
    reply(201, { id: 1, html_url: "https://example.invalid/release" });
  } else {
    reply(404, { message: "not implemented by verify-release-tooling" });
  }
});
await new Promise((resolve) => api.listen(0, "127.0.0.1", resolve));

let log = "";
const sink = () =>
  new Writable({
    write(chunk, _encoding, done) {
      log += chunk;
      done();
    },
  });
const failRelease = (message, cause) =>
  fail(
    `${message}\n--- API requests ---\n${requests.join("\n")}\n--- semantic-release log ---\n${log}`,
    cause,
  );

const { default: semanticRelease } = await import("semantic-release");
let result;
try {
  result = await semanticRelease(
    { ci: false, repositoryUrl: REPOSITORY_URL },
    {
      cwd: work,
      env: {
        ...gitEnv,
        GITHUB_TOKEN: "stand-in",
        GITHUB_API_URL: `http://127.0.0.1:${api.address().port}`,
      },
      stdout: sink(),
      stderr: sink(),
    },
  );
} catch (error) {
  failRelease("semantic-release threw - the release job would fail", error);
}
api.close();

if (result?.nextRelease?.version !== "2.0.0") {
  failRelease(
    `semantic-release released "${result?.nextRelease?.version}" - expected "2.0.0"`,
  );
}
if (published?.tag_name !== "v2.0.0") {
  failRelease(
    `@semantic-release/github published "${published?.tag_name}" - expected "v2.0.0"`,
  );
}
assertNotes(published.body, "notes of the published GitHub release");
if (git(remote, "tag", "--list", "v2.0.0") !== "v2.0.0") {
  failRelease("the tag v2.0.0 did not reach the remote");
}
const [subject, ...files] = git(
  remote, "show", "--format=%s", "--name-only", "main",
).split("\n").filter(Boolean);
if (subject !== "chore(release): 2.0.0 [skip ci]" || files.join() !== BADGE) {
  failRelease(
    `@semantic-release/git pushed "${subject}" with [${files}] - expected the release commit with [${BADGE}]`,
  );
}

console.log("OK: semantic-release publishes a release end to end");
console.log(`    git    -> ${subject}, tag v2.0.0`);
console.log(`    github -> release ${published.tag_name}, ${published.body.length} chars of notes`);
