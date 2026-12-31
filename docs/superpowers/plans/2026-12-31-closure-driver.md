# The closure driver — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use **superpowers:executing-plans** to implement this plan task-by-task — native execution, this repository's default (`PROCEDURE_PLANS.md` §1). Steps use checkbox (`- [x]`) syntax.

**Goal:** Move the closure preview's decision logic out of `src/view/Closure.qml` into a pure, tested `src/model/closureDriver.js`, the way v0.4.0 moved the poll driver into `src/model/poll.js`. Closes #19. **No release:** nothing a user can see changes, so no version is bumped.

**Architecture:** One movement. `Closure.qml` today holds the chain's state machine (`idle → resolving → building → diffing → ready | error`), the parsing of `nix build --print-out-paths`, the choice of a build's error line, and three hand-written "only fail while still in this step" guards — all inline, all untested, because `qmltestrunner` cannot load a file that imports `Quickshell.Io`. The driver takes what a `Process` reported and returns an **effect** (`run` / `ready` / `fail` / `noop`); the service keeps the three `Process` objects, performs effects, and words a failure.

**Tech Stack:** QML / Qt Quick 6.12, Quickshell 0.3, plain `.pragma library` JavaScript, `qmltestrunner`, `just`, Nix dev shell.

**Spec:** issue #19 is the spec — it names the module, the scenarios and the acceptance criteria, and the design is the one `docs/superpowers/specs/2026-10-18-issues-pass-design.md` already settled for `poll.js`. No separate design document: writing one would restate both.

**Execution method:** native.

## Global Constraints

- **Behaviour-preserving, quirks included.** Same statuses, same argv, same messages, in the same circumstances. Where the QML was lenient — its stdout handlers carry no status guard — the driver is exactly as lenient. Tightening that is a behaviour change and would need its own issue.
- **`src/model/closureDriver.js` imports nothing from Quickshell**, or the new suite stops loading.
- **Every existing golden stays byte-identical.** `parseNvdDiff` is called, not changed.
- **The driver returns cause codes, never sentences.** The five `I18n.trFor("noosphere", …)` literals stay in `Closure.qml`, unchanged, so `translations/fr.json` does not move and `just check-translations` keeps counting 75 strings.
- **The driver's tests are inline assertions, not goldens**; the one model they publish is compared against the existing `tests/golden/nvd-changes.json`.
- **`Closure`'s public surface does not move:** `flakePath`, `host`, `overrides`, `status`, `diff`, `errorMessage`, `configured`, `busy`, `preview()`. `ClosureCard.qml` is not touched.
- **Language:** English. **Nix:** `nix develop --command …`.
- **Git:** branch `refactor/closure-driver`, one PR, CI green before the merge. Commits are made by the project's bot account, which is not the identity `PROCEDURE_PLANS.md` §3 describes; the trailer names the model that wrote them.
- **Quickshell is not launched on the host.** This plan is executed on the owner's desktop while it is in use. `just lint` starts Quickshell on a copy of the DMS shell root whenever its cache is cold, so it runs only inside a sandbox with no session bus, no network and a private `XDG_RUNTIME_DIR`.

## Review Focus

1. **Process reports arrive in no promised order.** A failing step emits `exited` and a finished (empty) stdout stream; either may come first. The final status and cause must be the same both ways — as they are today. → Task 2, Step 1 (`*_eitherOrder`).
2. **A stale exit code failing a preview that has moved on.** `nix build` printing its path and *then* reporting a non-zero exit must not turn a `diffing` preview into an error. → Task 2, Step 1 (`*_staleExit`, `test_exits_outsideTheirStep`).
3. **The configuration is read when the argv is made, not when the preview starts.** Today `_build()` reads `flakePath` and `overrides` after `hostname` has answered. The driver is handed the configuration again at that point rather than keeping a snapshot. → Task 2, Step 3.
4. **A suite that passes on a broken driver.** → Task 2, Step 5 (mutations).

---

### Task 1: Phase-0 audit

- [x] **Step 1:** on `origin/main`, `nix develop --command just ci-hermetic`; record the result under `## Phase 0`.
- [x] **Step 2:** `just lint` in the sandbox; record the figure.

### Task 2: The closure driver becomes a pure tested module

**Files:**
- Create: `src/model/closureDriver.js`
- Create: `tests/tst_closureDriver.qml`
- Modify: `src/view/Closure.qml` (the decisions leave; the three `Process` objects stay)
- Modify: `DESIGN.md` (Implementation listing), `README.md` (code structure), `PROCEDURE_PLANS.md` §6 (the sentence saying these drivers have no coverage)

**Interfaces** — `src/model/closureDriver.js`, `.pragma library`:

| Function | Returns |
|---|---|
| `create()` | a driver state `st`: `{ status, host, target, stderr }` |
| `busy(status)` | whether a preview is in flight |
| `preview(st, cfg)` | an effect; `cfg` is `{ flakePath, host, overrides }` |
| `onHostStdout(st, text, cfg)` / `onHostExited(st, code)` | an effect |
| `onBuildStdout(st, text)` / `onBuildExited(st, code)` | an effect |
| `onDiffStdout(st, text)` / `onDiffExited(st, code)` | an effect |
| `onStderr(st, text)` | nothing |

