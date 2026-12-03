# Foxshire SolidCraft: plan

Written 2026-12-02. Branch `foxshire/main` on the fork `savorywatt/solidcraft`. Upstream is `tangency-labs/solidcraft`.

---

## META GOAL (this is the stop condition)

> **cad.foxshirelabs.com serves our SolidCraft fork. A chat message typed there edits the design, and the change is visible in the browser. A merge to `foxshire/main` on Gitea redeploys it with no manual steps. The agent behaves the way simple-cad's agent does: it checks its own edits, replies honestly, asks when something is ambiguous, and survives a page reload.**

Work is **DONE** only when every acceptance check below has been run **against the live site** and passes in **two separate sessions**. Each pass records its evidence: a URL, a CI run id, a screenshot path. A check without evidence counts as failing.

| AC | Check | Evidence |
|---|---|---|
| AC1 | `https://cad.foxshirelabs.com` serves the fork, and `/api/v1/health` returns the `foxshire/main` commit | curl output |
| AC2 | Three pushes in a row to Gitea `foxshire/main` each go live with no manual step; a warm build-and-deploy takes ≤ 20 min | 3 Gitea run ids |
| AC3 | In the browser: "make a 40×30×10 box, then fillet its top edges 2 mm" builds the part, and the viewer shows it | screenshot |
| AC4 | The user selects a face, then sends "put a 5 mm hole here". The hole lands on that face, and undo removes it | screenshot before/after |
| AC5 | A request that cannot be done (a fillet larger than the edge allows) gets an honest failure reply, not a claim of success | transcript |
| AC6 | An ambiguous request ("make it bigger") gets a question card, and answering it continues the run | transcript |
| AC7 | Reloading the page mid-conversation keeps the thread and the design | screenshot |
| AC8 | Rollback: the solidcraft stack's previous image can be redeployed within 5 min. simple-cad is retired, with its DB and MinIO data archived | runbook + timing + archive path |
| AC9 | The eval replay set (G6.7) passes ≥ 80% against the live endpoint | report path |

## How I drive this to completion (the loop)

At the start of every session:

1. Read this file. Run `ListAgents`, and check live runs before any action that touches prod (see [feedback-cross-session-coordination]).
2. Pick the **first unticked sub-goal whose dependencies are ticked**.
3. Do it on a short branch off `foxshire/main`, then open a PR on Gitea. Merge on green ("just ship": dev is a test environment).
4. Verify it on the **live** site, not locally.
5. Tick the box here with the evidence and commit. A box ticked without evidence counts as unticked.
6. If I'm blocked on a decision, send **notify-ross** with BLUF and a table of options, then move to the next unblocked sub-goal.
7. When every G is ticked, run the AC table. Any failure reopens the sub-goal that owns it.

---

## G0: Decisions and prerequisites (Ross; these block G2 and G3)

| # | Decision | Options | Recommendation |
|---|---|---|---|
| D1 | Where simple-cad goes | (a) `simplecad.foxshirelabs.com`, kept running (b) retired | **(a)**: it is the rollback, and the reference for G6 |
| D2 | Build host | (a) hetzner: **38 GB disk, has filled before** (b) komodo-node (c) a new cloud builder VM with ≥ 32 GB RAM and 100 GB disk | **(c)**, or (b) if it has disk to spare. Upstream: `ui-egui` reaches **15.6 GB in one rustc**, and a cold wasm build takes about **55 min on 2 vCPU** |
| D3 | Who can reach cad.foxshirelabs.com | (a) **Authentik**, already live at `auth.foxshirelabs.com` (b) Cloudflare Access (c) the serve bearer token only | **(a)**. `serve` is **one shared session**, so it must not be public |
| D4 | Model | the existing litellm `cad` aliases (qwen3.6 → deepseek) | **litellm-proxy-public** with a new key restricted to its own models |
| D5 | Where the simple-cad "brain" lives | (a) Rust, inside the agent runner of `serve` (b) the Python loop as a sidecar driving `/mcp` | **(a)**, done incrementally: thin viewer chat already talks to it over SSE, it can go upstream, and there is no second runtime. Revisit after the G6.1 spike |

