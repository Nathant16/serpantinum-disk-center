import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import qs
import qs.reusables
import qs.sdk

SettingsTab {
    id: root

    spacing: Scaler.s(6)

    readonly property var main: root.plugin ? root.plugin.main : null
    readonly property var disks: (root.main && root.main.disksData && Array.isArray(root.main.disksData.disks)) ? root.main.disksData.disks : []
    readonly property var allTargets: (root.main && root.main.disksData && Array.isArray(root.main.disksData.targets)) ? root.main.disksData.targets : []
    property string selectedDisk: ""
    property string selectedTarget: ""
    property bool readySelection: false

    readonly property var selectedDiskObj: root.diskByName(root.selectedDisk)
    readonly property var diskTargets: root.writableTargets(root.selectedDisk)
    readonly property int diskIndex: root.disks.findIndex(function(d) { return String(d.name) === String(root.selectedDisk); })
    readonly property int targetIndex: root.diskTargets.findIndex(function(t) { return String(t.id) === String(root.selectedTarget); })
    readonly property var currentBench: root.main && root.main.benchState ? root.main.benchState : ({})
    readonly property bool canExec: root.main ? root.main.canExec === true : false
    readonly property var dependencies: (root.main && root.main.disksData && root.main.disksData.dependencies) ? root.main.disksData.dependencies : ({})
    readonly property bool showDependencyCard: root.canExec && root.main !== null && root.main.ready === true && root.dependencies.available === false
    readonly property bool benchRunning: root.main ? root.main.benchRunning === true : false
    readonly property bool hasLiveProgress: root.benchRunning || (root.currentBench && root.currentBench.running === true)
    readonly property var benchResultData: {
        if (root.main && root.main.benchRunning) return root.currentBench || ({});
        if (root.main && root.main.benchState && root.main.benchState.phase === "done" && root.main.benchState.results) return root.main.benchState;
        if (root.main && root.main.lastBench) return root.main.lastBench;
        return {};
    }
    readonly property bool hasBenchResults: {
        let r = root.benchResultData ? root.benchResultData.results : null;
        return !!r && Object.keys(r).length > 0;
    }
    readonly property var benchOrder: ["seq1m_q8t1", "seq1m_q1t1", "rnd4k_q32t16", "rnd4k_q1t1"]

    function s(v) {
        return Scaler.s(v);
    }

    function tr(key, fallback) {
        return (root.plugin && root.plugin.t) ? root.plugin.t(key, fallback) : fallback;
    }

    function replace(text, key, value) {
        return String(text).split("{" + key + "}").join(String(value));
    }

    function diskByName(name) {
        for (let i = 0; i < root.disks.length; i++) {
            if (String(root.disks[i].name) === String(name)) return root.disks[i];
        }
        return null;
    }

    function writableTargets(diskName) {
        let out = [];
        for (let i = 0; i < root.allTargets.length; i++) {
            let t = root.allTargets[i];
            if (String(t.disk) === String(diskName) && t.writable === true) out.push(t);
        }
        return out;
    }

    function targetById(id) {
        let list = root.allTargets;
        for (let i = 0; i < list.length; i++) {
            if (String(list[i].id) === String(id)) return list[i];
        }
        return null;
    }

    function ensureSelection() {
        let savedDisk = root.plugin ? String(root.plugin.setting("selected_disk", "")) : "";
        if (!root.diskByName(root.selectedDisk)) {
            root.selectedDisk = root.diskByName(savedDisk) ? savedDisk : (root.disks.length > 0 ? String(root.disks[0].name) : "");
        }
        let ws = root.writableTargets(root.selectedDisk);
        let savedTarget = root.plugin ? String(root.plugin.setting("selected_target", "")) : "";
        let valid = ws.some(function(t) { return String(t.id) === String(root.selectedTarget); });
        if (!valid) {
            if (ws.some(function(t) { return String(t.id) === String(savedTarget); })) root.selectedTarget = savedTarget;
            else root.selectedTarget = ws.length > 0 ? String(ws[0].id) : "";
        }
    }

    function chooseDisk(index) {
        if (index < 0 || index >= root.disks.length) return;
        let name = String(root.disks[index].name);
        if (name === root.selectedDisk) return;
        root.selectedDisk = name;
        if (root.plugin) root.plugin.setSetting("selected_disk", name);
        let ws = root.writableTargets(name);
        root.selectedTarget = ws.length > 0 ? String(ws[0].id) : "";
        if (root.plugin) root.plugin.setSetting("selected_target", root.selectedTarget);
    }

    function chooseTarget(index) {
        if (index < 0 || index >= root.diskTargets.length) return;
        root.selectedTarget = String(root.diskTargets[index].id);
        if (root.plugin) root.plugin.setSetting("selected_target", root.selectedTarget);
    }

    function diskOptions() {
        let out = [];
        for (let i = 0; i < root.disks.length; i++) {
            let d = root.disks[i];
            out.push(String(d.model || d.name) + "  •  " + root.fmtBytes(d.size_bytes) + "  •  " + root.tr("disk.option_" + d.kind, d.kind));
        }
        return out;
    }

    function targetOptions() {
        let out = [];
        for (let i = 0; i < root.diskTargets.length; i++) {
            let t = root.diskTargets[i];
            out.push(String(t.mountpoint) + "  •  " + root.fmtBytes(t.free_bytes) + " " + root.tr("unit.free", "free"));
        }
        return out;
    }

    function selectedTargetObj() {
        return root.targetById(root.selectedTarget);
    }

    function fmtBytes(value) {
        let n = Number(value || 0);
        if (!isFinite(n) || n <= 0) return "—";
        let units = ["B", "KB", "MB", "GB", "TB", "PB"];
        let i = 0;
        while (n >= 1024 && i < units.length - 1) {
            n /= 1024;
            i++;
        }
        let digits = i === 0 ? 0 : (n >= 100 ? 0 : (n >= 10 ? 1 : 2));
        return n.toFixed(digits) + " " + units[i];
    }

    function fmtNumber(value) {
        let n = Number(value || 0);
        if (!isFinite(n)) return "—";
        let text = String(Math.round(n));
        let out = "";
        while (text.length > 3) {
            out = "," + text.slice(text.length - 3) + out;
            text = text.slice(0, text.length - 3);
        }
        return text + out;
    }

    function fmtTemp(value) {
        let n = Number(value);
        if (value === null || value === undefined || !isFinite(n)) return "—";
        return (Math.abs(n) >= 100 ? Math.round(n) : Math.round(n * 10) / 10) + " °C";
    }

    function fmtHours(hours) {
        let n = Number(hours);
        if (hours === null || hours === undefined || !isFinite(n) || n < 0) return "—";
        let h = Math.round(n);
        if (h < 24) return h + " " + root.tr("unit.hours", "h");
        let days = Math.floor(h / 24);
        let rem = h % 24;
        return days + " " + root.tr("unit.days", "d") + " " + rem + " " + root.tr("unit.hours", "h");
    }

    function fmtMinutes(minutes) {
        let n = Number(minutes);
        if (minutes === null || minutes === undefined || !isFinite(n) || n < 0) return "—";
        let h = Math.floor(n / 60);
        let m = Math.round(n % 60);
        if (h <= 0) return m + " " + root.tr("unit.minutes", "min");
        return root.fmtNumber(h) + " " + root.tr("unit.hours", "h") + " " + m + " " + root.tr("unit.minutes", "min");
    }

    function fmtDate(iso) {
        if (!iso) return "";
        let date = new Date(String(iso));
        if (isNaN(date.getTime())) return String(iso);
        let pad = function(n) { return n < 10 ? "0" + n : String(n); };
        return pad(date.getDate()) + "." + pad(date.getMonth() + 1) + "." + date.getFullYear()
            + " " + pad(date.getHours()) + ":" + pad(date.getMinutes());
    }

    function fmtDuration(ms) {
        let n = Number(ms);
        if (!isFinite(n) || n <= 0) return "—";
        if (n < 1000) return Math.round(n) + " ms";
        return (n / 1000).toFixed(n < 10000 ? 1 : 0) + " " + root.tr("unit.seconds", "s");
    }

    function fmtSpeed(value) {
        let n = Number(value);
        if (!isFinite(n) || n <= 0) return "—";
        return n.toFixed(1).replace(/\B(?=(\d{3})+(?!\d))/g, ",");
    }

    function smartOf(disk) {
        return (disk && disk.smart && typeof disk.smart === "object") ? disk.smart : ({ "available": false });
    }

    function healthOf(disk) {
        return disk && disk.health ? String(disk.health) : "unknown";
    }

    function healthLabel(health) {
        if (health === "good") return root.tr("health.good", "Good");
        if (health === "caution") return root.tr("health.caution", "Caution");
        if (health === "bad") return root.tr("health.bad", "Bad");
        return root.tr("health.unknown", "Unknown");
    }

    function healthColor(health) {
        if (health === "good") return ThemeBackend.green;
        if (health === "caution") return ThemeBackend.peach;
        if (health === "bad") return ThemeBackend.red;
        return ThemeBackend.subtext0;
    }

    function healthIcon(health) {
        if (health === "good") return "󰄬";
        if (health === "caution") return "󰀪";
        if (health === "bad") return "󰅙";
        return "󰋗";
    }

    function diskSummary(disk) {
        if (!disk) return "";
        let parts = [];
        if (disk.serial) parts.push(root.replace(root.tr("disk.serial_short", "S/N {serial}"), "serial", String(disk.serial)));
        if (disk.firmware) parts.push(root.replace(root.tr("disk.firmware_short", "FW {firmware}"), "firmware", String(disk.firmware)));
        return parts.join("  •  ");
    }

    function interfaceLabel(disk) {
        if (!disk) return "";
        let kind = String(disk.kind || "block");
        let transport = String(disk.transport || "block");
        let label = root.tr("disk.interface_" + kind, kind.toUpperCase());
        if (transport !== kind && transport !== "block") {
            label += "  •  " + root.tr("disk.transport_" + transport, transport.toUpperCase());
        }
        if (disk.rotational === true) label += "  •  " + root.tr("disk.rotational_hdd", "HDD");
        else if (disk.kind !== "usb") label += "  •  " + root.tr("disk.rotational_ssd", "SSD");
        return label;
    }

    function healthDescription(disk) {
        let smart = root.smartOf(disk);
        if (smart.available === true) {
            let parts = [];
            parts.push(root.replace(root.tr("health.via", "SMART data via {source}"), "source", String(smart.source || "—").toUpperCase()));
            if (smart.passed === true) parts.push(root.tr("health.passed", "Self-assessment passed"));
            else if (smart.passed === false) parts.push(root.tr("health.failed", "Self-assessment failed"));
            if (Array.isArray(smart.critical_warning) && smart.critical_warning.length > 0) {
                parts.push(root.replace(root.tr("health.critical", "Critical warning: {list}"), "list", smart.critical_warning.join(", ")));
            }
            if (smart.media_errors !== null && smart.media_errors !== undefined) {
                parts.push(root.replace(root.tr("health.media_errors", "{n} media errors"), "n", root.fmtNumber(smart.media_errors)));
            }
            return parts.join("  •  ");
        }
        let reason = String(smart.reason || "");
        if (reason === "permission") return root.tr("health.no_smart_permission", "SMART data is not readable for this user. Install udisks2 or configure smartctl permissions.");
        if (reason === "missing_tool") return root.tr("health.no_smart_tool", "SMART data needs UDisks2 (udisks2) or smartmontools (smartctl) installed.");
        if (reason === "unsupported") return root.tr("health.no_smart_unsupported", "This device does not expose SMART data (for example a USB flash drive).");
        return root.tr("health.no_smart", "SMART data is not available for this device.");
    }

    function hasValue(value) {
        return value !== null && value !== undefined && value !== "" && isFinite(Number(value));
    }

    function smartSummary(disk) {
        let smart = root.smartOf(disk);
        if (smart.available !== true) return "";
        let source = String(smart.source || "");
        let text = source === "udisks2" ? "UDisks2" : (source === "smartctl" ? "smartctl" : (source !== "" ? source : "SMART"));
        if (smart.updated_at && Number(smart.updated_at) > 0) {
            let d = new Date(Number(smart.updated_at) * 1000);
            let pad = function(n) { return n < 10 ? "0" + n : String(n); };
            let stamp = pad(d.getDate()) + "." + pad(d.getMonth() + 1) + "." + d.getFullYear() + " " + pad(d.getHours()) + ":" + pad(d.getMinutes());
            text += "  •  " + root.replace(root.tr("smart.updated", "updated {date}"), "date", stamp);
        }
        return text;
    }

    function smartRows(disk) {
        let smart = root.smartOf(disk);
        if (!smart || smart.available !== true) return [];
        if (Array.isArray(smart.attributes) && smart.attributes.length > 0) return smart.attributes;
        let rows = [];
        let add = function(name, value) { rows.push({ "name": name, "value": value }); };
        if (Array.isArray(smart.critical_warning)) {
            add(root.tr("smart.metric_critical_warning", "Critical warning"),
                smart.critical_warning.length > 0 ? smart.critical_warning.join(", ") : root.tr("smart.none", "None"));
        }
        if (smart.temperature_c !== null && smart.temperature_c !== undefined) {
            add(root.tr("smart.metric_composite_temp", "Composite temperature"), root.fmtTemp(smart.temperature_c));
        }
        if (Array.isArray(smart.temperature_sensors_c) && smart.temperature_sensors_c.length > 0) {
            let values = [];
            for (let i = 0; i < smart.temperature_sensors_c.length; i++) values.push(root.fmtTemp(smart.temperature_sensors_c[i]));
            add(root.tr("smart.metric_sensors", "Temperature sensors"), values.join("  •  "));
        }
        if (smart.available_spare !== null && smart.available_spare !== undefined) {
            let text = String(smart.available_spare) + "%";
            if (smart.spare_threshold !== null && smart.spare_threshold !== undefined) {
                text += " " + root.replace(root.tr("smart.threshold_short", "(threshold {n}%)"), "n", String(smart.spare_threshold));
            }
            add(root.tr("smart.metric_available_spare", "Available spare"), text);
        }
        if (smart.percentage_used !== null && smart.percentage_used !== undefined) {
            add(root.tr("smart.metric_percentage_used", "Percentage used"), String(smart.percentage_used) + "%");
        }
        if (smart.data_read_bytes !== null && smart.data_read_bytes !== undefined) {
            add(root.tr("smart.metric_data_read", "Data units read"), root.fmtBytes(smart.data_read_bytes));
        }
        if (smart.data_written_bytes !== null && smart.data_written_bytes !== undefined) {
            add(root.tr("smart.metric_data_written", "Data units written"), root.fmtBytes(smart.data_written_bytes));
        }
        if (smart.power_on_hours !== null && smart.power_on_hours !== undefined) {
            add(root.tr("smart.metric_power_on_hours", "Power on hours"), root.fmtNumber(smart.power_on_hours));
        }
        if (smart.power_cycles !== null && smart.power_cycles !== undefined) {
            add(root.tr("smart.metric_power_cycles", "Power cycles"), root.fmtNumber(smart.power_cycles));
        }
        if (smart.controller_busy_minutes !== null && smart.controller_busy_minutes !== undefined) {
            add(root.tr("smart.metric_controller_busy", "Controller busy time"), root.fmtMinutes(smart.controller_busy_minutes));
        }
        if (smart.unsafe_shutdowns !== null && smart.unsafe_shutdowns !== undefined) {
            add(root.tr("smart.metric_unsafe_shutdowns", "Unsafe shutdowns"), root.fmtNumber(smart.unsafe_shutdowns));
        }
        if (smart.media_errors !== null && smart.media_errors !== undefined) {
            add(root.tr("smart.metric_media_errors", "Media and data integrity errors"), root.fmtNumber(smart.media_errors));
        }
        if (smart.error_log_entries !== null && smart.error_log_entries !== undefined) {
            add(root.tr("smart.metric_error_log_entries", "Error information log entries"), root.fmtNumber(smart.error_log_entries));
        }
        if (smart.warning_temp_minutes !== null && smart.warning_temp_minutes !== undefined) {
            add(root.tr("smart.metric_warning_temp_time", "Warning temperature time"), root.fmtMinutes(smart.warning_temp_minutes));
        }
        if (smart.critical_temp_minutes !== null && smart.critical_temp_minutes !== undefined) {
            add(root.tr("smart.metric_critical_temp_time", "Critical composite temperature time"), root.fmtMinutes(smart.critical_temp_minutes));
        }
        if (smart.self_test) {
            add(root.tr("smart.metric_self_test", "Self-test status"), String(smart.self_test));
        }
        return rows;
    }

    function hasAtaAttrs(disk) {
        let smart = root.smartOf(disk);
        return smart.available === true && Array.isArray(smart.attributes) && smart.attributes.length > 0;
    }

    function formatError(code, detail) {
        if (!code && !detail) return "";
        let msg = code ? root.tr("error." + code, "") : "";
        if (msg === "") msg = detail ? String(detail) : String(code);
        else if (detail && (code === "benchmark_failed" || code === "helper_failed" || code === "internal_error"
                || code === "invalid_target" || code === "permission_denied" || code === "not_enough_space"
                || code === "cancel_failed")) {
            msg = msg + "\n" + String(detail);
        }
        return msg;
    }

    function benchStatusText() {
        if (!root.main) return "";
        if (root.main.benchCancelling) return root.tr("bench.cancelling", "Cancelling…");
        let state = root.currentBench || ({});
        if (root.benchRunning) {
            if (state.phase === "prepare") return root.tr("bench.preparing", "Preparing temporary test file…");
            let out = [];
            if (state.test_label) out.push(String(state.test_label));
            if (state.direction === "read") out.push(root.tr("bench.read", "Read"));
            else if (state.direction === "write") out.push(root.tr("bench.write", "Write"));
            if (Number(state.overall_progress || 0) > 0) out.push(Math.round(Number(state.overall_progress) * 100) + "%");
            if (Number(state.speed_mbps || 0) > 0) out.push(root.fmtSpeed(state.speed_mbps) + " MB/s");
            return out.join("  •  ");
        }
        if (root.main.lastBenchCancelled) return root.tr("bench.cancelled", "Benchmark cancelled.");
        return "";
    }

    function benchMetaText(data) {
        if (!data) return "";
        let parts = [];
        if (data.target_id) {
            let t = root.targetById(data.target_id);
            parts.push(t ? String(t.mountpoint) : String(data.target_id));
        } else if (data.dir) {
            parts.push(String(data.dir));
        }
        if (data.size_mib) parts.push(String(data.size_mib) + " MiB");
        if (data.passes) parts.push(data.passes + " " + (Number(data.passes) === 1 ? root.tr("bench.pass_short", "pass") : root.tr("bench.passes_short", "passes")));
        if (data.direct === true) parts.push(root.tr("bench.direct_io", "direct I/O"));
        if (data.elapsed_ms) parts.push(root.fmtDuration(data.elapsed_ms));
        return parts.join("  •  ");
    }

    function openDependencyDialog() {
        if (!root.main) return;
        root.main.fetchDependencyPlan(function(plan) {
            if (plan && plan.ok === true && plan.already === true) {
                root.main.refresh();
                return;
            }
            dependencyModal.showPlan(plan || { "ok": false, "code": "error", "error": "" });
        });
    }

    function startBenchmark() {
        if (!root.main || root.benchRunning) return;
        let target = root.selectedTargetObj();
        if (!target || target.writable !== true) return;
        let size = Number(root.plugin ? root.plugin.setting("bench_size", 256) : 256);
        let passes = Number(root.plugin ? root.plugin.setting("bench_passes", 3) : 3);
        root.main.startBenchmark(target.id, target.bench_dir, size, passes, null);
    }

    Connections {
        target: root.main
        ignoreUnknownSignals: true
        function onDisksDataChanged() { root.ensureSelection(); }
        function onCanExecChanged() { if (root.canExec && root.active) root.main.refresh(); }
    }

    Component.onCompleted: {
        root.ensureSelection();
        if (root.active && root.main) root.main.refresh();
    }

    onActiveChanged: {
        if (root.active) {
            root.ensureSelection();
            if (root.main) root.main.refresh();
        } else if (root.main && root.main.benchRunning) {
            root.main.cancelBenchmark();
        }
    }

    Timer {
        id: liveTimer
        interval: 30000
        repeat: true
        running: root.active && root.main && root.main.canExec === true && root.benchRunning !== true
        onTriggered: if (root.main) root.main.refresh()
    }

    // Permission setup card ---------------------------------------------------------
    SettingsBlob {
        visible: root.main !== null && !root.canExec
        baseColor: Qt.alpha(ThemeBackend.peach, 0.10)

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰌾"
            iconTextColor: ThemeBackend.peach
            title: root.tr("setup.permission_title", "Permission required")
            description: root.tr("setup.permission_desc", "Allow the exec permission for Disk Center in Settings → Plugins so the helper can read drives and run benchmarks.")
            wrapText: true
        }
    }

    // Error card -------------------------------------------------------------------
    SettingsBlob {
        visible: root.main !== null && (root.main.lastErrorCode !== "" || root.main.lastError !== "")

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰀦"
            iconTextColor: ThemeBackend.red
            title: root.tr("error.card_title", "Action failed")
            description: root.main ? root.formatError(root.main.lastErrorCode, root.main.lastError) : ""
            wrapText: true

            ClickButton {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                implicitHeight: root.s(30)
                horizontalPadding: root.s(10)
                cornerRadius: ThemeBackend.borderRadius
                buttonText: root.tr("common.dismiss", "Dismiss")
                textFontSize: root.s(11)
                accentColor: ThemeBackend.surface1
                textColor: ThemeBackend.text
                onClicked: if (root.main) root.main.clearMessages()
            }
        }
    }

    // Dependency setup card --------------------------------------------------------
    SettingsBlob {
        visible: root.showDependencyCard
        baseColor: Qt.alpha(ThemeBackend.peach, 0.10)

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰏔"
            iconTextColor: ThemeBackend.peach
            title: root.tr("setup.deps_title", "SMART tools are not installed")
            description: root.tr("setup.deps_desc", "Disk Center works without them, but SMART health needs UDisks2 (recommended) or smartmontools. Press Install to prepare the package-manager command, or install them yourself, then press Recheck.")
            wrapText: true

            RowLayout {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                spacing: root.s(8)

                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: root.canExec && root.main !== null && root.main.installingDependency !== true
                    opacity: enabled ? 1.0 : 0.55
                    buttonText: root.tr("setup.install", "Install")
                    buttonIcon: "󰇚"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.mauve
                    textColor: ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
                    onClicked: root.openDependencyDialog()
                }

                ClickButton {
                    implicitHeight: root.s(32)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    buttonText: root.tr("setup.recheck", "Recheck")
                    buttonIcon: "󰄬"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.surface1
                    textColor: ThemeBackend.text
                    onClicked: {
                        if (!root.main) return;
                        root.main.clearMessages();
                        root.main.refresh();
                    }
                }
            }
        }
    }

    // Drive selector ---------------------------------------------------------------
    SettingsBlob {
        visible: root.canExec

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰋊"
            iconTextColor: root.selectedDiskObj ? root.healthColor(root.healthOf(root.selectedDiskObj)) : ThemeBackend.subtext0
            title: root.selectedDiskObj
                ? String(root.selectedDiskObj.model || root.selectedDiskObj.name)
                : (root.main && root.main.loading
                    ? root.tr("disk.loading", "Loading disks…")
                    : root.tr("disk.none", "No disks found"))
            description: root.selectedDiskObj
                ? root.diskSummary(root.selectedDiskObj)
                : root.tr("disk.none_desc", "No block devices were found in /sys/block.")
            wrapText: true

            RowLayout {
                spacing: root.s(8)

                Dropdown {
                    id: diskDropdown
                    visible: root.disks.length > 0
                    Layout.preferredWidth: root.s(290)
                    implicitHeight: root.s(34)
                    options: root.diskOptions()
                    currentIndex: root.diskIndex
                    enabled: root.main && root.main.benchRunning !== true && root.main.loading !== true
                    accentColor: ThemeBackend.mauve
                    baseColor: ThemeBackend.surface1
                    hoverColor: ThemeBackend.surface2
                    dropdownColor: ThemeBackend.surface1
                    borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
                    textColor: ThemeBackend.text
                    activeTextColor: ThemeBackend.crust
                    fontPixelSize: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    onValueChanged: function(index) {
                        if (index >= 0 && index !== root.diskIndex) root.chooseDisk(index);
                    }
                }

                ClickButton {
                    implicitHeight: root.s(34)
                    horizontalPadding: root.s(12)
                    cornerRadius: ThemeBackend.borderRadius
                    enabled: root.main && root.main.loading !== true && root.main.benchRunning !== true
                    opacity: enabled ? 1.0 : 0.55
                    buttonText: root.tr("common.refresh", "Refresh")
                    buttonIcon: root.main && root.main.loading ? "󰔟" : "󰑐"
                    iconFontSize: root.s(14)
                    textFontSize: root.s(12)
                    accentColor: ThemeBackend.surface1
                    textColor: ThemeBackend.text
                    onClicked: {
                        if (!root.main) return;
                        root.main.clearMessages();
                        root.main.refresh();
                    }
                }
            }
        }
    }

    // Drive overview ---------------------------------------------------------------
    SettingsBlob {
        visible: root.canExec && root.selectedDiskObj !== null

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: root.healthIcon(root.healthOf(root.selectedDiskObj))
            iconTextColor: root.healthColor(root.healthOf(root.selectedDiskObj))
            title: root.tr("disk.health_title", "Drive health")

            PluginText {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                text: root.healthLabel(root.healthOf(root.selectedDiskObj))
                textFormat: Text.PlainText
                color: root.healthColor(root.healthOf(root.selectedDiskObj))
                font.pixelSize: root.s(13)
                font.weight: Font.Bold
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰍛"
            title: root.tr("disk.model_title", "Model")

            PluginText {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                Layout.maximumWidth: Math.round(root.width * 0.55)
                text: root.selectedDiskObj ? String(root.selectedDiskObj.model || root.selectedDiskObj.name || "—") : "—"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                horizontalAlignment: Text.AlignRight
                color: ThemeBackend.text
                font.pixelSize: root.s(13)
                font.weight: Font.Bold
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰍹"
            title: root.tr("disk.interface_title", "Interface")

            PluginText {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                text: root.selectedDiskObj ? root.interfaceLabel(root.selectedDiskObj) : "—"
                textFormat: Text.PlainText
                color: ThemeBackend.text
                font.pixelSize: root.s(13)
                font.weight: Font.Bold
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰏗"
            title: root.tr("disk.capacity_title", "Capacity")

            PluginText {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                text: root.selectedDiskObj ? root.fmtBytes(root.selectedDiskObj.size_bytes) : "—"
                textFormat: Text.PlainText
                color: ThemeBackend.text
                font.pixelSize: root.s(13)
                font.weight: Font.Bold
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            visible: root.selectedDiskObj !== null && root.hasValue(root.smartOf(root.selectedDiskObj).power_on_hours)
            icon: "󰔚"
            title: root.tr("disk.power_on_title", "Power on time")

            PluginText {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                text: root.selectedDiskObj ? root.fmtHours(root.smartOf(root.selectedDiskObj).power_on_hours) : "—"
                textFormat: Text.PlainText
                color: ThemeBackend.text
                font.pixelSize: root.s(13)
                font.weight: Font.Bold
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            visible: root.selectedDiskObj !== null && root.hasValue(root.smartOf(root.selectedDiskObj).data_read_bytes)
            icon: "󰕒"
            title: root.tr("disk.read_title", "Total data read")

            PluginText {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                text: root.selectedDiskObj ? root.fmtBytes(root.smartOf(root.selectedDiskObj).data_read_bytes) : "—"
                textFormat: Text.PlainText
                color: ThemeBackend.text
                font.pixelSize: root.s(13)
                font.weight: Font.Bold
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            visible: root.selectedDiskObj !== null && root.hasValue(root.smartOf(root.selectedDiskObj).data_written_bytes)
            icon: "󰇚"
            title: root.tr("disk.written_title", "Total data written")

            PluginText {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                text: root.selectedDiskObj ? root.fmtBytes(root.smartOf(root.selectedDiskObj).data_written_bytes) : "—"
                textFormat: Text.PlainText
                color: ThemeBackend.text
                font.pixelSize: root.s(13)
                font.weight: Font.Bold
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            visible: root.selectedDiskObj !== null && root.hasValue(root.smartOf(root.selectedDiskObj).percentage_used)
            icon: "󰜤"
            title: root.tr("disk.life_title", "Life used")

            PluginText {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                text: root.selectedDiskObj ? (String(root.smartOf(root.selectedDiskObj).percentage_used) + "%") : "—"
                textFormat: Text.PlainText
                color: root.selectedDiskObj && Number(root.smartOf(root.selectedDiskObj).percentage_used) >= 90 ? ThemeBackend.peach : ThemeBackend.text
                font.pixelSize: root.s(13)
                font.weight: Font.Bold
            }
        }
    }

    // Partitions -------------------------------------------------------------------
    SettingsBlob {
        visible: root.canExec && root.selectedDiskObj !== null && Array.isArray(root.selectedDiskObj.partitions) && root.selectedDiskObj.partitions.length > 0

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰋶"
            title: root.tr("partitions.title", "Partitions")
        }

        Repeater {
            model: root.selectedDiskObj ? root.selectedDiskObj.partitions : []

            delegate: SettingsRow {
                required property var modelData
                rootObj: root.effectiveRootObj
                searchable: false
                icon: "󰉋"
                title: "/dev/" + String(modelData.name || "")
                innerSpacing: Number(modelData.total_bytes || 0) > 0 ? root.s(7) : 0
                description: {
                    let parts = [];
                    if (modelData.mountpoint) {
                        parts.push(String(modelData.mountpoint));
                        if (modelData.fstype) parts.push(String(modelData.fstype));
                    } else {
                        parts.push(root.tr("partitions.not_mounted", "Not mounted"));
                    }
                    parts.push(root.fmtBytes(modelData.size_bytes));
                    return parts.join("  •  ");
                }

                PluginText {
                    Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                    Layout.maximumWidth: Math.round(root.width * 0.45)
                    visible: Number(modelData.total_bytes || 0) > 0
                    textFormat: Text.PlainText
                    horizontalAlignment: Text.AlignRight
                    elide: Text.ElideRight
                    color: Number(modelData.total_bytes || 0) > 0 && Number(modelData.used_bytes || 0) / Number(modelData.total_bytes) >= 0.9
                        ? ThemeBackend.red
                        : ThemeBackend.text
                    font.pixelSize: root.s(13)
                    font.weight: Font.Bold
                    text: {
                        if (Number(modelData.total_bytes || 0) <= 0) return "";
                        let text = root.tr("partitions.usage", "{used} used • {free} free of {total}");
                        text = root.replace(text, "used", root.fmtBytes(modelData.used_bytes));
                        text = root.replace(text, "free", root.fmtBytes(modelData.free_bytes));
                        text = root.replace(text, "total", root.fmtBytes(modelData.total_bytes));
                        return text;
                    }
                }

                bottomContent: Item {
                    visible: Number(modelData.total_bytes || 0) > 0
                    Layout.fillWidth: true
                    implicitHeight: root.s(5)

                    Rectangle {
                        anchors.left: parent.left
                        anchors.leftMargin: root.s(44)
                        anchors.right: parent.right
                        height: parent.height
                        radius: height / 2
                        color: ThemeBackend.surface1
                        clip: true

                        Rectangle {
                            height: parent.height
                            width: parent.width * Math.max(0.0, Math.min(1.0, Number(modelData.total_bytes || 0) > 0
                                ? Number(modelData.used_bytes || 0) / Number(modelData.total_bytes)
                                : 0))
                            radius: parent.radius
                            color: Number(modelData.total_bytes || 0) > 0 && Number(modelData.used_bytes || 0) / Number(modelData.total_bytes) >= 0.9
                                ? ThemeBackend.red
                                : ThemeBackend.blue
                            Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                        }
                    }
                }
            }
        }
    }

    // SMART details ----------------------------------------------------------------
    SettingsBlob {
        visible: root.canExec && root.selectedDiskObj !== null

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰋼"
            iconTextColor: root.selectedDiskObj && root.smartOf(root.selectedDiskObj).available === true ? ThemeBackend.blue : ThemeBackend.subtext0
            title: root.tr("smart.title", "SMART attributes")
            description: root.selectedDiskObj ? root.smartSummary(root.selectedDiskObj) : ""
            bottomSpacing: root.s(2)

            bottomContent: ColumnLayout {
                Layout.fillWidth: true
                spacing: root.s(2)

                PluginText {
                    visible: root.selectedDiskObj !== null && root.smartRows(root.selectedDiskObj).length === 0
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    wrapMode: Text.WordWrap
                    color: ThemeBackend.subtext0
                    font.pixelSize: root.s(11)
                    text: root.selectedDiskObj ? root.healthDescription(root.selectedDiskObj) : ""
                }

                // NVMe / generic metrics
                Repeater {
                    model: (root.selectedDiskObj !== null && !root.hasAtaAttrs(root.selectedDiskObj)) ? root.smartRows(root.selectedDiskObj) : []

                    delegate: Rectangle {
                        required property var modelData
                        required property int index
                        Layout.fillWidth: true
                        implicitHeight: root.s(26)
                        radius: root.s(6)
                        color: index % 2 === 0 ? Qt.alpha(ThemeBackend.surface1, 0.35) : "transparent"

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: root.s(9)
                            anchors.rightMargin: root.s(9)
                            spacing: root.s(10)

                            PluginText {
                                Layout.fillWidth: true
                                text: String(modelData.name || "")
                                textFormat: Text.PlainText
                                color: ThemeBackend.text
                                font.pixelSize: root.s(11)
                                elide: Text.ElideRight
                            }
                            PluginText {
                                text: String(modelData.value || "—")
                                textFormat: Text.PlainText
                                color: ThemeBackend.text
                                font.pixelSize: root.s(11)
                                font.weight: Font.Medium
                            }
                        }
                    }
                }

                // ATA attribute table
                RowLayout {
                    visible: root.selectedDiskObj !== null && root.hasAtaAttrs(root.selectedDiskObj)
                    Layout.fillWidth: true
                    Layout.topMargin: root.s(4)
                    spacing: root.s(6)

                    PluginText { Layout.preferredWidth: root.s(30); text: "ID"; textFormat: Text.PlainText; color: ThemeBackend.subtext0; font.pixelSize: root.s(10); font.weight: Font.Medium }
                    PluginText { Layout.fillWidth: true; text: root.tr("smart.col_attribute", "Attribute"); textFormat: Text.PlainText; color: ThemeBackend.subtext0; font.pixelSize: root.s(10); font.weight: Font.Medium }
                    PluginText { Layout.preferredWidth: root.s(40); horizontalAlignment: Text.AlignRight; text: root.tr("smart.col_val", "Val"); textFormat: Text.PlainText; color: ThemeBackend.subtext0; font.pixelSize: root.s(10); font.weight: Font.Medium }
                    PluginText { Layout.preferredWidth: root.s(40); horizontalAlignment: Text.AlignRight; text: root.tr("smart.col_worst", "Wst"); textFormat: Text.PlainText; color: ThemeBackend.subtext0; font.pixelSize: root.s(10); font.weight: Font.Medium }
                    PluginText { Layout.preferredWidth: root.s(40); horizontalAlignment: Text.AlignRight; text: root.tr("smart.col_thresh", "Thr"); textFormat: Text.PlainText; color: ThemeBackend.subtext0; font.pixelSize: root.s(10); font.weight: Font.Medium }
                    PluginText { Layout.preferredWidth: root.s(86); horizontalAlignment: Text.AlignRight; text: root.tr("smart.col_raw", "Raw"); textFormat: Text.PlainText; color: ThemeBackend.subtext0; font.pixelSize: root.s(10); font.weight: Font.Medium }
                }

                Repeater {
                    model: root.selectedDiskObj !== null && root.hasAtaAttrs(root.selectedDiskObj) ? root.smartOf(root.selectedDiskObj).attributes : []

                    delegate: Rectangle {
                        required property var modelData
                        required property int index
                        Layout.fillWidth: true
                        implicitHeight: root.s(24)
                        radius: root.s(6)
                        color: index % 2 === 0 ? Qt.alpha(ThemeBackend.surface1, 0.35) : "transparent"

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: root.s(9)
                            anchors.rightMargin: root.s(9)
                            spacing: root.s(6)

                            PluginText { Layout.preferredWidth: root.s(30); text: String(modelData.id || ""); textFormat: Text.PlainText; color: ThemeBackend.subtext0; font.pixelSize: root.s(10) }
                            PluginText { Layout.fillWidth: true; text: String(modelData.name || ""); textFormat: Text.PlainText; color: ThemeBackend.text; font.pixelSize: root.s(10); elide: Text.ElideRight }
                            PluginText { Layout.preferredWidth: root.s(40); horizontalAlignment: Text.AlignRight; text: String(modelData.value); textFormat: Text.PlainText; color: ThemeBackend.text; font.pixelSize: root.s(10); font.weight: Font.Medium }
                            PluginText { Layout.preferredWidth: root.s(40); horizontalAlignment: Text.AlignRight; text: String(modelData.worst); textFormat: Text.PlainText; color: ThemeBackend.subtext0; font.pixelSize: root.s(10) }
                            PluginText { Layout.preferredWidth: root.s(40); horizontalAlignment: Text.AlignRight; text: String(modelData.threshold); textFormat: Text.PlainText; color: ThemeBackend.subtext0; font.pixelSize: root.s(10) }
                            PluginText { Layout.preferredWidth: root.s(86); horizontalAlignment: Text.AlignRight; text: String(modelData.raw || "—"); textFormat: Text.PlainText; color: ThemeBackend.text; font.pixelSize: root.s(10); elide: Text.ElideLeft }
                        }
                    }
                }
            }
        }
    }

    // Benchmark --------------------------------------------------------------------
    SettingsBlob {
        visible: root.canExec

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰓅"
            title: root.tr("bench.title", "Disk benchmark")
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰍉"
            title: root.tr("bench.target_title", "Test target")
            description: {
                if (!root.selectedDiskObj) return root.tr("bench.no_disk", "Select a drive first.");
                if (root.diskTargets.length === 0) return root.tr("bench.no_target", "No writable mounted filesystem found on this drive.");
                if (!root.selectedTargetObj()) return root.tr("bench.choose_target", "Choose a mounted filesystem to test.");
                return "";
            }
            wrapText: true

            Dropdown {
                id: targetDropdown
                visible: root.diskTargets.length > 0
                Layout.preferredWidth: root.s(250)
                implicitHeight: root.s(34)
                options: root.targetOptions()
                currentIndex: root.targetIndex
                enabled: root.main && root.main.benchRunning !== true
                accentColor: ThemeBackend.mauve
                baseColor: ThemeBackend.surface1
                hoverColor: ThemeBackend.surface2
                dropdownColor: ThemeBackend.surface1
                borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
                textColor: ThemeBackend.text
                activeTextColor: ThemeBackend.crust
                fontPixelSize: root.s(12)
                cornerRadius: ThemeBackend.borderRadius
                onValueChanged: function(index) {
                    if (index >= 0 && index !== root.targetIndex) root.chooseTarget(index);
                }
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰆓"
            title: root.tr("bench.size_title", "Test size")

            PluginDropdown {
                settingKey: "bench_size"
                values: [64, 128, 256, 512, 1024]
                options: ["64 MiB", "128 MiB", "256 MiB", "512 MiB", "1024 MiB"]
                defaultValue: 256
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰚰"
            title: root.tr("bench.passes_title", "Passes")

            PluginDropdown {
                settingKey: "bench_passes"
                values: [1, 3, 5]
                options: [
                    root.tr("bench.passes_1", "1 pass"),
                    root.tr("bench.passes_3", "3 passes"),
                    root.tr("bench.passes_5", "5 passes")
                ]
                defaultValue: 3
            }
        }

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰐊"
            title: root.tr("bench.run_title", "Run benchmark")
            bottomSpacing: root.s(2)

            ClickButton {
                implicitHeight: root.s(34)
                horizontalPadding: root.s(16)
                cornerRadius: ThemeBackend.borderRadius
                enabled: root.main && root.main.canExec && (root.benchRunning || (root.selectedTargetObj() !== null && root.selectedTargetObj().writable === true))
                opacity: enabled ? 1.0 : 0.55
                buttonText: root.benchRunning
                    ? (root.main && root.main.benchCancelling ? root.tr("bench.cancelling", "Cancelling…") : root.tr("bench.cancel", "Cancel"))
                    : root.tr("bench.start", "Start benchmark")
                buttonIcon: root.benchRunning ? (root.main && root.main.benchCancelling ? "󰔟" : "󰈂") : "󰐊"
                iconFontSize: root.s(14)
                textFontSize: root.s(12)
                accentColor: root.benchRunning ? ThemeBackend.red : ThemeBackend.mauve
                textColor: root.benchRunning || ThemeBackend.liquidGlass ? ThemeBackend.text : ThemeBackend.crust
                onClicked: {
                    if (root.benchRunning) {
                        if (root.main) root.main.cancelBenchmark();
                    } else {
                        root.startBenchmark();
                    }
                }
            }

            bottomContent: ColumnLayout {
                Layout.fillWidth: true
                spacing: root.s(8)

                PluginText {
                    visible: root.benchRunning || root.main && root.main.lastBenchCancelled
                    Layout.fillWidth: true
                    text: root.benchStatusText()
                    textFormat: Text.PlainText
                    wrapMode: Text.WordWrap
                    color: root.main && root.main.lastBenchCancelled && !root.benchRunning ? ThemeBackend.peach : ThemeBackend.subtext0
                    font.pixelSize: root.s(11)
                }

                Rectangle {
                    visible: root.benchRunning
                    Layout.fillWidth: true
                    implicitHeight: root.s(8)
                    radius: root.s(4)
                    color: ThemeBackend.surface1
                    clip: true

                    Rectangle {
                        height: parent.height
                        width: parent.width * Math.max(0.0, Math.min(1.0, Number(root.currentBench.overall_progress || root.currentBench.progress || 0)))
                        radius: parent.radius
                        color: root.main && root.main.benchCancelling ? ThemeBackend.peach : ThemeBackend.blue
                        Behavior on width { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }
                }

                ColumnLayout {
                    visible: root.hasBenchResults
                    Layout.fillWidth: true
                    spacing: root.s(2)

                    PluginText {
                        Layout.fillWidth: true
                        text: root.benchMetaText(root.benchResultData)
                        textFormat: Text.PlainText
                        wrapMode: Text.WordWrap
                        color: ThemeBackend.subtext0
                        font.pixelSize: root.s(10)
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: root.s(8)

                        PluginText {
                            Layout.fillWidth: true
                            text: root.tr("bench.col_test", "Test")
                            textFormat: Text.PlainText
                            color: ThemeBackend.subtext0
                            font.pixelSize: root.s(10)
                            font.weight: Font.Medium
                        }
                        PluginText {
                            Layout.preferredWidth: root.s(96)
                            horizontalAlignment: Text.AlignRight
                            text: root.tr("bench.col_read", "Read MB/s")
                            textFormat: Text.PlainText
                            color: ThemeBackend.subtext0
                            font.pixelSize: root.s(10)
                            font.weight: Font.Medium
                        }
                        PluginText {
                            Layout.preferredWidth: root.s(96)
                            horizontalAlignment: Text.AlignRight
                            text: root.tr("bench.col_write", "Write MB/s")
                            textFormat: Text.PlainText
                            color: ThemeBackend.subtext0
                            font.pixelSize: root.s(10)
                            font.weight: Font.Medium
                        }
                    }

                    Repeater {
                        model: root.benchOrder

                        delegate: Item {
                            required property string modelData
                            readonly property var row: root.benchResultData && root.benchResultData.results ? root.benchResultData.results[modelData] : null
                            Layout.fillWidth: true
                            implicitHeight: root.s(34)

                            RowLayout {
                                anchors.fill: parent
                                spacing: root.s(8)

                                PluginText {
                                    Layout.fillWidth: true
                                    text: row && row.label ? String(row.label) : modelData.toUpperCase()
                                    textFormat: Text.PlainText
                                    color: ThemeBackend.text
                                    font.pixelSize: root.s(12)
                                    font.weight: Font.Bold
                                }
                                PluginText {
                                    Layout.preferredWidth: root.s(96)
                                    horizontalAlignment: Text.AlignRight
                                    text: row ? root.fmtSpeed(row.read_mbps) : "—"
                                    textFormat: Text.PlainText
                                    color: ThemeBackend.blue
                                    font.pixelSize: root.s(14)
                                    font.weight: Font.Bold
                                }
                                PluginText {
                                    Layout.preferredWidth: root.s(96)
                                    horizontalAlignment: Text.AlignRight
                                    text: row ? root.fmtSpeed(row.write_mbps) : "—"
                                    textFormat: Text.PlainText
                                    color: ThemeBackend.green
                                    font.pixelSize: root.s(14)
                                    font.weight: Font.Bold
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Empty state ------------------------------------------------------------------
    SettingsBlob {
        visible: root.canExec && root.main !== null && root.main.ready === true && root.disks.length === 0

        SettingsRow {
            rootObj: root.effectiveRootObj
            searchable: false
            icon: "󰋗"
            title: root.tr("disk.none", "No disks found")
            description: root.tr("disk.none_desc", "No block devices were found in /sys/block.")
            wrapText: true
        }
    }

    InstallDependencyModal {
        id: dependencyModal
        tab: root
        plugin: root.plugin
    }
}
