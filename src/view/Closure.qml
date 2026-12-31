// Closure-diff service (v0.2.0): on explicit request, builds the flake's NixOS
// configuration toplevel (WITHOUT activating it) then runs `nvd diff` against the current
// generation. Read-only in DESIGN's sense: it builds and downloads derivations, it never
// activates. Never automatic — no timer, triggered only by the view through preview().
//
// This file decides nothing: the chain's state machine lives in
// `src/model/closureDriver.js`, pure and tested by `tests/tst_closureDriver.qml`. What
// remains here is the I/O the driver cannot carry — the three `Process` objects — plus
// publishing the result and wording a failure. The driver returns an **effect** (`run` /
// `ready` / `fail` / `noop`) and `_perform()` executes it. Same split, for the same reason,
// as `Noosphere.qml` and `poll.js`: a QML file importing `Quickshell.Io` cannot be loaded
// by `qmltestrunner`.
//
// Best-effort: any failure sets the status to error and keeps the last known diff.
import QtQuick
import Quickshell.Io
import qs.Common
import "../model/closureDriver.js" as Driver

QtObject {
    id: root

    // --- Config, injected by the widget ---
    property string flakePath: ""
    property string host: "" // nixosConfigurations key; empty → resolved through `hostname`
    // Inputs that are behind, to point at their upstream (--override-input): a list of
    // { name, ref }. Empty → build the lock as it stands. Non-empty → an update preview,
    // without writing the lock.
    property var overrides: []

    // --- Output ---
    // idle | resolving | building | diffing | ready | error
    property string status: "idle"
    property var diff: null // parseNvdDiff model (null until a preview has run)
    property string errorMessage: ""

    readonly property bool configured: flakePath.length > 0
    readonly property bool busy: Driver.busy(root.status)

    // --- Internal ---
    property var _st: Driver.create() // the driver's state (src/model/closureDriver.js)

    // What the driver needs of the configuration, read at the moment it asks.
    function _cfg() {
        return {
            "flakePath": root.flakePath,
            "host": root.host,
            "overrides": root.overrides
        };
    }

    // Triggers a fresh preview (build + diff). The view's only entry point.
    function preview() {
        var eff = Driver.preview(root._st, root._cfg());
        if (eff.kind === "noop")
            return;
        root.errorMessage = "";
        root._perform(eff);
    }

    // Performs an effect returned by the driver. The only place a driver decision becomes
    // an action.
    function _perform(eff) {
        if (!eff || eff.kind === "noop")
            return;
        if (eff.kind === "run") {
            root.status = root._st.status;
            root._start(eff.step === "resolve" ? hostProc : (eff.step === "build" ? buildProc : nvdProc), eff.command);
            return;
        }
        if (eff.kind === "ready") {
            root.diff = eff.diff;
            root.status = root._st.status;
            return;
        }
        if (eff.kind === "fail") {
            root.status = root._st.status;
            root.errorMessage = root._message(eff);
            return;
        }
    }

    function _start(proc, command) {
        proc.command = command;
        proc.running = true;
    }

    // A failure's cause code → the sentence the card shows. Wording only: which cause it is
    // was decided by the driver.
    function _message(eff) {
        if (eff.cause === "hostname-not-found")
            return I18n.trFor("noosphere", "hostname not found");
        if (eff.cause === "hostname-failed")
            return I18n.trFor("noosphere", "hostname resolution failed (code %1)").arg(eff.status);
        if (eff.cause === "nvd-failed")
            return I18n.trFor("noosphere", "nvd diff failed (code %1)").arg(eff.status);
        if (eff.cause === "nvd-no-output")
            return I18n.trFor("noosphere", "nvd produced no output");
        // build-failed: the last stderr line, usually the most telling one; otherwise a
        // generic message.
        if (eff.detail)
            return eff.detail;
        return I18n.trFor("noosphere", "toplevel build failed (check the flake and the hostname)");
    }

    // Best-effort resolution of the current host.
    property Process hostProc: Process {
        running: false
        stdout: StdioCollector {
            onStreamFinished: root._perform(Driver.onHostStdout(root._st, text, root._cfg()))
        }
        // qmllint disable signal-handler-parameters
        // `exited(int, QProcess::ExitStatus)`: the second parameter is a C++ enum Quickshell
        // does not register for QML, so qmllint cannot resolve it and warns on every such
        // handler. Nothing in this repository can fix that. The same pair guards the two
        // other `onExited` handlers below. Remove all three once Quickshell exposes
        // ExitStatus in its qmltypes.
        onExited: code => root._perform(Driver.onHostExited(root._st, code))
        // qmllint enable signal-handler-parameters
    }

    // Stage 1: nix build of the toplevel, without activating it.
    property Process buildProc: Process {
        running: false
        stdout: StdioCollector {
            onStreamFinished: root._perform(Driver.onBuildStdout(root._st, text))
        }
        stderr: StdioCollector {
            onStreamFinished: Driver.onStderr(root._st, text)
        }
        // qmllint disable signal-handler-parameters
        onExited: code => root._perform(Driver.onBuildExited(root._st, code))
        // qmllint enable signal-handler-parameters
    }

    // Stage 2: nvd diff → parse.
    property Process nvdProc: Process {
        running: false
        stdout: StdioCollector {
            onStreamFinished: root._perform(Driver.onDiffStdout(root._st, text))
        }
        stderr: StdioCollector {
            onStreamFinished: Driver.onStderr(root._st, text)
        }
        // qmllint disable signal-handler-parameters
        onExited: code => root._perform(Driver.onDiffExited(root._st, code))
        // qmllint enable signal-handler-parameters
    }
}