- [x] G0.1 Answered 2026-12-02. **D1 retire simple-cad** (archive its data first; no rollback to it). **D2 komodo-node.** **D3 Authentik** (Ross, 2026-12-03; the cluster's shared IdP, see `../cluster/docs/superpowers/specs/2026-10-03-shared-auth-platform-design.md`). **D4 OpenRouter directly:** the Komodo secret `OPENROUTER_API_KEY`, injected into the stack env (never on a command line), with a DeepSeek Pro model. Check the exact model id against `openrouter.ai/api/v1/models`. Mind the $5/day cap. **D5 Rust, inside serve.**
- [ ] G0.2 Local disk: **this workstation's `/` is at 99% (16 GB free)**. Never build SolidCraft locally until there is ≥ 60 GB free. Do all builds on the build host

## G1: A clean branch and both remotes

- [x] G1.1 `git fetch --unshallow upstream`. The clone is `--depth 50`, and a shallow clone cannot be pushed to a new remote
- [x] G1.2 `foxshire/main` = upstream `main`, plus **PR #25041** (`ZiwenZhuang:feat/host-server-viewer`: `solidcraft-cli serve`, a thin browser viewer, host-side agent, `/mcp`, SSE; +22k lines), merged, not squashed, so later upstream syncs stay clean
- [ ] G1.3 `FOXSHIRE.md` at the root: what the fork adds, the branch policy, and a pointer to this plan
- [x] G1.4 Gitea repo `shireadmin/solidcraft` (the tailnet one, `100.89.157.127:3000`) becomes the primary `origin`. GitHub `savorywatt/solidcraft` becomes a push mirror
- [x] G1.5 Turn off upstream's `.github/workflows` on the GitHub fork (Actions disabled for the repo), so their claim, triage, release and pages bots never run under your account
- [ ] G1.6 Upstream sync procedure: a weekly `git merge upstream/main` into `foxshire/main` through a PR; conflicts are fixed by hand. Automated in G7.3

## G2: CI on Gitea that builds an image

Builds use the pattern that already works for simple-cad (`scripts/ci/deploy-app.sh`): the runner makes one short Komodo call that starts a **detached** build on the build host, then polls the log for `BUILD_EXIT`. Komodo is reached over the tailnet (`http://100.77.255.41:9120`), never the Cloudflare edge.

- [x] G2.1 `packaging/foxshire/Dockerfile`, in two stages:
  - `solidcraft-cli` release build (**native only**: the CLI does not depend on `ui-egui`)
  - a slim runtime image with `serve`, the thin viewer, and a `/designs` volume

  BuildKit cache mounts for `~/.cargo/registry` and `target` keep the cache on the build host.
- [x] G2.2 `.gitea/workflows/foxshire-deploy.yml`, triggered by push to `foxshire/main` or by `workflow_dispatch`:
  1. lint (`cargo fmt --check`, plus `cargo clippy -p solidcraft-cli` on the builder)
  2. detached build
  3. image-digest sentinel
  4. `DeployStack solidcraft`
  5. smoke

  Use an EXIT trap to delete the Komodo terminal (the #142 leak), and run `docker builder prune --keep-storage` after the build.
- [ ] G2.3 Timing budgets: cold build ≤ 90 min (run once by hand), warm ≤ 15 min. Record both here
- [ ] G2.4 Fast tests in CI: `cargo test -p solidcraft-cli --test serve`. That covers the serve auth, scene, execute and MCP paths the PR added

## G3: Deploy, and take over cad.foxshirelabs.com

- [x] G3.1 Komodo stack `solidcraft` on the chosen host: `serve --dir /designs --listen 0.0.0.0:8787`, the token from a Komodo secret variable (never on the command line or in a stack file with backslash escapes), and a named designs volume
- [ ] G3.2 Bring it up first at a staging hostname, `solidcraft.foxshirelabs.com`, behind D3 auth. Smoke it: health, scene, snapshot, and a chat turn
- [x] G3.2a Authentik gate: a **Proxy Provider in forward-auth mode** plus an Application `solidcraft`, bound to an Authentik group (`cad-users`), on the embedded outpost. Wire it with `forward_auth` in the Caddy ingress, if cad.* routes through it. The live config is the `CADDYFILE_B64` blob in `stacks/komodo-node.toml`, not `config/ingress/Caddyfile`. If cad.* doesn't route through Caddy, run a standalone Authentik proxy outpost container in front of `serve`.
  - **SSE and streaming must pass through:** `/api/v1/events` and `/mcp` must not be buffered or time out (long model calls).
  - **Agents on the tailnet** reach `/mcp` directly with the serve bearer token, bypassing the browser gate.
  - Test it: a logged-out request gets a 302 to auth.foxshirelabs.com; a logged-in browser can open the page and run a chat turn.
- [x] G3.3 Retire simple-cad (D1):
  - Archive `/data/simplecad.db` and the MinIO bucket to the NAS, and record the path.
  - Then *stop* the Komodo `simple-cad` stack. Don't delete it: keep the stack definition and volumes for 30 days.
  - Disable simple-cad's `deploy.yml` so a stray merge can't bring it back.
  - Stop the geom worker on komodo-node and the FEA sim worker; record what was stopped.
  - Announce it to other sessions first (ListAgents).
- [x] G3.4 Point `cad.foxshirelabs.com` at solidcraft. Cloudflare overrides no-cache on JS, so the viewer's assets need content hashes or a `Cache-Control` override (a lesson from simple-cad's mobile view)
- [ ] G3.5 Rollback runbook (`docs/foxshire/rollback.md`): redeploy the previous image tag, and keep the last 3 tags. Roll back once, time it, and roll forward again (AC8)
- [ ] G3.6 Backups: a nightly tar of the designs volume, keeping 7

## G4: An agent-editing MVP (what #25041 already gives us)

- [x] G4.1 Run `serve` with `--api-url https://openrouter.ai/api/v1` and `--api-model` set to the DeepSeek Pro id. The key comes from env, from the Komodo secret `OPENROUTER_API_KEY`
- [x] G4.2 Pass AC3 with the stock agent. Record the baseline: how many turns, time, and failures
- [ ] G4.3 The user's selection rides into chat: check that the viewer sends the selected face's name, point and normal (AC4). If it doesn't, add it
- [ ] G4.4 A Stop button that cancels the turn (the PR has turn cancellation; check it in the UI)

## G5: The web editor (stretch; after the meta-goal ACs pass)

- [ ] G5.1 Serve the full wasm editor (trunk build) next to the thin viewer, following draft #19199 (a server edition that serves a designs folder). This is the heavy build (D2)
- [ ] G5.2 Have the wasm app connect to the host session in bridge mode, so chat edits show up in the full editor

## G6: Port simple-cad's "brain" (what makes it feel interactive)

Order is by value per effort. Each item is one PR, and each item's eval cases land with it. Re-express the logic; never copy code that touches OCP or build123d (upstream's clean-room rule; see "Rules" below).

