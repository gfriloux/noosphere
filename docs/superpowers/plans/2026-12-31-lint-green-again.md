# Lint green again — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use **superpowers:executing-plans**. Native execution. Steps use checkbox (`- [ ]`) syntax.

**Goal:** `just lint` exits 0 on `main` again, and the question "should CI lint?" is answered in writing. Closes #22. **No release:** nothing a user can see changes.

**Spec:** issue #22. One finding, one line; no design document.

## Global Constraints

- **No behaviour change.** The fix touches a declaration keyword, not what the code does.
- **No new dependency, no workflow change.** Whether CI lints is decided on what exists.
- **Quickshell is not launched against the host session.** `just lint` runs in a sandbox (no network, no session bus, private `XDG_RUNTIME_DIR` and cache).
- **Language:** English. **Git:** branch `fix/lint-hoisted-var`, one PR, commits by the project's bot account.

---

### Task 1: The finding

**Files:** Modify `src/view/Noosphere.qml` (line 107).

`_perform()` declares `var tok` inside an `if` block and a callback captures it. `var` is function-scoped, so the declaration is hoisted out of the block it is written in; Qt 6.12's `qmllint` says so. The variable is assigned once and never reassigned, so `const` states what the code already did and scopes it to the block.

- [x] **Step 1: Watch the gate fail.** On `origin/main` @ `88bc5e6`, `just lint` (sandboxed) → **exit 1**, `Warning: src/view/Noosphere.qml:107:17: var declaration in block scope is hoisted to function scope`, 1 finding. This is the failing regression test `PROCEDURE_PLANS.md` §5 asks of a bug fix: the gate itself.
- [x] **Step 2: `var tok` → `const tok`.**
- [x] **Step 3: Watch it pass.** `just lint` → **exit 0**, `lint: 0 findings over 7 file(s), 5 import path(s)`.
- [x] **Step 4:** `nix develop --command just ci-hermetic` → **exit 0**, 118 passed / 0 failed.

### Task 2: Should CI lint?

**Files:** Modify `PROCEDURE_PLANS.md` §4.

- [x] **Step 1: Decide.** **No.** The recipe needs DankMaterialShell on `PATH` and starts Quickshell on every cold cache, which a runner always has. Making that work means a DMS dependency in the dev shell — which the v0.4.0 pass ruled out — and a Quickshell start in CI whose exit code is meaningless by the script's own account. That is a new dependency and a design decision, not a fix; it is not taken here.
- [x] **Step 2: Write down what the gap costs and what covers it.** The finding sat on `main` for five weeks because a Renovate lock bump is merged on a CI run that does not lint, and `pre-commit` only sees commits made locally. §4 now says so, names the check to run after a `flake.lock` merge, and notes that a cold cache starts Quickshell.

---

## Manual validation

**2026-12-31. Not run**, and Task 1 has no manual step to run: the poll's `get` effect was not exercised in a live widget. The claim that behaviour is unchanged rests on the language — `tok` is assigned once, read by one closure created in the same block, and nothing outside that block names it — and on `tests/tst_poll.qml`, which covers the driver that produces the token but not this QML line.

`just ci` as a whole was not run as one command: its lint leg ran in the sandbox, its other four legs through `just ci-hermetic`. Both exit 0.
