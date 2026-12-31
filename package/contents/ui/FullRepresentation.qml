import QtQuick
import QtQuick.Layouts
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.components as PlasmaComponents
import org.kde.plasma.extras as PlasmaExtras
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support
import "utils.js" as Utils

PlasmaExtras.Representation {
    id: root

    Layout.minimumWidth: Kirigami.Units.gridUnit * 18
    Layout.preferredWidth: Kirigami.Units.gridUnit * 18
    Layout.minimumHeight: popupHeight
    Layout.preferredHeight: popupHeight
    Layout.maximumHeight: popupHeight

    collapseMarginsHint: true

    readonly property bool hasEntries: bootEntriesModel.count > 0 || usbDevicesModel.count > 0
    readonly property bool busy: loading || usbLoading

    // Exactly one of these is shown at a time
    readonly property string view: {
        if (confirming)
            return "confirm"
        if (errorText !== "")
            return "error"
        if (hasEntries)
            return "list"
        return busy ? "loading" : "empty"
    }

    readonly property real popupHeight: {
        var content
        if (view === "confirm")
            content = confirmView.implicitHeight + Kirigami.Units.gridUnit * 2
        else if (view === "list")
            content = Math.min(entriesColumn.implicitHeight + Kirigami.Units.smallSpacing * 2,
                               Kirigami.Units.gridUnit * 30)
        else if (view === "error")
            content = errorMessage.implicitHeight + Kirigami.Units.gridUnit * 2
        else
            content = Kirigami.Units.gridUnit * 8
        return Math.ceil(heading.implicitHeight + content)
    }

    property string currentBootNum: ""
    property string nextBootNum: ""
    property string defaultBootNum: ""
    property var bootOrder: []
    property string selectedBootNum: ""
    property string selectedBootName: ""
    property bool loading: true
    property string errorText: ""
    property bool confirming: false
    property bool confirmingDefault: false

    property bool expanded: false
    property bool usbLoading: false
    property bool selectedIsUsb: false
    property var selectedUsbData: ({})
    property int refreshCounter: 0
    property string pendingBootOutput: ""
    property string pendingUsbOutput: ""

    readonly property string scriptsDir: {
        var url = Qt.resolvedUrl(".").toString()
        if (url.startsWith("file://"))
            url = url.substring(7)
        // Remove trailing slash
        if (url.endsWith("/"))
            url = url.substring(0, url.length - 1)
        return url
    }

    // Update the list only once both scans are done, so it doesn't flicker
    function applyResults() {
        if (root.busy || root.errorText !== "")
            return
        parseBootEntries(root.pendingBootOutput)
        parseUsbDevices(root.pendingUsbOutput)
    }

    function isStale(sourceName) {
        return !sourceName.endsWith("#" + root.refreshCounter)
    }

    function parseBootEntries(output) {
        bootEntriesModel.clear()
        root.currentBootNum = ""
        root.nextBootNum = ""
        root.defaultBootNum = ""
        root.bootOrder = []

        var lines = output.split("\n")
        var rawEntries = []
        var hasNonDuplicate = false

        for (var i = 0; i < lines.length; i++) {
            var line = lines[i].trim()

            var currentMatch = line.match(/^BootCurrent:\s*([0-9A-Fa-f]+)/)
            if (currentMatch) {
                root.currentBootNum = currentMatch[1]
                continue
            }

            var nextMatch = line.match(/^BootNext:\s*([0-9A-Fa-f]+)/)
            if (nextMatch) {
                root.nextBootNum = nextMatch[1]
                continue
            }

            var orderMatch = line.match(/^BootOrder:\s*(.+)/)
            if (orderMatch) {
                root.bootOrder = orderMatch[1].split(",").map(function(s) { return s.trim() })
                if (root.bootOrder.length > 0)
                    root.defaultBootNum = root.bootOrder[0]
                continue
            }

            var entryMatch = line.match(/^Boot([0-9A-Fa-f]{4})(\*?)\s+(.+)/)
            if (entryMatch) {
                // Skip NB-USB: entries (temporary USB entries we created)
                if (entryMatch[3].indexOf("NB-USB:") !== -1)
                    continue

                var parsed = Utils.parseEntryName(entryMatch[3])
                var isDup = Utils.isUefiOsDuplicate(parsed.name)
                if (!isDup) hasNonDuplicate = true

                rawEntries.push({
                    bootNum: entryMatch[1],
                    active: entryMatch[2] === "*",
                    originalName: parsed.name,
                    isDuplicate: isDup
                })
            }
        }

        // Prune stale entries from config (disconnected USB, removed OS, etc.)
        var validNums = []
        for (var v = 0; v < rawEntries.length; v++)
            validNums.push(rawEntries[v].bootNum)

        var cleaned = Utils.cleanupConfig(
            validNums,
            Plasmoid.configuration.customOrder,
            Plasmoid.configuration.hiddenEntries,
            Plasmoid.configuration.customNames
        )
        if (cleaned.changed) {
            Plasmoid.configuration.customOrder = cleaned.customOrder
            Plasmoid.configuration.hiddenEntries = cleaned.hiddenEntries
            Plasmoid.configuration.customNames = cleaned.customNames
        }

        var customNames = Utils.parseCustomNames(cleaned.customNames)
        rawEntries = Utils.applyCustomOrder(rawEntries, cleaned.customOrder)

        var hideDups = Plasmoid.configuration.hideDuplicates
        var hiddenArr = (cleaned.hiddenEntries || "").split(",")
        var hiddenSet = {}
        for (var h = 0; h < hiddenArr.length; h++) {
            var hn = hiddenArr[h].trim()
            if (hn !== "") hiddenSet[hn] = true
        }

        var filtered = []
        for (var m = 0; m < rawEntries.length; m++) {
            var entry = rawEntries[m]

            if (hideDups && entry.isDuplicate && hasNonDuplicate)
                continue

            if (hiddenSet[entry.bootNum])
                continue

            filtered.push(entry)
        }

        // Move the currently booted entry to the back
        for (var c = 0; c < filtered.length; c++) {
            if (filtered[c].bootNum === root.currentBootNum && c < filtered.length - 1) {
                var current = filtered.splice(c, 1)[0]
                filtered.push(current)
                break
            }
        }

        for (var f = 0; f < filtered.length; f++) {
            var fe = filtered[f]
            bootEntriesModel.append({
                bootNum: fe.bootNum,
                active: fe.active,
                name: customNames[fe.bootNum] || fe.originalName,
                originalName: fe.originalName,
                isCurrent: fe.bootNum === root.currentBootNum,
                isNext: fe.bootNum === root.nextBootNum,
                isDefault: fe.bootNum === root.defaultBootNum,
                entryIcon: Utils.bootEntryIcon(fe.originalName)
            })
        }
    }

    function parseUsbDevices(output) {
        usbDevicesModel.clear()

        var parsed
        try {
            parsed = JSON.parse(output)
        } catch (e) {
            return
        }

        var devices = parsed.devices || []
        var usbBootNums = parsed.usbBootNums || []

        // Hide ALL USB-related boot entries (plugged in or stale)
        var bootNumsToHide = {}
        for (var u = 0; u < usbBootNums.length; u++)
            bootNumsToHide[usbBootNums[u]] = true

        for (var i = 0; i < devices.length; i++) {
            var dev = devices[i]
            var efiFiles = dev.efiFiles || []
            var existingBootNum = dev.existingBootNum || ""

            if (efiFiles.length === 1) {
                usbDevicesModel.append({
                    deviceName: dev.deviceName || "",
                    diskPath: dev.diskPath || "",
                    partPath: dev.partPath || "",
                    partNum: dev.partNum || 1,
                    label: dev.label || "",
                    efiPath: efiFiles[0].path || "",
                    efiName: efiFiles[0].name || "",
                    displayName: dev.deviceName || dev.label || "USB Device",
                    existingBootNum: existingBootNum
                })
            } else {
                for (var j = 0; j < efiFiles.length; j++) {
                    var eName = efiFiles[j].name || ""
                    // Skip non-x64 fallback loaders to reduce noise
                    if (eName === "BOOTIA32.EFI" || eName === "BOOTAA64.EFI")
                        continue

                    var suffix = ""
                    if (eName !== "BOOTX64.EFI")
                        suffix = " (" + eName.replace(/\.efi$/i, "") + ")"

                    usbDevicesModel.append({
                        deviceName: dev.deviceName || "",
                        diskPath: dev.diskPath || "",
                        partPath: dev.partPath || "",
                        partNum: dev.partNum || 1,
                        label: dev.label || "",
                        efiPath: efiFiles[j].path || "",
                        efiName: eName,
                        displayName: (dev.deviceName || dev.label || "USB Device") + suffix,
                        existingBootNum: existingBootNum
                    })
                }
            }
        }

        // Remove firmware boot entries that are covered by USB scan entries
        for (var k = bootEntriesModel.count - 1; k >= 0; k--) {
            if (bootNumsToHide[bootEntriesModel.get(k).bootNum])
                bootEntriesModel.remove(k)
        }
    }

    function setDefaultBoot(bootNum) {
        if (!/^[0-9A-Fa-f]{4}$/.test(bootNum)) return
        var newOrder = [bootNum]
        for (var i = 0; i < root.bootOrder.length; i++) {
            if (root.bootOrder[i] !== bootNum)
                newOrder.push(root.bootOrder[i])
        }
        executable.connectSource("pkexec efibootmgr -o " + newOrder.join(","))
    }

    function triggerSetDefault(bootNum, bootName) {
        root.selectedBootNum = bootNum
        root.selectedBootName = bootName

        if (Plasmoid.configuration.skipDefaultConfirmation) {
            setDefaultBoot(bootNum)
        } else {
            root.confirmingDefault = true
            root.confirming = true
        }
    }

    function setNextBootAndReboot(bootNum) {
        if (!/^[0-9A-Fa-f]{4}$/.test(bootNum)) {
            root.errorText = i18n("Invalid boot entry number.")
            return
        }
        root.errorText = ""
        executable.connectSource("pkexec efibootmgr -n " + bootNum)
    }

    function triggerBoot(bootNum, bootName) {
        root.selectedBootNum = bootNum
        root.selectedBootName = bootName
        root.selectedIsUsb = false

        if (Plasmoid.configuration.skipConfirmation) {
            setNextBootAndReboot(bootNum)
        } else {
            root.confirming = true
        }
    }

    function triggerUsbBoot(diskPath, partNum, efiPath, displayName, existingBootNum) {
        root.selectedBootName = displayName

        if (existingBootNum) {
            // Firmware already has a boot entry for this USB — just use it
            root.selectedBootNum = existingBootNum
            root.selectedIsUsb = false
        } else {
            // No firmware entry — will create a temporary one
            root.selectedBootNum = ""
            root.selectedIsUsb = true
            root.selectedUsbData = {
                diskPath: diskPath,
                partNum: partNum,
                efiPath: efiPath,
                label: displayName
            }
        }

        if (Plasmoid.configuration.skipConfirmation) {
            if (root.selectedIsUsb)
                executeUsbBoot()
            else
                setNextBootAndReboot(root.selectedBootNum)
        } else {
            root.confirming = true
        }
    }

    function executeUsbBoot() {
        root.errorText = ""
        var d = root.selectedUsbData
        if (!d.diskPath || !d.partNum || !d.efiPath) {
            root.errorText = i18n("Invalid USB device data.")
            return
        }
        var cmd = "pkexec bash " + root.scriptsDir + "/nextboot-usb-boot.sh"
            + " '" + d.diskPath.replace(/'/g, "") + "'"
            + " '" + String(d.partNum) + "'"
            + " '" + d.efiPath.replace(/'/g, "") + "'"
            + " '" + d.label.replace(/'/g, "") + "'"
        executable.connectSource(cmd)
    }

    function refresh() {
        root.loading = true
        root.usbLoading = true
        root.errorText = ""
        root.confirming = false
        root.confirmingDefault = false
        root.selectedIsUsb = false
        root.pendingBootOutput = ""
        root.pendingUsbOutput = ""
        root.refreshCounter++
        executable.connectSource("efibootmgr #" + root.refreshCounter)
        executable.connectSource("bash " + root.scriptsDir + "/nextboot-usb-scan.sh #" + root.refreshCounter)
    }

    Component.onCompleted: refresh()

    onExpandedChanged: {
        // A scan that is already running (e.g. on first open) is recent enough
        if (expanded && !busy) refresh()
    }

    header: PlasmaExtras.PlasmoidHeading {
        id: heading

        // The system tray already provides a title and a configure button
        readonly property bool inTray: Plasmoid.containmentDisplayHints & PlasmaCore.Types.ContainmentDrawsPlasmoidHeading

        contentItem: RowLayout {
            spacing: Kirigami.Units.smallSpacing

            PlasmaExtras.Heading {
                Layout.fillWidth: true
                Layout.leftMargin: Kirigami.Units.smallSpacing * 2
                level: 1
                text: heading.inTray ? "" : Plasmoid.title
                textFormat: Text.PlainText
                elide: Text.ElideRight
            }

            PlasmaComponents.BusyIndicator {
                Layout.preferredWidth: Kirigami.Units.iconSizes.smallMedium
                Layout.preferredHeight: Kirigami.Units.iconSizes.smallMedium
                visible: root.busy && root.view === "list"
            }

            PlasmaComponents.ToolButton {
                icon.name: "view-refresh-symbolic"
                display: PlasmaComponents.AbstractButton.IconOnly
                text: i18n("Refresh")
                enabled: !root.busy && !root.confirming
                onClicked: refresh()

                PlasmaComponents.ToolTip.text: text
                PlasmaComponents.ToolTip.visible: hovered
                PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
            }

            PlasmaComponents.ToolButton {
                icon.name: "configure-symbolic"
                display: PlasmaComponents.AbstractButton.IconOnly
                text: i18n("Configure\u2026")
                visible: !heading.inTray
                onClicked: Plasmoid.internalAction("configure").trigger()

                PlasmaComponents.ToolTip.text: text
                PlasmaComponents.ToolTip.visible: hovered
                PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
            }
        }
    }

    contentItem: Item {
        ListModel {
            id: bootEntriesModel
        }

        ListModel {
            id: usbDevicesModel
        }

        P5Support.DataSource {
            id: executable
            engine: "executable"
            connectedSources: []

            onNewData: function(sourceName, data) {
                var stdout = data["stdout"] || ""
                var exitCode = data["exit code"]

                if (sourceName.indexOf("efibootmgr #") !== -1) {
                    if (isStale(sourceName)) {
                        // Superseded by a newer refresh
                    } else if (exitCode !== 0) {
                        root.errorText = i18n("Failed to read boot entries.\nEnsure efibootmgr is installed and EFI variables are accessible.")
                        root.loading = false
                    } else {
                        root.pendingBootOutput = stdout
                        root.loading = false
                        applyResults()
                    }
                } else if (sourceName.indexOf("efibootmgr -o") !== -1) {
                    if (exitCode !== 0) {
                        root.errorText = i18n("Failed to set default boot entry.\nAuthentication may have been cancelled.")
                    } else {
                        refresh()
                    }
                } else if (sourceName.indexOf("efibootmgr -n") !== -1) {
                    if (exitCode !== 0) {
                        root.errorText = i18n("Failed to set next boot entry.\nAuthentication may have been cancelled.")
                        root.confirming = false
                    } else {
                        executable.connectSource("systemctl reboot")
                    }
                } else if (sourceName.indexOf("nextboot-usb-scan.sh") !== -1) {
                    if (!isStale(sourceName)) {
                        root.pendingUsbOutput = exitCode === 0 ? stdout : ""
                        root.usbLoading = false
                        applyResults()
                    }
                } else if (sourceName.indexOf("nextboot-usb-boot.sh") !== -1) {
                    if (exitCode !== 0 || stdout.indexOf("OK:") === -1) {
                        root.errorText = i18n("Failed to create USB boot entry.\nAuthentication may have been cancelled.")
                        root.confirming = false
                    } else {
                        executable.connectSource("systemctl reboot")
                    }
                }

                disconnectSource(sourceName)
            }
        }

        P5Support.DataSource {
            id: hotplugMonitor
            engine: "hotplug"

            onSourceAdded: {
                if (root.expanded && !root.confirming) hotplugDebounce.restart()
            }
            onSourceRemoved: {
                if (root.expanded && !root.confirming) hotplugDebounce.restart()
            }
        }

        Timer {
            id: hotplugDebounce
            interval: 500
            onTriggered: refresh()
        }

        PlasmaComponents.BusyIndicator {
            anchors.centerIn: parent
            visible: root.view === "loading"
            running: visible
        }

        PlasmaExtras.PlaceholderMessage {
            id: errorMessage

            anchors.centerIn: parent
            width: parent.width - Kirigami.Units.gridUnit * 2
            visible: root.view === "error"
            text: root.errorText
            iconName: "dialog-error-symbolic"

            helpfulAction: Kirigami.Action {
                text: i18n("Retry")
                icon.name: "view-refresh-symbolic"
                onTriggered: refresh()
            }
        }

        PlasmaExtras.PlaceholderMessage {
            anchors.centerIn: parent
            width: parent.width - Kirigami.Units.gridUnit * 2
            visible: root.view === "empty"
            text: i18n("No boot entries found")
            iconName: "drive-harddisk-symbolic"
        }

        PlasmaComponents.ScrollView {
            id: scrollView

            anchors.fill: parent
            visible: root.view === "list"
            padding: Kirigami.Units.smallSpacing
            contentWidth: availableWidth
            PlasmaComponents.ScrollBar.horizontal.policy: PlasmaComponents.ScrollBar.AlwaysOff

            ColumnLayout {
                id: entriesColumn

                width: scrollView.availableWidth
                spacing: 0

                // Only label the sections when there is more than one kind of entry
                PlasmaExtras.ListSectionHeader {
                    Layout.fillWidth: true
                    visible: usbDevicesModel.count > 0 && bootEntriesModel.count > 0
                    label: i18n("Boot Options")
                }

                Repeater {
                    model: bootEntriesModel

                    delegate: PlasmaComponents.ItemDelegate {
                        id: bootDelegate

                        Layout.fillWidth: true
                        Accessible.name: model.name
                        Accessible.description: i18n("Reboot into this entry")
                        Keys.onReturnPressed: click()
                        Keys.onEnterPressed: click()
                        onClicked: triggerBoot(model.bootNum, model.name)

                        contentItem: RowLayout {
                            spacing: Kirigami.Units.smallSpacing * 2

                            Kirigami.Icon {
                                source: model.entryIcon
                                fallback: "drive-harddisk-symbolic"
                                Layout.preferredWidth: Kirigami.Units.iconSizes.medium
                                Layout.preferredHeight: Kirigami.Units.iconSizes.medium
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0

                                PlasmaComponents.Label {
                                    Layout.fillWidth: true
                                    text: model.name
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    font.bold: model.isCurrent
                                }

                                PlasmaComponents.Label {
                                    Layout.fillWidth: true
                                    text: {
                                        var parts = ["Boot" + model.bootNum]
                                        if (model.isCurrent) parts.unshift(i18n("Current"))
                                        if (model.isNext) parts.unshift(i18n("Next"))
                                        if (!model.active) parts.push(i18n("Inactive"))
                                        return parts.join(" \u00b7 ")
                                    }
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    font: Kirigami.Theme.smallFont
                                    opacity: 0.75
                                }
                            }

                            // Hints that clicking the row reboots
                            Kirigami.Icon {
                                source: "system-reboot-symbolic"
                                opacity: bootDelegate.hovered || bootDelegate.visualFocus ? 1 : 0
                                Layout.preferredWidth: Kirigami.Units.iconSizes.smallMedium
                                Layout.preferredHeight: Kirigami.Units.iconSizes.smallMedium

                                Behavior on opacity {
                                    NumberAnimation { duration: Kirigami.Units.shortDuration }
                                }
                            }

                            PlasmaComponents.ToolButton {
                                icon.name: model.isDefault ? "starred-symbolic" : "non-starred-symbolic"
                                display: PlasmaComponents.AbstractButton.IconOnly
                                text: model.isDefault ? i18n("Default boot entry") : i18n("Set as default boot entry")
                                onClicked: {
                                    if (!model.isDefault)
                                        triggerSetDefault(model.bootNum, model.name)
                                }

                                PlasmaComponents.ToolTip.text: text
                                PlasmaComponents.ToolTip.visible: hovered
                                PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
                            }
                        }
                    }
                }

                PlasmaExtras.ListSectionHeader {
                    Layout.fillWidth: true
                    visible: usbDevicesModel.count > 0
                    label: i18n("USB Devices")
                }

                Repeater {
                    model: usbDevicesModel

                    delegate: PlasmaComponents.ItemDelegate {
                        id: usbDelegate

                        Layout.fillWidth: true
                        Accessible.name: model.displayName
                        Accessible.description: i18n("Reboot into this entry")
                        Keys.onReturnPressed: click()
                        Keys.onEnterPressed: click()
                        onClicked: triggerUsbBoot(model.diskPath, model.partNum,
                                                  model.efiPath, model.displayName,
                                                  model.existingBootNum)

                        contentItem: RowLayout {
                            spacing: Kirigami.Units.smallSpacing * 2

                            Kirigami.Icon {
                                source: "drive-removable-media-usb-symbolic"
                                Layout.preferredWidth: Kirigami.Units.iconSizes.medium
                                Layout.preferredHeight: Kirigami.Units.iconSizes.medium
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0

                                PlasmaComponents.Label {
                                    Layout.fillWidth: true
                                    text: model.displayName
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                }

                                PlasmaComponents.Label {
                                    Layout.fillWidth: true
                                    text: model.label ? model.label + " \u00b7 " + model.partPath : model.partPath
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    font: Kirigami.Theme.smallFont
                                    opacity: 0.75
                                }
                            }

                            // Hints that clicking the row reboots
                            Kirigami.Icon {
                                source: "system-reboot-symbolic"
                                opacity: usbDelegate.hovered || usbDelegate.visualFocus ? 1 : 0
                                Layout.preferredWidth: Kirigami.Units.iconSizes.smallMedium
                                Layout.preferredHeight: Kirigami.Units.iconSizes.smallMedium

                                Behavior on opacity {
                                    NumberAnimation { duration: Kirigami.Units.shortDuration }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Confirmation view
        ColumnLayout {
            id: confirmView

            anchors.centerIn: parent
            width: parent.width - Kirigami.Units.gridUnit * 2
            visible: root.view === "confirm"
            spacing: Kirigami.Units.largeSpacing

            Kirigami.Icon {
                Layout.alignment: Qt.AlignHCenter
                source: root.confirmingDefault ? "starred-symbolic"
                      : root.selectedIsUsb ? "drive-removable-media-usb-symbolic"
                      : "system-reboot-symbolic"

                Layout.preferredWidth: Kirigami.Units.iconSizes.huge
                Layout.preferredHeight: Kirigami.Units.iconSizes.huge
            }

            PlasmaComponents.Label {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignHCenter
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: root.confirmingDefault
                    ? i18n("Set <b>%1</b> as default?", root.selectedBootName)
                    : i18n("Reboot into <b>%1</b>?", root.selectedBootName)
            }

            PlasmaComponents.Label {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignHCenter
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                font: Kirigami.Theme.smallFont
                opacity: 0.7
                text: root.confirmingDefault
                    ? i18n("This will change the default boot order")
                    : root.selectedIsUsb
                        ? i18n("A temporary boot entry will be created for this USB device")
                        : i18n("Boot%1 will be set as the next boot entry", root.selectedBootNum)
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: Kirigami.Units.largeSpacing

                PlasmaComponents.Button {
                    text: i18n("Cancel")
                    icon.name: "dialog-cancel-symbolic"
                    onClicked: {
                        root.confirming = false
                        root.confirmingDefault = false
                    }
                }

                PlasmaComponents.Button {
                    text: root.confirmingDefault ? i18n("Set Default") : i18n("Reboot Now")
                    icon.name: root.confirmingDefault ? "starred-symbolic" : "system-reboot-symbolic"
                    onClicked: {
                        if (root.confirmingDefault) {
                            setDefaultBoot(root.selectedBootNum)
                            root.confirming = false
                            root.confirmingDefault = false
                        } else if (root.selectedIsUsb) {
                            executeUsbBoot()
                        } else {
                            setNextBootAndReboot(root.selectedBootNum)
                        }
                    }
                }
            }
        }
    }
}