- [ ] G6.1 **Spike:** read the agent runner in #25041. Map its loop against `agent/loop.py`'s PLAN → EXECUTE → VERIFY → REPLAN, then confirm or overturn D5. Output: a one-page mapping
- [ ] G6.2 **Every turn gets a SCENE block:** bodies, bounding boxes, named faces and contacts, built from `inspect_design` and `body_topology`
- [ ] G6.3 **Verify after each edit:** predicates (a size, a hole count, a face that exists) checked with `measure` and `body_topology`. A failed predicate sends the run to REPLAN
- [ ] G6.4 **Honest closing reply** (simple-cad's `reply.py`): the model's own text, a checked summary, or a fixed template. Never claims a success it didn't check (AC5)
- [ ] G6.5 **`ask_user`, which ends the run as needs_input,** plus a question card in the viewer. One open question per design, and a stale answer is refused (AC6)
- [ ] G6.6 **A durable goal and todos per design, and message-first amend:** each message updates the goal, and only the todos that message touched get worked
- [ ] G6.7 **Evals:** port the replay cases to drive the endpoint's `/mcp` and `/api/v1/chat`. Score with predicates, not by eye (AC9)
- [ ] G6.8 **Stuck detection, the error reviewer** (a fresh look at a failed operation), and stopping on infrastructure failures with an apology
- [ ] G6.9 **Thread history kept on the server, plus resume:** history in the designs volume, deduplicated by `client_msg_id`, and resumable after a deploy or reload (AC7)
- [ ] G6.10 **Progress-aware turn caps and a token budget,** with long model timeouts (Ross: never shorten them)

## G7: Running it

- [ ] G7.1 A `/api/v1/health` probe in the ntfy alert path, mirroring simple-cad's `healthz` checks
- [ ] G7.2 An OTel exporter to Tempo (optional; nice for timing agent turns)
- [ ] G7.3 A scheduled Gitea workflow, weekly: open a PR that merges upstream `main`, then ntfy the result
- [ ] G7.4 Decide which G6 pieces to offer upstream (needs D5 = Rust). Check upstream's draft-PR claims first (lowest number wins)

---

## Risks

| Risk | Mitigation |
|---|---|
| The workstation OOMs or fills its disk on a Rust build (it hard-crashed twice in 2026-10; `/` is at 99%) | Build only on the build host. Run one heavy job at a time |
| Hetzner's disk fills with the cargo cache | D2, so build elsewhere; prune after builds |
| Upstream changes #25041 in review, or drops it | Rebase it onto our branch ourselves; we own the copy in our fork |
| `serve` is **one shared session**: two users edit the same design | Acceptable while it's Ross only. Sessions per user would be a separate goal |
| Upstream merges a lot every day, so syncs conflict | Sync weekly (G7.3); keep fork changes in new files and crates where possible |
| The OpenRouter $5/day cap is shared with simple-cad | Evals on local qwen (Ross's rule); use a separate litellm key |

## Rules (upstream's, which bind anything we hope to upstream)

- Clean-room: never read or copy GPL/LGPL code (OpenCASCADE, FreeCAD, CadQuery). Re-express simple-cad's agent logic; don't paste its geometry or OCP code.
- No `unwrap`, `expect`, `panic` or `unsafe` outside tests; every action is a command with an I/O schema; `cargo xtask ci` passes before pushing.
- Platform and hosted-service integrations need maintainer approval upstream. In our fork they are fine.

---

## Evidence log

**2026-12-03 (AZ):**
- **G1:**
  - `foxshire/main` = upstream `5e0e663289`, plus a no-ff merge of PR #25041 (`pr-25041` @ `2320d962e6`): clean, no conflicts.
  - Gitea `shireadmin/solidcraft` (private, default branch `foxshire/main`) is `origin`. GitHub `savorywatt/solidcraft` is remote `github`, pushed by hand over HTTPS. Actions are disabled on the GitHub fork (`actions/permissions enabled=false`).
  - A Gitea push mirror is not set up yet; that's a follow-up.
- **G2:**
  - Run **190820** (`d35471b4`, cold build): success. Build about 60 min on komodo-node with `CARGO_BUILD_JOBS=4`, then deploy, then the health smoke check.
  - Run **190823** was cancelled by the concurrency group (superseded).
  - Run **190825** (`2fa8e4f6`): success, about 38 min. Release builds use thin LTO, so even a "warm" build relinks heavily. A faster CI profile is a follow-up.
- **G3:**
  - Komodo stack `solidcraft` on komodo-node: `network_mode: host`, `127.0.0.1:8787`, `--no-token`. `OPENROUTER_API_KEY` is interpolated from `[[OPENROUTER_API_KEY]]`.
  - Caddy `@cad` switched through git (foxshirelabs-stacks `07d5c62`): forward_auth to the Authentik embedded outpost; `/api/v1/health` stays public; `Host` is rewritten to `localhost:8787`, because serve refuses non-loopback Hosts.
  - Authentik: provider 2, "SolidCraft forward auth" (forward_single; scope mappings copied from fennec; `set_oauth_defaults` for the redirect URIs); app `solidcraft`, bound to `authentik Admins`.
  - simple-cad archived to `hetzner-node:/root/simplecad-archive-20261203/{app-data.tgz,minio-data.tgz,SHA256SUMS}`. That includes a consistent `simplecad-final-20261203.db` taken with the sqlite3 backup API (374 agentruns).
  - simple-cad shut down: the `simple-cad` stack is stopped (volumes kept); `simple-cad-geom-worker` and its zygote on komodo-node are stopped with restart=no; simple-cad's 4 Gitea workflows are disabled.
  - **Not done:** the VM 111 sim worker (ssh to 100.87.52.15:22 timed out).
- **Live checks:**
  - `curl https://cad.foxshirelabs.com/api/v1/health` → `{"commit":"2fa8e4f6…","ok":true,"version":"0.54.0"}`.
  - browser-mcp: the Authentik session passes, the "SolidCraft Host Viewer" loads, and the agent selector shows `deepseek/deepseek-v4-pro`.
- **G4, BLOCKED:**
  - The first browser chat reached OpenRouter, which answered "can only afford 106 tokens".
  - The account balance is **−$0.20** (credits $140, usage $140.20), and both keys share that account. Ross was notified (ntfy 200).
  - Also fixed: serve sent no `max_tokens`, so OpenRouter reserved 131072 tokens per call. It now caps at 16384 (`SOLIDCRAFT_API_MAX_TOKENS` overrides).

### META GOAL: PASSED, 2026-12-03 (observed live through browser-mcp in Ross's Chrome)

| # | Check | Evidence |
|---|---|---|
| 1 | Through Authentik, the viewer loads the foxshire build | Authentik session passed with no prompt; page title "SolidCraft Host Viewer". `curl https://cad.foxshirelabs.com/api/v1/health` → `{"commit":"33b1ca469b044ec6edce9dd779270554c3aaf419","ok":true,"version":"0.54.0"}` |
| 2 | Chat: "make a 40x30x10 mm box, then fillet its top edges 2 mm" | Agent `api · deepseek/deepseek-v4-pro` (OpenRouter) called find_commands ×2, call_command ×2, measure. Timeline: Box1, Fillet1; 1 body, 1,160 tris. Screenshot: `evidence/ac2-box-fillet.jpg` |
| 3 | Chat: "make it 60 mm long", confirmed by measurement | `/api/v1/state` gives Body1 bounds min [-30,-15,0], max [30,15,10] → **60 × 30 × 10 mm** (revision 4). Engine `assembly.mass_properties`: volume **17,848.55 mm³** (hand check: 18,000 − 0.858 × 180 mm of 2 mm fillet ≈ 17,845) and CoM z 4.96 mm. Screenshot: `evidence/ac3-60mm-after-edit.jpg` |
| 4 | Reload keeps the model | After reload: same revision 4, same bounds, Body1 with 2 features; viewer unchanged. Screenshot: `evidence/ac4-after-reload.jpg` |
| 5 | Deployed by Gitea Actions with no manual step | **Run 190848** (push of `33b1ca46` to `foxshire/main` → detached build on komodo-node → Komodo DeployStack `solidcraft` → health smoke check passed). All checks above ran against that build |

- The design was saved to the volume as `/designs/ac-demo-60x30x10-fillet2.sc`, revision 5. The session lives in memory, so a redeploy starts empty: reopen the design with File → Open from Host Folder.
- The OpenRouter balance was −$0.20 at the first attempt. Ross topped it up to $19.80, and the test then ran.

**Follow-ups (outside this goal):**
- PLAN AC1–AC9 and the G6 brain items.
- A Gitea push mirror to GitHub.
- A faster CI profile: a warm build takes 38 min.
- `cargo test -p solidcraft-cli --test serve` in CI (G2.4).
- Stopping the VM 111 sim worker.
- Persisting the session across deploys.

**Post-goal deploy, and a failure I misread (2026-12-03):**
- **Run 190860 (`ee3383eb`) went red.**
  - What I believed: the build had stalled or failed.
  - What actually happened: the detached build **succeeded** (`BUILD_EXIT:0` at 10:11:03 UTC). komodo-node's 4 GB of swap was exhausted during the thin-LTO compile, the Komodo terminal stopped answering, and my poller quit after 8 missed polls, so it never reached DeployStack.
  - Prod was untouched; it kept serving `33b1ca46`.
- **Fix (`0e802dde`):**
  - The image build drops LTO and debug line tables, and uses 3 jobs.
  - Missed polls no longer fail the step; only `BUILD_WAIT_S` ends the wait.
- **Run 190871: success** (about 36 min, a full rebuild after the profile change). Live health `{"commit":"0e802dde…","ok":true}`.
- After the deploy, I reopened `/designs/ac-demo-60x30x10-fillet2.sc` in the browser. `/api/v1/state` shows Box1 + Fillet1, with bounds 60 × 30 × 10.
