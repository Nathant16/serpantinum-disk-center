import QtQuick
import Quickshell.Io
import qs.sdk

// Background state and helper bridge for Disk Center.
PluginMain {
    id: root

    readonly property bool canExec: {
        let p = root.plugin;
        if (!p || !p.permissions || !p.permissions.has) return false;
        return p.permissions.has("exec");
    }
    readonly property string helperPath: root.plugin ? (root.plugin.path + "/helper/diskcenter_helper.py") : "helper/diskcenter_helper.py"

    property var disksData: ({ "disks": [], "targets": [], "last_bench": null })
    property bool loading: false
    property bool ready: false
    property string lastError: ""
    property string lastErrorCode: ""

    property bool installingDependency: false
    property bool benchRunning: false
    property bool benchCancelling: false
    property var benchState: ({})
    property var lastBench: null
    property bool lastBenchCancelled: false
    property string lastBenchError: ""
    property string lastBenchErrorDetail: ""

    function baseArgs() {
        return [
            "python3", root.helperPath,
            "--data-dir", root.plugin.dataDir,
            "--run-dir", root.plugin.runDir,
            "--cache-dir", root.plugin.cacheDir
        ];
    }

    function helper(args, cb) {
        if (!root.canExec) {
            let res = { "ok": false, "code": "permission_exec", "error": "" };
            if (cb) cb(res, 1);
            return false;
        }
        let argv = root.baseArgs().concat(args);
        let started = root.plugin.exec(argv, function(code, out, err) {
            let data = null;
            try {
                data = JSON.parse(String(out || "").trim());
            } catch (e) {
                data = null;
            }
            if (!data || typeof data !== "object") {
                let detail = String(err || "").trim();
                if (detail === "") detail = "The helper exited with code " + code;
                data = { "ok": false, "code": "helper_failed", "error": detail };
            }
            if (cb) cb(data, code);
        });
        if (!started) {
            let res = { "ok": false, "code": "permission_exec", "error": "" };
            if (cb) cb(res, 1);
            return false;
        }
        return true;
    }

    function setErrorFrom(data) {
        if (!data) {
            root.lastErrorCode = "unknown_error";
            root.lastError = "";
            return;
        }
        let code = data.code ? String(data.code) : "";
        if (code === "" && data.error) code = "error";
        root.lastErrorCode = code;
        root.lastError = data.error ? String(data.error) : "";
    }

    function clearMessages() {
        root.lastError = "";
        root.lastErrorCode = "";
    }

    function refresh(cb) {
        if (!root.canExec) {
            if (cb) cb(false);
            return;
        }
        if (root.loading) {
            if (cb) cb(false);
            return;
        }
        root.loading = true;
        root.helper(["disks"], function(data) {
            root.loading = false;
            if (data && data.ok === true) {
                root.disksData = data;
                root.ready = true;
                let last = data.last_bench;
                root.lastBench = (last && typeof last === "object" && last.ok === true) ? last : null;
            } else {
                root.setErrorFrom(data || { "code": "helper_failed", "error": "" });
            }
            if (cb) cb(data);
        });
    }

    function fetchDependencyPlan(cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec", "error": "" });
            return;
        }
        root.helper(["dependency-plan"], function(data) {
            if (cb) cb(data || { "ok": false, "code": "helper_failed", "error": "" });
        });
    }

    function openDependencyTerminal(cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec", "error": "" });
            return;
        }
        if (root.installingDependency) {
            if (cb) cb({ "ok": false, "code": "busy", "error": "" });
            return;
        }
        root.installingDependency = true;
        root.clearMessages();
        root.helper(["install-dependency"], function(data) {
            root.installingDependency = false;
            if (cb) cb(data || { "ok": false, "code": "helper_failed", "error": "" });
        });
    }

    function startBenchmark(targetId, dir, sizeMib, passes, cb) {
        if (!root.canExec) {
            if (cb) cb({ "ok": false, "code": "permission_exec", "error": "" });
            return;
        }
        if (root.benchRunning) {
            if (cb) cb({ "ok": false, "code": "busy", "error": "" });
            return;
        }
        root.benchRunning = true;
        root.benchCancelling = false;
        root.lastBenchCancelled = false;
        root.lastBenchError = "";
        root.lastBenchErrorDetail = "";
        root.lastError = "";
        root.lastErrorCode = "";
        root.benchState = {
            "running": true,
            "phase": "prepare",
            "target_id": String(targetId || ""),
            "dir": String(dir || ""),
            "size_mib": Number(sizeMib),
            "passes": Number(passes),
            "progress": 0,
            "overall_progress": 0,
            "done_bytes": 0,
            "total_bytes": Number(sizeMib) * 1024 * 1024,
            "speed_mbps": 0,
            "results": {}
        };
        root.helper([
            "benchmark",
            "--dir", String(dir || ""),
            "--target-id", String(targetId || ""),
            "--size-mib", String(Number(sizeMib) || 256),
            "--passes", String(Number(passes) || 3)
        ], function(data) {
            root.benchRunning = false;
            root.benchCancelling = false;
            if (data && data.ok === true) {
                if (data.cancelled === true) {
                    root.lastBenchCancelled = true;
                    root.benchState = Object.assign({}, root.benchState, {
                        "running": false, "phase": "cancelled", "cancelled": true
                    });
                } else {
                    root.lastBench = data;
                    root.benchState = Object.assign({}, root.benchState, {
                        "running": false, "phase": "done", "results": data.results || {},
                        "progress": 1, "overall_progress": 1, "direct": data.direct === true,
                        "elapsed_ms": data.elapsed_ms || 0
                    });
                }
                root.refresh();
            } else {
                let code = data && data.code ? String(data.code) : "benchmark_failed";
                let detail = data && data.error ? String(data.error) : "";
                if (code === "cancelled" || code === "benchmark_cancelled") {
                    root.lastBenchCancelled = true;
                    root.benchState = Object.assign({}, root.benchState, {
                        "running": false, "phase": "cancelled", "cancelled": true
                    });
                } else {
                    root.lastBenchError = code;
                    root.lastBenchErrorDetail = detail;
                    root.setErrorFrom(data || { "code": "benchmark_failed", "error": "" });
                    root.benchState = Object.assign({}, root.benchState, {
                        "running": false, "phase": "error", "error": detail, "code": code
                    });
                }
                root.refresh();
            }
            if (cb) cb(data || { "ok": false, "code": "benchmark_failed", "error": "" });
        });
    }

    function cancelBenchmark() {
        if (!root.benchRunning || root.benchCancelling) return;
        root.benchCancelling = true;
        root.helper(["cancel-benchmark"], function(data) {
            if (!data || data.ok !== true) {
                root.benchCancelling = false;
                root.setErrorFrom(data || { "code": "cancel_failed", "error": "" });
            }
        });
    }

    Timer {
        id: statePollTimer
        interval: 900
        repeat: true
        running: root.benchRunning
        onTriggered: benchFile.reload()
    }

    FileView {
        id: benchFile
        path: root.plugin ? (root.plugin.runDir + "/bench.json") : ""
        watchChanges: true
        preload: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            let raw = typeof text === "function" ? text() : text;
            try {
                let obj = JSON.parse(String(raw || "").trim());
                if (obj && typeof obj === "object" && root.benchRunning) {
                    root.benchState = obj;
                }
            } catch (e) {}
        }
    }

    Component.onDestruction: {
        if (root.benchRunning && root.plugin && root.canExec) {
            try {
                root.helper(["cancel-benchmark"], null);
            } catch (e) {}
        }
    }
}
