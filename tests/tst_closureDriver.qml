// Scenario tests for the pure closure-preview driver (src/model/closureDriver.js).
//
// Inline assertions, not goldens, for the reason tst_poll.qml gives: the driver is a state
// machine, and a golden per scenario would freeze an execution trace. The one model these
// scenarios publish — the parsed diff — is compared against the golden that already covers
// parseNvdDiff, so it is not specified twice.
//
// Everything here runs under qmltestrunner, which is only possible because
// closureDriver.js imports nothing from Quickshell.
import QtQuick
import QtTest
import "../src/model/closureDriver.js" as Driver
import "lib/golden.js" as Golden

TestCase {
    name: "closureDriver"

    readonly property string nvdText: Golden.readJson(Qt.resolvedUrl("fixtures/nvd-changes.json")).text
    readonly property var nvdGolden: Golden.readJson(Qt.resolvedUrl("golden/nvd-changes.json"))

    readonly property string toplevel: "/nix/store/abc-nixos-system-forge-26.11"
    readonly property var buildArgv: ["nix", "build", "/etc/nixos#nixosConfigurations.forge.config.system.build.toplevel", "--no-link", "--print-out-paths"]

    function eq(actual, expected) {
        compare(JSON.stringify(actual), JSON.stringify(expected));
    }

    function cfg(host, overrides) {
        return {
            "flakePath": "/etc/nixos",
            "host": host,
            "overrides": overrides || []
        };
    }

    // A driver that has just been asked to build `forge`.
    function building() {
        var s = Driver.create();
        Driver.preview(s, cfg("forge"));
        return s;
    }

    // A driver whose build succeeded and which now waits for nvd.
    function diffing() {
        var s = building();
        Driver.onBuildStdout(s, toplevel + "\n");
        return s;
    }

    // ---- preview ----

    function test_create_idle() {
        var s = Driver.create();
        compare(s.status, "idle");
        compare(Driver.busy(s.status), false);
    }

    function test_preview_unconfigured() {
        var s = Driver.create();
        compare(Driver.preview(s, cfg("forge", [])).kind, "run");
        s = Driver.create();
        var eff = Driver.preview(s, {
            "flakePath": "",
            "host": "forge",
            "overrides": []
        });
        compare(eff.kind, "noop");
        compare(s.status, "idle");
    }

    // A configured host skips the hostname step.
    function test_preview_withHost() {
        var s = Driver.create();
        var eff = Driver.preview(s, cfg("forge"));
        compare(eff.kind, "run");
        compare(eff.step, "build");
        eq(eff.command, buildArgv);
        compare(s.status, "building");
        compare(Driver.busy(s.status), true);
    }

    // The inputs that are behind reach the build as --override-input, each one argv element.
    function test_preview_overrides() {
        var s = Driver.create();
        var eff = Driver.preview(s, cfg("forge", [
            {
                "name": "nixpkgs",
                "ref": "github:nixos/nixpkgs/nixos-unstable"
            }
        ]));
        eq(eff.command, buildArgv.concat(["--refresh", "--override-input", "nixpkgs", "github:nixos/nixpkgs/nixos-unstable"]));
    }

    function test_preview_withoutHost() {
        var s = Driver.create();
        var eff = Driver.preview(s, cfg(""));
        compare(eff.kind, "run");
        compare(eff.step, "resolve");
        eq(eff.command, ["hostname"]);
        compare(s.status, "resolving");
        compare(Driver.busy(s.status), true);
    }

    // One preview at a time: asking again mid-chain starts nothing and moves nothing.
    function test_preview_whileBusy_data() {
        return [
            {
                "tag": "resolving",
                "status": "resolving"
            },
            {
                "tag": "building",
                "status": "building"
            },
            {
                "tag": "diffing",
                "status": "diffing"
            }
        ];
    }
    function test_preview_whileBusy(data) {
        var s = Driver.create();
        s.status = data.status;
        s.stderr = "kept";
        compare(Driver.preview(s, cfg("forge")).kind, "noop");
        compare(s.status, data.status);
        compare(s.stderr, "kept");
    }

    // A finished preview, either way, can be followed by another.
    function test_preview_afterReadyOrError_data() {
        return [
            {
                "tag": "ready",
                "status": "ready"
            },
            {
                "tag": "error",
                "status": "error"
            }
        ];
    }
    function test_preview_afterReadyOrError(data) {
        var s = Driver.create();
        s.status = data.status;
        compare(Driver.preview(s, cfg("forge")).step, "build");
        compare(s.status, "building");
    }

    // ---- hostname ----

    function test_host_resolved() {
        var s = Driver.create();
        Driver.preview(s, cfg(""));
        var eff = Driver.onHostStdout(s, "  forge\n", cfg(""));
        compare(eff.kind, "run");
        compare(eff.step, "build");
        eq(eff.command, buildArgv);
        compare(s.status, "building");
    }

    function test_host_blank() {
        var s = Driver.create();
        Driver.preview(s, cfg(""));
        var eff = Driver.onHostStdout(s, " \n", cfg(""));
        compare(eff.kind, "fail");
        compare(eff.cause, "hostname-not-found");
        compare(s.status, "error");
    }

    function test_host_exitedNonZero() {
        var s = Driver.create();
        Driver.preview(s, cfg(""));
        var eff = Driver.onHostExited(s, 127);
        compare(eff.kind, "fail");
        compare(eff.cause, "hostname-failed");
        compare(eff.status, 127);
        compare(s.status, "error");
    }

    function test_host_exitedZero() {
        var s = Driver.create();
        Driver.preview(s, cfg(""));
        compare(Driver.onHostExited(s, 0).kind, "noop");
        compare(s.status, "resolving");
    }

    // The exit code of a hostname whose answer already started the build is stale.
    function test_host_staleExit() {
        var s = Driver.create();
        Driver.preview(s, cfg(""));
        Driver.onHostStdout(s, "forge\n", cfg(""));
        compare(Driver.onHostExited(s, 1).kind, "noop");
        compare(s.status, "building");
    }

    // A failing hostname reports its exit and its empty stdout in no promised order. Both
    // orders must end on the same cause.
    function test_host_failure_eitherOrder() {
        var a = Driver.create();
        Driver.preview(a, cfg(""));
        Driver.onHostExited(a, 1);
        compare(Driver.onHostStdout(a, "", cfg("")).cause, "hostname-not-found");
        compare(a.status, "error");

        var b = Driver.create();
        Driver.preview(b, cfg(""));
        compare(Driver.onHostStdout(b, "", cfg("")).cause, "hostname-not-found");
        compare(Driver.onHostExited(b, 1).kind, "noop");
        compare(b.status, "error");
    }

    // ---- build ----

    function test_build_success() {
        var s = building();
        var eff = Driver.onBuildStdout(s, toplevel + "\n");
        compare(eff.kind, "run");
        compare(eff.step, "diff");
        eq(eff.command, ["nvd", "diff", "/run/current-system", toplevel]);
        compare(s.status, "diffing");
        compare(Driver.busy(s.status), true);
    }

    // --print-out-paths can print several lines; the toplevel is the LAST one.
    function test_build_multiLineStdout() {
        var s = building();
        var eff = Driver.onBuildStdout(s, "/nix/store/aaa-first\n  /nix/store/bbb-second  \n" + toplevel + "  \n\n");
        eq(eff.command, ["nvd", "diff", "/run/current-system", toplevel]);
        compare(s.target, toplevel);
    }

    // Blank output is a failed build: stdout decides nothing and leaves it to `exited`.
    function test_build_blankStdout_data() {
        return [
            {
                "tag": "empty",
                "text": ""
            },
            {
                "tag": "whitespace",
                "text": " \n\n"
            },
            {
                "tag": "undefined",
                "text": undefined
            }
        ];
    }
    function test_build_blankStdout(data) {
        var s = building();
        compare(Driver.onBuildStdout(s, data.text).kind, "noop");
        compare(s.status, "building");
    }

    // The failure names the last line of stderr, the most telling one.
    function test_build_failure_stderr() {
        var s = building();
        Driver.onStderr(s, "warning: Git tree is dirty\nerror: attribute 'forge' missing\n   \n");
        compare(Driver.onBuildStdout(s, "").kind, "noop");
        var eff = Driver.onBuildExited(s, 1);
        compare(eff.kind, "fail");
        compare(eff.cause, "build-failed");
        compare(eff.detail, "error: attribute 'forge' missing");
        compare(eff.status, 1);
        compare(s.status, "error");
    }

    // With no stderr the cause travels alone, and the service falls back to its generic text.
    function test_build_failure_noStderr() {
        var s = building();
        var eff = Driver.onBuildExited(s, 1);
        compare(eff.kind, "fail");
        compare(eff.cause, "build-failed");
        compare(eff.detail, "");
        compare(s.status, "error");
    }

    // A blank stderr stream counts as no stderr, and does not erase an earlier one.
    function test_stderr_blankIgnored() {
        var s = building();
        Driver.onStderr(s, "  \n");
        compare(s.stderr, "");
        Driver.onStderr(s, "error: boom\n");
        Driver.onStderr(s, "");
        Driver.onStderr(s, undefined);
        compare(Driver.onBuildExited(s, 1).detail, "error: boom");
    }

    // A new preview forgets the previous one's stderr.
    function test_stderr_resetByPreview() {
        var s = building();
        Driver.onStderr(s, "error: first run\n");
        Driver.onBuildExited(s, 1);
        Driver.preview(s, cfg("forge"));
        compare(Driver.onBuildExited(s, 1).detail, "");
    }

    function test_build_exitedZero() {
        var s = building();
        compare(Driver.onBuildExited(s, 0).kind, "noop");
        compare(s.status, "building");
    }

    // Once stdout has moved the chain on to nvd, the build's exit code is stale: it must
    // not fail a preview that is already diffing.
    function test_build_staleExit() {
        var s = diffing();
        compare(Driver.onBuildExited(s, 1).kind, "noop");
        compare(s.status, "diffing");
    }

    // ---- nvd ----

    function test_full_buildDiffReady() {
        var s = Driver.create();
        compare(Driver.preview(s, cfg("")).step, "resolve");
        compare(Driver.onHostStdout(s, "forge\n", cfg("")).step, "build");
        compare(Driver.onHostExited(s, 0).kind, "noop");
        compare(Driver.onBuildStdout(s, toplevel + "\n").step, "diff");
        compare(Driver.onBuildExited(s, 0).kind, "noop");
        var eff = Driver.onDiffStdout(s, nvdText);
        compare(eff.kind, "ready");
        verify(Golden.equal(eff.diff, nvdGolden), "the published diff is the golden parseNvdDiff model");
        compare(s.status, "ready");
        compare(Driver.busy(s.status), false);
        compare(Driver.onDiffExited(s, 0).kind, "noop");
        compare(s.status, "ready");
    }

    function test_nvd_exitedNonZero() {
        var s = diffing();
        var eff = Driver.onDiffExited(s, 2);
        compare(eff.kind, "fail");
        compare(eff.cause, "nvd-failed");
        compare(eff.status, 2);
        compare(s.status, "error");
    }

    // nvd prints its two header lines even for an empty diff: no output at all is a failure.
    function test_nvd_noOutput_data() {
        return [
            {
                "tag": "empty",
                "text": ""
            },
            {
                "tag": "whitespace",
                "text": "\n  \n"
            },
            {
                "tag": "undefined",
                "text": undefined
            }
        ];
    }
    function test_nvd_noOutput(data) {
        var s = diffing();
        var eff = Driver.onDiffStdout(s, data.text);
        compare(eff.kind, "fail");
        compare(eff.cause, "nvd-no-output");
        compare(s.status, "error");
    }

    // The exit code of an nvd whose output was already published is stale.
    function test_nvd_staleExit() {
        var s = diffing();
        Driver.onDiffStdout(s, nvdText);
        compare(Driver.onDiffExited(s, 1).kind, "noop");
        compare(s.status, "ready");
    }

    // A failing nvd reports its exit and its empty stdout in no promised order. Both orders
    // must end on the same cause.
    function test_nvd_failure_eitherOrder() {
        var a = diffing();
        compare(Driver.onDiffExited(a, 1).cause, "nvd-failed");
        compare(Driver.onDiffStdout(a, "").cause, "nvd-no-output");
        compare(a.status, "error");

        var b = diffing();
        compare(Driver.onDiffStdout(b, "").cause, "nvd-no-output");
        compare(Driver.onDiffExited(b, 1).kind, "noop");
        compare(b.status, "error");
    }

    // An exit report for a step the driver is not in changes nothing, whatever the status.
    function test_exits_outsideTheirStep() {
        var statuses = ["idle", "resolving", "building", "diffing", "ready", "error"];
        var handlers = [
            {
                "own": "resolving",
                "fn": Driver.onHostExited
            },
            {
                "own": "building",
                "fn": Driver.onBuildExited
            },
            {
                "own": "diffing",
                "fn": Driver.onDiffExited
            }
        ];
        for (var h = 0; h < handlers.length; h++) {
            for (var i = 0; i < statuses.length; i++) {
                var s = Driver.create();
                s.status = statuses[i];
                var eff = handlers[h].fn(s, 1);
                if (statuses[i] === handlers[h].own) {
                    compare(eff.kind, "fail");
                    compare(s.status, "error");
                } else {
                    compare(eff.kind, "noop");
                    compare(s.status, statuses[i]);
                }
            }
        }
    }

    // ---- The guard that keeps this file meaningful ----

    function test_noQuickshellImport() {
        // closureDriver.js must stay loadable by qmltestrunner, which cannot load
        // Quickshell's modules. This asserts the module is reachable at all.
        verify(typeof Driver.create === "function");
        verify(typeof Driver.busy === "function");
        verify(typeof Driver.preview === "function");
        verify(typeof Driver.onHostStdout === "function");
        verify(typeof Driver.onHostExited === "function");
        verify(typeof Driver.onBuildStdout === "function");
        verify(typeof Driver.onBuildExited === "function");
        verify(typeof Driver.onDiffStdout === "function");
        verify(typeof Driver.onDiffExited === "function");
        verify(typeof Driver.onStderr === "function");
    }
}
