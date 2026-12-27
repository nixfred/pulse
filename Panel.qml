import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "sections"
import "Model.js" as Model
import "sections/Constraints.js" as Constraints

// Live domain state stays mounted for the bar. Only the open page builds its UI.
Panel {
    id: root
    moduleName: 'nixfred.pulse'
    ipcTarget: 'nixfred.pulse'
    manageIpc: false
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight

    property string active: 'overview'
    property bool chooseMode: false
    // A status line is a reply to something you just did, so it expires. Left
    // standing it becomes furniture, and the next person to open the panel
    // reads a stale answer to a question they never asked.
    property string actionStatus: ''
    onActionStatusChanged: if (actionStatus !== '') statusExpiry.restart()
    Timer { id: statusExpiry; interval: 8000; onTriggered: root.actionStatus = '' }
    readonly property var pages: [
        {key: 'overview',    label: 'Overview'},
        {key: 'constraints', label: 'Constraints'},
        {key: 'cpu',      label: 'CPU'},
        {key: 'ram',      label: 'RAM'},
        {key: 'disk',     label: 'Disk'},
        {key: 'net',      label: 'Network'},
        {key: 'gpu',      label: 'GPU'},
        {key: 'settings', label: 'Settings'},
        {key: 'about',    label: 'About'}
    ]
    readonly property var domains: [cpuSection, ramSection, diskSection, netSection, gpuSection]
    readonly property var domainKeys: ['cpu', 'ram', 'disk', 'net', 'gpu']

    readonly property color ink: Commons.Color.popups.text
    readonly property color inkDim: Util.alpha(ink, 0.76)
    readonly property color accent: Commons.Color.accent
    readonly property color card: Util.alpha(ink, 0.045)
    readonly property color rule: Util.alpha(ink, 0.13)
    readonly property int pageIndex: Math.max(0, Model.pageIndex(root.pages, root.active))
    property int overviewRange: 3600
    function severityColor(value) {
        if (value >= Constraints.HIGH) return Commons.Color.urgent
        if (value >= Constraints.LOW) return Commons.Color.warning || '#d7a439'
        return root.accent
    }
    // Snooze: temporarily mute a noisy domain (compile, backup, model pull) so
    // Auto lets other domains take the bar without pinning another one forever.
    property real nowMs: Date.now()
    function isSnoozed(key) {
        var map = root.setting('snoozed', null)
        if (!map || typeof map !== 'object') return false
        var until = Number(map[key] || 0)
        return isFinite(until) && until > root.nowMs
    }
    function snoozeRemaining(key) {
        var map = root.setting('snoozed', null)
        if (!map || typeof map !== 'object') return ''
        var rem = Number(map[key] || 0) - root.nowMs
        if (!isFinite(rem) || rem <= 0) return ''
        var mins = Math.ceil(rem / 60000)
        if (mins >= 60) {
            var h = Math.floor(mins / 60), m = mins % 60
            return m ? (h + 'h ' + m + 'm') : (h + 'h')
        }
        return mins + 'm'
    }
    function activeSnoozes() {
        var out = {}
        for (var i = 0; i < root.domainKeys.length; i++) {
            var k = root.domainKeys[i]
            var rem = root.snoozeRemaining(k)
            if (rem !== '') out[k] = rem
        }
        return out
    }
    function snoozeDomain(key, minutes) {
        if (root.domainKeys.indexOf(key) < 0) {
            root.actionStatus = 'No such domain: ' + key
            return
        }
        var now = Date.now()
        var current = root.setting('snoozed', null)
        var next = {}
        if (current && typeof current === 'object') {
            for (var k in current) {
                var ts = Number(current[k] || 0)
                if (isFinite(ts) && ts > now && k !== key) next[k] = ts
            }
        }
        var mins = Math.max(0, Math.min(480, Math.round(Number(minutes) || 0)))
        if (mins > 0) next[key] = now + mins * 60000
        root.nowMs = now
        var saved = root.setSetting('snoozed', next)
        root.refreshAutoKey()
        var s = root.sectionFor(key)
        if (!saved) return
        var title = s ? s.sectionTitle : key.toUpperCase()
        root.actionStatus = mins > 0 ? ('Snoozed ' + title + ' on the bar for ' + mins + ' min.') : ('Unsnoozed ' + title + '.')
    }

    // The domain with the least headroom. Each section scores itself 0..1 in
    // its own terms — busy for the CPU, missing headroom for RAM and disk,
    // lost signal for the network — and offline always scores 1, because a
    // recorder that stopped is the most important thing on the panel.
    readonly property var worst: {
        var pick = null
        for (var i = 0; i < root.domains.length; i++) {
            var d = root.domains[i]
            if (!d) continue
            if (!pick || d.concern > pick.concern) pick = d
        }
        return pick
    }
    // Same ranking as `worst`, but skipping any domain the user snoozed. If all
    // five are snoozed, falls back to `worst` so the bar always shows something.
    readonly property var activeWorst: {
        var _tick = root.nowMs
        var pick = null
        for (var i = 0; i < root.domains.length; i++) {
            var d = root.domains[i]
            if (!d || root.isSnoozed(d.prefix)) continue
            if (!pick || d.concern > pick.concern) pick = d
        }
        return pick || root.worst
    }

    // Subtle bar accent pulse when any non-snoozed domain crosses HIGH (0.85)
    // while the panel is closed. Pure visual border accent; no popup spam.
    property bool highPulseActive: false
    property color highPulseTint: Commons.Color.urgent
    property var prevConcerns: ({})
    Timer { id: highPulseTimer; interval: 6000; onTriggered: root.highPulseActive = false }
    onOpenedChanged: if (opened) root.highPulseActive = false
    function checkHighCrossing() {
        var enabled = root.setting('pulseOnHigh', true) !== false
        var prev = root.prevConcerns || {}
        var next = {}
        for (var i = 0; i < root.domains.length; i++) {
            var d = root.domains[i]
            if (!d) continue
            var k = d.prefix
            var cur = Number(d.concern) || 0
            next[k] = cur
            if (enabled && !root.opened && !d.stale && !root.isSnoozed(k)
                && prev[k] !== undefined && prev[k] < Constraints.HIGH && cur >= Constraints.HIGH) {
                root.highPulseTint = d.tint
                root.highPulseActive = true
                highPulseTimer.restart()
            }
        }
        root.prevConcerns = next
    }

    // What the single bar icon shows. 'auto' is the default and the point of
    // the merge: the icon becomes whichever domain is currently the biggest
    // constraint, and says so. Anything else is a pin the user chose from the
    // right-click chooser, and it stays put.
    readonly property string barSource: {
        var stored = String(root.setting('barSource', 'auto'))
        return stored === 'auto' || root.domainKeys.indexOf(stored) >= 0 ? stored : 'auto'
    }
    readonly property bool barAuto: root.barSource === 'auto'
    // Auto follows `activeWorst`, but not instantly. Two domains sitting a hair
    // apart would otherwise trade the icon back and forth every few seconds,
    // which reads as a fault rather than as information. The leader has to be
    // clearly ahead to take it — except when a recorder goes offline, or when
    // the current domain is snoozed.
    readonly property real switchMargin: 0.08
    property string autoKey: ''
    readonly property var autoDomain: root.sectionFor(root.autoKey) || root.activeWorst
    function refreshAutoKey() {
        root.nowMs = Date.now()
        root.checkHighCrossing()
        var leader = root.activeWorst
        if (!leader) return
        var current = root.sectionFor(root.autoKey)
        var muted = current && root.isSnoozed(current.prefix) && !root.isSnoozed(leader.prefix)
        root.autoKey = Model.nextAutoKey(current, leader, muted, root.switchMargin)
    }
    Component.onCompleted: root.refreshAutoKey()
    onActiveWorstChanged: Qt.callLater(root.refreshAutoKey)
    Timer { interval: 2000; running: true; repeat: true; onTriggered: root.refreshAutoKey() }

    readonly property var barDomain: root.barAuto ? root.autoDomain : (root.sectionFor(root.barSource) || root.autoDomain)
    readonly property string barKey: root.barDomain ? root.barDomain.prefix : 'cpu'
    // True when nothing on the machine has reached the point of costing you
    // something you would notice.
    readonly property bool allClear: !!root.worst && !root.worst.stale && root.worst.concern < Constraints.LOW
    readonly property bool barAllClear: !!root.activeWorst && !root.activeWorst.stale && root.activeWorst.concern < Constraints.LOW
    readonly property var barReadout: Model.barReadout(root.barDomain, root.barAuto, root.barAllClear,
        root.barDomain ? Constraints.shortLabel(root.barDomain.topConstraint) : '')
    readonly property string barCaption: root.barReadout.full
    readonly property string barLabel: root.barAuto ? 'Auto' : (barDomain ? barDomain.sectionTitle : barSource)
    readonly property string barSummary: {
        var d = root.barDomain
        if (!d) return 'Waiting for recorders'
        if (!root.barAuto) return 'Bar pinned to ' + d.sectionTitle + '  ·  ' + d.tag
        var count = Object.keys(root.activeSnoozes()).length
        return 'Auto follows ' + d.sectionTitle
            + (count === root.domains.length ? '  ·  All snoozed, showing highest pressure'
               : count > 0 ? '  ·  ' + count + ' snoozed' : '')
    }
    function pinBar(key, mode) {
        // Anything that is not auto or a real domain would persist into
        // shell.json and leave the panel saying "pinned to bogus" with the icon
        // silently behaving as auto and no control able to clear it.
        if (key !== 'auto' && root.domainKeys.indexOf(key) < 0) {
            root.actionStatus = 'No such readout: ' + key
            return
        }
        var patch = {barSource: key}
        var s = root.sectionFor(key)
        if (s && mode !== undefined && mode !== null)
            patch[key + '.displayMode'] = Math.round(Model.clamp(mode, 0, s.modeCount - 1))
        return root.saveSettings(patch)
    }
    function setSetting(key, value) {
        var patch = {}
        patch[key] = value
        return root.saveSettings(patch)
    }
    function saveSettings(patch) {
        var next = Object.assign({}, root.settings, patch)
        root.settings = next
        // updateEntryInline returns false when it cannot find this widget's
        // entry — which happens when the layout stores it as a bare string
        // rather than an object, a form the bar itself accepts. The panel
        // would show the change and lose it on the next restart, so say so
        // rather than letting it look saved.
        var saved = root.bar && root.bar.shell
                  ? root.bar.shell.updateEntryInline(root.moduleName, root.settings) !== false
                  : false
        if (!saved) root.actionStatus = 'Changed for now, but it could not be saved to shell.json.'
        return saved
    }
    function showPage(key) {
        if (Model.pageIndex(root.pages, key) < 0) return false
        root.chooseMode = false
        root.active = key
        return true
    }
    function openSection(key) {
        if (root.showPage(key)) root.open()
    }
    function inspect(key) {
        var s = root.sectionFor(key)
        if (s) s.tab = 0
        root.showPage(key)
    }
    readonly property int liveRecorders: {
        var live = 0
        for (var i = 0; i < root.domains.length; i++) if (root.domains[i] && !root.domains[i].stale) live++
        return live
    }
    readonly property string uptimeLabel: {
        var s = cpuSection && cpuSection.cpu && cpuSection.cpu.uptime ? Math.floor(Number(cpuSection.cpu.uptime)) : 0
        if (!s || s < 60) return ''
        var d = Math.floor(s / 86400), h = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60)
        return d > 0 ? 'up ' + d + 'd ' + h + 'h' : h > 0 ? 'up ' + h + 'h ' + m + 'm' : 'up ' + m + 'm'
    }
    function status() {
        return JSON.stringify({
            opened: root.opened, active: root.active, version: root.version,
            chooseMode: root.chooseMode, barSource: root.barSource, barKey: root.barKey,
            barCaption: root.barCaption, barText: root.barReadout.caption, snoozed: root.activeSnoozes(),
            highPulseActive: root.highPulseActive,
            // Content geometry, so a caller can crop a screenshot to the panel
            // without guessing where it ends.
            panelWidth: panel.contentWidth, panelHeight: panel.contentHeight,
            contentNeeded: Math.ceil(shell.implicitHeight * shell.scale), availableHeight: Math.round(panel.availableCardHeight),
            naturalHeight: Math.ceil(shell.implicitHeight), contentScale: shell.scale,
            availableWidth: Math.round(panel.availableCardWidth),
            panelX: Math.round(panel.cardOrigin.x), panelY: Math.round(panel.cardOrigin.y),
            // What the entry reserves on the bar, and what it actually draws.
            // The first must never be smaller than the second, or the widget
            // paints over its neighbour.
            barReserved: Math.round(button.implicitWidth), barDrawn: Math.round(barRow.implicitWidth + button.horizontalInset),
            panelPad: panel.padding,
            cpu: cpuSection.status ? JSON.parse(cpuSection.status()) : null,
            ram: ramSection.status ? JSON.parse(ramSection.status()) : null,
            disk: diskSection.status ? JSON.parse(diskSection.status()) : null,
            net: netSection.status ? JSON.parse(netSection.status()) : null,
            gpu: gpuSection.status ? JSON.parse(gpuSection.status()) : null
        })
    }

    property string version: ''
    property int preferredWidth: Math.round(Math.max(1200, Math.min(1580, panel.availableCardWidth - 60)))
    FileView {
        id: manifestFile
        path: decodeURIComponent(String(Qt.resolvedUrl('manifest.json')).replace(/^file:\/\//, ''))
        printErrors: false
        onLoaded: { try { root.version = String(JSON.parse(text()).version || '') } catch (e) {} }
    }

    IpcHandler {
        target: 'nixfred.pulse'
        function open(): void { root.chooseMode = false; root.open() }
        function close(): void { root.close() }
        function toggle(): void { root.chooseMode = false; root.toggle() }
        function status(): string { return root.status() }
        function modes(): void { root.chooseMode = true; root.open() }
        function settings(): void { root.chooseMode = false; root.active = 'settings'; root.open() }
        function constraints(): void { root.chooseMode = false; root.active = 'constraints'; root.open() }
        // Put the icon back on auto, or pin it, without opening the panel.
        function pin(page: string): void { root.pinBar(String(page || 'auto'), null) }
        // Temporarily mute a noisy domain from auto-switching (minutes=0 clears).
        function snooze(page: string, minutes: int): void { root.snoozeDomain(String(page || ''), minutes) }
        // Jump straight to one domain's dashboard — the replacement for the
        // four plugins' separate `open` calls.
        function show(page: string): void { root.openSection(String(page || 'overview')) }
        function panelWidth(value: int): void { root.preferredWidth = Math.max(640, value) }
        function showTab(page: string, value: int): void {
            root.openSection(String(page || 'overview'))
            var s = root.sectionFor(String(page || ''))
            if (s) s.tab = Model.clamp(value, 0, s.lastTab)
        }
        function display(page: string, value: int): void {
            var s = root.sectionFor(String(page || ''))
            if (s) s.setMode(value)
        }
        function historyRange(page: string, value: int): void {
            var s = root.sectionFor(String(page || ''))
            if (s && [3600, 86400, 604800].indexOf(value) >= 0) s.range = value
        }
    }
    function sectionFor(key) {
        var i = root.domainKeys.indexOf(key)
        return i < 0 ? null : root.domains[i]
    }

    // ---- bar entry ---------------------------------------------------
    // ONE icon. That is the whole point of the merge: not four chips sharing a
    // button, but a single readout that is always showing you the thing that
    // matters most right now. The chip itself is the constrained domain's own
    // chip, so the shape and colour change with it.
    WidgetButton {
        id: button
        anchors.fill: parent
        bar: root.bar
        labelVisible: false
        hasVisualContent: true
        readonly property int horizontalInset: vertical ? 0 : 4
        fixedWidth: vertical ? -1 : barRow.implicitWidth + horizontalInset
        // Without this, a left or right bar sizes the button from the hidden
        // label — about one text line — while the content is a chip plus two
        // stacked lines, and the entry collapses.
        fixedHeight: vertical ? barRow.implicitHeight + 12 : -1
        tooltipText: {
            // The version leads the tooltip so the running release is one hover away,
            // read from manifest.json like everywhere else it appears.
            var name = 'Pulse' + (root.version !== '' ? ' v' + root.version : '')
            var lines = [root.barAuto ? name + ' · following the biggest constraint'
                                      : name + ' · pinned to ' + (root.barDomain ? root.barDomain.sectionTitle : root.barSource)]
            lines.push(root.barCaption)
            for (var i = 0; i < root.domains.length; i++) {
                var d = root.domains[i]
                if (!d) continue
                var snz = root.snoozeRemaining(d.prefix)
                lines.push((d === root.barDomain ? '▸ ' : '  ') + d.sectionTitle + (snz ? ' [snoozed ' + snz + ']' : '') + ': '
                           + (d.stale ? 'telemetry offline'
                                      : d.headline + ' ' + d.tag + '  —  ' + d.constraintLabel + ' ' + d.constraintValue))
            }
            lines.push('Left-click: dashboard · Right-click: choose the readout')
            return lines.join('\n')
        }
        onPressed: function (b) {
            if (b === Qt.RightButton) { root.chooseMode = true; root.open() }
            else { root.chooseMode = false; root.active = 'overview'; root.toggle() }
        }
        // The entry is allowed to change width as the reading changes, but it
        // must never draw outside the width it reserves, or it paints over its
        // neighbour on the bar. Two things guarantee that:
        //
        //   * the Loader sits directly in the Row. It used to be wrapped in an
        //     Item whose width came from the Loader's implicitWidth while the
        //     Loader was anchored centerIn to that same Item — a sizing loop,
        //     which can resolve to zero and drop the chip out of the measured
        //     width entirely.
        //   * the caption is bounded. Constraint labels carry a mount path on
        //     the Disk domain ("FREE SPACE ON /HOME/PI/GOOGLE"), so an
        //     unbounded caption could ask the bar to re-lay out by a hundred
        //     pixels between one sample and the next.
        //
        // A left or right bar is one chip wide, so there the headline goes
        // under the chip, on two lines and shrunk to the bar's width, and the
        // caption is left to the tooltip. Side by side, the row was wider
        // than the bar and was cut off at both edges.
        readonly property int captionCeiling: 110
        Rectangle {
            id: highPulseRing
            anchors.fill: parent
            anchors.margins: 1
            radius: 7
            color: Qt.alpha(root.highPulseTint, 0.14)
            border.width: 1.5
            border.color: root.highPulseTint
            visible: root.highPulseActive
            opacity: 0.9
            SequentialAnimation on opacity {
                running: root.highPulseActive
                loops: Animation.Infinite
                NumberAnimation { to: 0.18; duration: 480 }
                NumberAnimation { to: 0.92; duration: 480 }
            }
        }
        Grid {
            id: barRow
            anchors.centerIn: parent
            columns: button.vertical ? 1 : 2
            columnSpacing: 1
            rowSpacing: 2
            horizontalItemAlignment: Grid.AlignHCenter
            verticalItemAlignment: Grid.AlignVCenter
            Loader {
                id: chipLoader
                // The GPU has a separate VRAM gauge to the right of its die.
                width: button.vertical ? 28 : root.barKey === 'gpu' ? 25 : 22
                height: button.vertical ? 25 : 22
                // Keyed on the domain so the chip is rebuilt when the icon
                // switches, rather than a stale one being re-bound.
                sourceComponent: root.barDomain ? root.barDomain.barChip : null
            }
            Column {
                spacing: 0
                // Wider than the bar at 8 px, a headline breaks at its last
                // space ("18.5" over "GiB"), never inside a unit as word
                // wrapping does ("1 Gbit/" over "s").
                FontMetrics {
                    id: headlineMetrics
                    font.family: Style.font.family
                    font.pixelSize: 8
                    font.bold: true
                }
                Text {
                    id: barHeadline
                    text: {
                        if (!button.vertical || !root.barDomain) return root.barReadout.value
                        const reading = root.barDomain.headline
                        return headlineMetrics.boundingRect(reading).width > button.barSize - 2
                             ? reading.replace(/ (?=\S+$)/, '\n') : reading
                    }
                    color: root.barForeground
                    font.family: Style.font.family
                    font.pixelSize: button.vertical ? 10 : 12
                    font.bold: true
                    elide: Text.ElideRight
                    width: button.vertical ? button.barSize - 2 : Math.min(implicitWidth, button.captionCeiling)
                    horizontalAlignment: button.vertical ? Text.AlignHCenter : Text.AlignLeft
                    maximumLineCount: button.vertical ? 2 : 1
                    fontSizeMode: button.vertical ? Text.HorizontalFit : Text.FixedSize
                    minimumPixelSize: 6
                    textFormat: Text.PlainText
                }
                Text {
                    id: barCaptionText
                    text: root.barReadout.caption
                    color: !root.barDomain ? root.barForeground
                         : root.barAuto && !root.barDomain.stale && root.barDomain.concern >= Constraints.LOW
                         ? root.severityColor(root.barDomain.concern) : root.barDomain.barCaptionInk
                    visible: !button.vertical
                    font.family: barHeadline.font.family
                    font.pixelSize: 8
                    font.bold: true
                    elide: Text.ElideRight
                    width: Math.min(implicitWidth, button.captionCeiling)
                    textFormat: Text.PlainText
                }
            }
        }
    }

    component Label: Text {
        color: root.inkDim
        font.pixelSize: 12
        textFormat: Text.PlainText
    }
    // Pages are created the first time they are shown and kept while they
    // remain the current page, including through the close fade. Building
    // every dashboard on click is what made the popup take seconds to appear;
    // tearing them down on close made it take seconds to go. The bar only
    // needs the four section objects below, which hold readings, not trees.
    component PageLoader: Loader {
        property string pageKey: ''
        property bool chooser: false
        width: parent ? parent.width : 0
        readonly property bool onPage: chooser ? root.chooseMode : (!root.chooseMode && root.active === pageKey)
        active: onPage && (root.opened || item !== null)
        height: item ? item.implicitHeight : 0
        onLoaded: if (item) item.width = Qt.binding(function () { return width })
    }
    // Header and page navigation stay in one row, including on the laptop.
    component Navigation: Item {
        id: nav
        implicitHeight: 46

        Row {
            id: brand
            anchors.verticalCenter: parent.verticalCenter
            spacing: 9
            Canvas {
                width: 36; height: 34
                property color strokeTint: root.accent
                onStrokeTintChanged: requestPaint()
                onPaint: {
                    var c = getContext('2d')
                    c.reset()
                    c.strokeStyle = strokeTint
                    c.lineWidth = 2.7
                    c.lineCap = 'round'
                    c.lineJoin = 'round'
                    c.beginPath()
                    c.moveTo(2, 18); c.lineTo(9, 18); c.lineTo(13, 10)
                    c.lineTo(18, 29); c.lineTo(23, 4); c.lineTo(27, 18)
                    c.lineTo(34, 18); c.stroke()
                }
            }
            Text {
                text: 'Pulse'
                anchors.verticalCenter: parent.verticalCenter
                color: root.ink
                font.pixelSize: 23
                font.weight: Font.Bold
            }
        }
        Row {
            anchors.left: brand.right
            anchors.leftMargin: 26
            height: parent.height
            spacing: 2
            Repeater {
                model: root.pages
                PulseButton {
                    id: entry
                    required property var modelData
                    required property int index
                    readonly property var domain: root.sectionFor(modelData.key)
                    readonly property bool alert: !!domain && domain.concern >= Constraints.LOW
                    anchors.verticalCenter: parent.verticalCenter
                    flat: true
                    width: [99, 117, 68, 68, 68, 96, 68, 92, 76][index]
                    height: 36
                    text: modelData.label
                    textSize: 13
                    selected: !root.chooseMode && modelData.key === root.active
                    onClicked: root.showPage(modelData.key)
                    Rectangle {
                        visible: entry.alert
                        anchors.right: parent.right
                        anchors.rightMargin: 5
                        y: 7
                        width: 6; height: 6; radius: 3
                        color: entry.alert ? root.severityColor(entry.domain.concern) : 'transparent'
                    }
                }
            }
        }
        Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 16
            Label {
                visible: nav.width >= 1240
                anchors.verticalCenter: parent.verticalCenter
                color: root.liveRecorders === root.domains.length ? root.inkDim : root.ink
                text: root.liveRecorders + ' of ' + root.domains.length + ' live'
                      + (root.uptimeLabel && nav.width >= 1380 ? '   ·   ' + root.uptimeLabel : '')
            }
            PulseButton {
                width: 154
                text: root.chooseMode ? 'Back to dashboard' : 'Bar  ·  ' + root.barLabel
                selected: root.chooseMode
                onClicked: root.chooseMode = !root.chooseMode
            }
        }
        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: 1
            color: root.rule
        }
    }

    KeyboardPanel {
        id: panel
        anchorItem: button
        owner: root
        bar: root.bar
        open: root.opened
        focusTarget: body
        contentWidth: panel.fittedContentWidth(root.preferredWidth)
        contentHeight: panel.fittedContentHeight(Math.ceil(shell.implicitHeight * shell.scale))
        Item {
            id: body
            anchors.fill: parent
            focus: true
            Keys.onEscapePressed: {
                if (root.chooseMode) root.chooseMode = false
                else if (netSection.typingInput) netSection.cancelPassword()
                else root.close()
            }
            Keys.onPressed: function (event) {
                if (root.chooseMode) return
                if (netSection && netSection.typingInput) return
                if (event.key === Qt.Key_Left && event.modifiers === Qt.NoModifier) {
                    root.active = root.pages[Math.max(0, root.pageIndex - 1)].key
                    event.accepted = true
                } else if (event.key === Qt.Key_Right && event.modifiers === Qt.NoModifier) {
                    root.active = root.pages[Math.min(root.pages.length - 1, root.pageIndex + 1)].key
                    event.accepted = true
                } else if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9 && event.modifiers === Qt.NoModifier) {
                    var idx = event.key - Qt.Key_1
                    if (idx < root.pages.length) {
                        root.active = root.pages[idx].key
                        event.accepted = true
                    }
                }
            }
            Rectangle { anchors.fill: parent; anchors.margins: -10; radius: 14; color: Commons.Color.popups.background }

            // Lay out at the native logical width. Only unusually small
            // displays or oversized type need a final proportional fit.
            Column {
                id: shell
                width: Math.max(1160, body.width)
                spacing: 12
                transformOrigin: Item.TopLeft
                readonly property real fitWidth: Math.min(1, Math.max(1, body.width) / width)
                readonly property real fitHeight: panel.availableCardHeight > 0
                    ? Math.max(1, panel.availableCardHeight - panel.verticalContentInset) / Math.max(1, implicitHeight) : 1
                scale: Math.min(fitWidth, fitHeight)
                x: Math.max(0, Math.floor((body.width - width * scale) / 2))

                Navigation { width: parent.width }

                PageLoader {
                    pageKey: 'constraints'
                    sourceComponent: Component { ConstraintsPage { host: root } }
                }
                PageLoader {
                    pageKey: 'overview'
                    sourceComponent: Component { OverviewPage { host: root } }
                }
                CpuSection {
                    id: cpuSection
                    host: root
                    width: parent.width
                    visible: !root.chooseMode && root.active === 'cpu'
                    height: visible ? implicitHeight : 0
                }
                RamSection {
                    id: ramSection
                    host: root
                    width: parent.width
                    visible: !root.chooseMode && root.active === 'ram'
                    height: visible ? implicitHeight : 0
                }
                DiskSection {
                    id: diskSection
                    host: root
                    width: parent.width
                    visible: !root.chooseMode && root.active === 'disk'
                    height: visible ? implicitHeight : 0
                }
                NetSection {
                    id: netSection
                    host: root
                    width: parent.width
                    visible: !root.chooseMode && root.active === 'net'
                    height: visible ? implicitHeight : 0
                }
                GpuSection {
                    id: gpuSection
                    host: root
                    width: parent.width
                    visible: !root.chooseMode && root.active === 'gpu'
                    height: visible ? implicitHeight : 0
                }
                PageLoader {
                    pageKey: 'settings'
                    sourceComponent: Component { SettingsPage { host: root } }
                }
                PageLoader {
                    pageKey: 'about'
                    sourceComponent: Component { AboutPage { host: root } }
                }

                PageLoader {
                    chooser: true
                    sourceComponent: Component { ChooserPage { host: root } }
                }

                Rectangle { width: parent.width; height: 1; color: root.rule }
                Item {
                    width: parent.width
                    height: 18
                    Label {
                        width: parent.width - keysHint.width - 12
                        elide: Text.ElideRight
                        text: root.actionStatus || (root.chooseMode
                            ? 'Select a readout to pin it. Snooze only affects Auto.'
                            : root.barSummary)
                        color: root.actionStatus ? root.ink : root.inkDim
                    }
                    Label {
                        id: keysHint
                        anchors.right: parent.right
                        text: (root.chooseMode ? 'Esc  Back' : '1 to 9  Jump     ← →  Switch     Esc  Close')
                              + (root.version ? '     ·     v' + root.version : '')
                    }
                }
            }
        }
    }
}
