.pragma library
.import "../query/queries.js" as Queries
.import "closure.js" as Model

// The closure-preview driver, as a pure state machine.
//
// It used to live inside src/view/Closure.qml, where nothing could test it, for the reason
// poll.js already names: a QML file importing Quickshell.Io cannot be loaded by
// qmltestrunner, and under the quickshell binary QtTest's assertions do not fail anything.
//
// The chain it drives: (hostname when no host is configured) → nix build …#toplevel
// --print-out-paths → nvd diff /run/current-system <toplevel> → parseNvdDiff.
//
// Here there is no QML, no process and no I/O. Each entry point takes what a `Process`
// reported, moves `st.status`, and returns an **effect** for its caller to perform:
//
//   { kind: "run", step, command }   start the process of that step ("resolve" | "build" |
//                                    "diff") with this argv
//   { kind: "ready", diff }          publish the parsed closure model
//   { kind: "fail", cause, detail, status }
//                                    show the cause, keep the last known diff. A cause is a
//                                    CODE, never a sentence — the service turns it into
//                                    words, which is what keeps the wording translatable.
//                                    `status` is the exit code when the cause names one;
//                                    `detail` is the last stderr line of a failed build
//   { kind: "noop" }                 nothing happened; the caller does nothing
//
// `st.status` is the service's public status: idle | resolving | building | diffing |
// ready | error. The caller mirrors it after every effect that is not a noop.
//
// Behaviour carried over unchanged from the QML it replaces, quirks included:
//
//   * An `exited` report only fails the preview while the driver is still in the step that
//     process belongs to. Once a step's stdout has moved the chain on, its exit code is
//     stale and changes nothing.
//   * The stdout reports carry no such guard — they never did. Quickshell does not promise
//     an order between a process's `exited` and its streams finishing, so a failing step
//     may report in either order; the tests pin that both orders end the same way.
//   * The build's error message is read from whatever stderr had arrived when `exited` was
//     reported. If stderr finishes later, the generic cause stands.

function create() {
    return {
        status: "idle",
        host: "",   // nixosConfigurations key, configured or resolved through `hostname`
        target: "", // store path of the built toplevel
        stderr: ""  // the last non-blank error output of this preview (best-effort)
    };
}

// Is a preview in flight? Takes the status rather than the state, so the service can bind
// its own `busy` property to the same definition.
function busy(status) {
    return status === "resolving" || status === "building" || status === "diffing";
}

// ---- Public: entry points ---------------------------------------------------------------

// `cfg` = { flakePath, host, overrides }, read by the caller at call time.
//
// Triggers a fresh preview. Nothing happens without a flake path, nor while a preview is
// already running: the build is heavy, and one at a time is the contract.
function preview(st, cfg) {
    if (!cfg || !cfg.flakePath || busy(st.status))
        return _noop();
    st.stderr = "";
    st.host = cfg.host || "";
    if (st.host.length > 0)
        return _build(st, cfg);
    st.status = "resolving";
    return {
        kind: "run",
        step: "resolve",
        command: Queries.hostnameArgv()
    };
}

// `hostname` finished writing. `cfg` again, because this is where the build's argv is made.
function onHostStdout(st, text, cfg) {
    st.host = (text || "").trim();
    if (st.host.length > 0)
        return _build(st, cfg);
    return _fail(st, "hostname-not-found", "", 0);
}

function onHostExited(st, code) {
    if (code !== 0 && st.status === "resolving")
        return _fail(st, "hostname-failed", "", code);
    return _noop();
}

// `nix build` finished writing. --print-out-paths can print several lines; the toplevel is
// the last one. Blank output is a failed build, and `exited` is what reports it.
function onBuildStdout(st, text) {
    var out = (text || "").trim();
    if (!out)
        return _noop();
    var lines = out.split("\n");
    st.target = lines[lines.length - 1].trim();
    st.status = "diffing";
    return {
        kind: "run",
        step: "diff",
        command: ["nvd"].concat(Queries.nvdDiff("/run/current-system", st.target))
    };
}

function onBuildExited(st, code) {
    if (code !== 0 && st.status === "building")
        return _fail(st, "build-failed", _lastLine(st.stderr), code);
    return _noop();
}

// `nvd diff` finished writing. An empty diff still prints its two header lines, so no
// output at all means nvd did not run to the end.
function onDiffStdout(st, text) {
    if (!text || !text.trim())
        return _fail(st, "nvd-no-output", "", 0);
    st.status = "ready";
    return {
        kind: "ready",
        diff: Model.parseNvdDiff(text)
    };
}

function onDiffExited(st, code) {
    if (code !== 0 && st.status === "diffing")
        return _fail(st, "nvd-failed", "", code);
    return _noop();
}

// Error output of the build or of nvd. Blank output never erases what an earlier stream
// left. Returns no effect: stderr alone decides nothing.
function onStderr(st, text) {
    var s = (text || "").trim();
    if (s)
        st.stderr = s;
}

// ---- Internals --------------------------------------------------------------------------

function _noop() {
    return {
        kind: "noop"
    };
}

function _build(st, cfg) {
    st.status = "building";
    return {
        kind: "run",
        step: "build",
        command: ["nix"].concat(Queries.buildToplevel(cfg.flakePath, st.host, cfg.overrides))
    };
}

function _fail(st, cause, detail, status) {
    st.status = "error";
    return {
        kind: "fail",
        cause: cause,
        detail: detail,
        status: status
    };
}

// The last line of an error output — usually the most telling one. "" when there is none.
function _lastLine(text) {
    var s = (text || "").trim();
    if (!s)
        return "";
    var lines = s.split("\n");
    return lines[lines.length - 1].trim();
}