Effects: `{ kind: "run", step: "resolve" | "build" | "diff", command }`, `{ kind: "ready", diff }`, `{ kind: "fail", cause, detail, status }`, `{ kind: "noop" }`. Causes: `hostname-not-found`, `hostname-failed`, `build-failed`, `nvd-failed`, `nvd-no-output`.

- [x] **Step 1: Write `tests/tst_closureDriver.qml`.** At least the scenarios #19 lists: build → diff → ready; a build failure naming the last stderr line; a build failure with no stderr; blank build stdout; a failing nvd; nvd with no output; a stale exit ignored once the chain has moved past its step. Plus: multi-line `--print-out-paths` takes the last line; `preview()` refused while busy or unconfigured; a new preview forgets the previous stderr; both report orders of a failing step.
- [x] **Step 2: Write `src/model/closureDriver.js`** until the suite passes.
- [x] **Step 3: Reduce `src/view/Closure.qml` to wiring**: `preview()`, `_perform(eff)`, the cause → sentence mapping, three `Process` objects whose handlers each make one driver call.
- [x] **Step 4: Gates.** `nix develop --command just ci-hermetic` → exit 0; `just lint` in the sandbox → no finding in `Closure.qml`; `git diff --name-only origin/main...HEAD | grep -E 'tests/(golden|fixtures)/|translations/'` → empty.
- [x] **Step 5: Mutations.** Break the driver one rule at a time (first line instead of last; each of the three exit guards removed; blank nvd output accepted; first stderr line; `busy` forgetting a status; stderr kept across previews; blank stderr erasing; unconfigured preview allowed) and watch the suite fail each time. A mutation that survives is a missing test.
- [x] **Step 6: Read the diff of `Closure.qml` against the old file, handler by handler**, for the order in which `status`, `diff` and `errorMessage` are assigned — `ClosureCard` binds to all three.

**Manual verification, written before the code** (`PROCEDURE_PLANS.md` §6 — the wiring is `view`): in the cockpit, on a flake with at least one input behind, *preview the update* shows « resolving host… » (when no host is configured), then « building the updated config (without activating)… », then « computing the closure diff… », then the summary row and the console block. With a host that is not a `nixosConfigurations` key, the card turns red and shows the last line `nix` printed. *retry* starts again from the first step.

- [ ] **Step 7: Run the manual verification** — or record under `## Manual validation` that it was not run, and why.

---

## Manual validation

**2026-12-31. Not run.** Step 7's box stays open: the widget was not started, at all. This
plan was executed by an agent on the owner's desktop while it was in use, and a Quickshell
instance loading the plugin talks to the session. So everything below is what the gates and
a reading of the diff establish, and nothing more.

### What is established

- **The decisions**, by `tests/tst_closureDriver.qml`: 33 test functions over the driver,
  four of them data-driven, every scenario #19 lists among them.
- **That the suite bites.** Ten mutations of `closureDriver.js`, one rule each, and each one
  fails at least one test: the toplevel taken from the first line instead of the last; the
  `building`, `diffing` and `resolving` exit guards removed, one at a time; blank nvd output
  accepted; the first stderr line instead of the last; `busy` forgetting `diffing`; stderr
  kept across previews; a blank stderr erasing an earlier one; an unconfigured preview
  allowed.
- **The published diff is the golden one**: `test_full_buildDiffReady` compares the `ready`
  effect against `tests/golden/nvd-changes.json`.
- **`Closure.qml` parses and resolves**: `qmlformat` accepts it and `qmllint`, with every
  import resolved, reports nothing in it.

### What is not

| Not exercised | Why |
|---|---|
| The wiring itself — that each `Process` handler calls the entry point it should, and that `_perform` starts the right process | Only a running Quickshell can show it. It was read handler by handler against the old file (Step 6); it was not executed. |
| The cockpit's closure card, any state | Not started, see above. `ClosureCard.qml` is untouched and `Closure`'s public properties are the same nine. |
| A real `hostname`, `nix build` or `nvd diff` | Same. |
| `just bless` | No fixture or golden touched. |

### Gates

- `nix develop --command just ci-hermetic` → **exit 0**. **118 tests**, 0 failed (80
  pre-existing + 38 from the new suite).
- `just lint`, sandboxed → **exit 1, 1 finding**, the one phase 0 found on `main`
  (`Noosphere.qml:107`). **Nothing in `Closure.qml`.** A first draft of `_perform` did add a
  second finding of the same class; it was removed before the commit.
- `git diff --name-only origin/main...HEAD | grep -E 'tests/(golden|fixtures)/|translations/'`
  → empty. No golden, fixture or translation moved; `check-translations` still counts 75
  source strings.

---

## Phase 0

**Phase 0 (2026-12-31, `origin/main` @ `04f3195`):** `nix develop --command just ci-hermetic` → **exit 0**, 80 passed / 0 failed. Working tree clean.

`just lint`, sandboxed: **1 finding, exit 1** —
`Warning: src/view/Noosphere.qml:107:17: var declaration in block scope is hoisted to function scope`.
`main` is therefore red on the lint gate before this work starts, and `just ci` with it. The
file has not changed since v0.5.0, so the finding came with a toolchain bump (the dev shell is
now on Qt 6.12), not with a commit to `src/`. It is outside this plan — `Noosphere.qml` is not
touched here — and is reported to be tracked on its own.
