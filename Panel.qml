import QtQuick
import QtQuick.Controls
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "sections"
import "Model.js" as Model
import "sections/Constraints.js" as Constraints

// Pulse — one plugin for CPU, RAM, Disk and Network.
//
// The four Pulse plugins each grew the same shape: a chip in the bar, a popup
// with an Overview, a hogs table, a lab of raw numbers and an About. Four
// widgets meant four bar entries competing for width and four popups to open
// before you knew what the machine was doing. This merges them without giving
// anything up: the top page answers "how is the machine" in one glance, and
// each domain keeps its entire original dashboard behind its own name.
//
// Nothing was summarised away. sections/*Section.qml hold the original panels'
// own code; this file only owns the bar row, the page switcher and the two new
// pages (Overview and Settings) that only exist because the four are together.
Panel {
    id: root
    moduleName: 'nixfred.pulse'
    ipcTarget: 'nixfred.pulse'
    manageIpc: false
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight

    // The page on screen. 'overview' is the summary of all four; the four
    // domain keys each show that plugin's whole dashboard; settings and about
    // are the merged pages.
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

    // Theme roles. One decision — the popup text colour — drives the whole
    // surface, exactly as each of the four plugins did on its own, so the
    // merged chrome sits in the same visual language as the ported bodies.
    readonly property color ink: Commons.Color.popups.text
    readonly property color inkDim: Util.alpha(ink, 0.66)
    readonly property color card: Util.alpha(ink, 0.05)
    readonly property color cardEdge: Util.alpha(ink, 0.15)
    readonly property color rule: Util.alpha(ink, 0.14)

    readonly property int pageIndex: {
        for (var i = 0; i < root.pages.length; i++)
            if (root.pages[i].key === root.active) return i
        return 0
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
        root.setSetting('snoozed', next)
        root.refreshAutoKey()
        var s = root.sectionFor(key)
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
        if (!current || leader === current) { root.autoKey = leader.prefix; return }
        if (root.isSnoozed(current.prefix) && !root.isSnoozed(leader.prefix)) { root.autoKey = leader.prefix; return }
        if (leader.stale && !current.stale) { root.autoKey = leader.prefix; return }
        if (leader.concern > current.concern + root.switchMargin) root.autoKey = leader.prefix
    }
    Component.onCompleted: root.refreshAutoKey()
    Timer { interval: 2000; running: true; repeat: true; onTriggered: root.refreshAutoKey() }

    readonly property var barDomain: root.barAuto ? root.autoDomain : (root.sectionFor(root.barSource) || root.autoDomain)
    readonly property string barKey: root.barDomain ? root.barDomain.prefix : 'cpu'
    // In auto mode the second line names the constraint, because the whole
    // promise is that you can tell what changed without opening anything. When
    // pinned it names the readout, because then you already know the domain.
    // True when nothing on the machine has reached the point of costing you
    // something you would notice.
    readonly property bool allClear: !!root.worst && !root.worst.stale && root.worst.concern < Constraints.LOW
    readonly property bool barAllClear: !!root.activeWorst && !root.activeWorst.stale && root.activeWorst.concern < Constraints.LOW
    readonly property string barCaption: {
        if (!root.barDomain) return 'WAITING FOR TELEMETRY'
        if (root.barDomain.stale) return root.barDomain.sectionTitle.toUpperCase() + ' · OFFLINE'
        if (!root.barAuto) return root.barDomain.sectionTitle.toUpperCase() + ' · ' + root.barDomain.tag
        // Naming a "constraint" that scores 0.004 makes the icon sound alarmed
        // about nothing. When nothing (unsnoozed) is tight, say so.
        if (root.barAllClear) return 'ALL CLEAR'
        return root.barDomain.sectionTitle.toUpperCase() + ' · ' + Constraints.shortLabel(root.barDomain.topConstraint)
    }
    function pinBar(key, mode) {
        // Anything that is not auto or a real domain would persist into
        // shell.json and leave the panel saying "pinned to bogus" with the icon
        // silently behaving as auto and no control able to clear it.
        if (key !== 'auto' && root.domainKeys.indexOf(key) < 0) {
            root.actionStatus = 'No such readout: ' + key
            return
        }
        root.setSetting('barSource', key)
        if (key !== 'auto') {
            var s = root.sectionFor(key)
            if (s && mode !== undefined && mode !== null) s.setMode(mode)
        }
    }
    function setSetting(key, value) {
        var next = {}
        for (var k in root.settings) next[k] = root.settings[k]
        next[key] = value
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
    function openSection(key) { root.chooseMode = false; root.active = key; root.open() }
    function showPage(key) { root.active = key }
    function resetScroll() { if (scroller) scroller.contentY = 0 }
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
            barCaption: root.barCaption, snoozed: root.activeSnoozes(),
            highPulseActive: root.highPulseActive,
            // Content geometry, so a caller can crop a screenshot to the panel
            // without guessing where it ends.
            panelWidth: panel.contentWidth, panelHeight: panel.contentHeight,
            // What the page actually needs versus the room the screen gives it. A
            // page scrolls exactly when contentNeeded exceeds availableHeight.
            contentNeeded: Math.round(shell.implicitHeight), availableHeight: Math.round(panel.availableCardHeight), availableWidth: Math.round(panel.availableCardWidth),
            panelX: Math.round(panel.cardOrigin.x), panelY: Math.round(panel.cardOrigin.y),
            // What the entry reserves on the bar, and what it actually draws.
            // The first must never be smaller than the second, or the widget
            // paints over its neighbour.
            barReserved: Math.round(button.implicitWidth), barDrawn: Math.round(barRow.implicitWidth + 12),
            panelPad: panel.padding,
            cpu: cpuSection.status ? JSON.parse(cpuSection.status()) : null,
            ram: ramSection.status ? JSON.parse(ramSection.status()) : null,
            disk: diskSection.status ? JSON.parse(diskSection.status()) : null,
            net: netSection.status ? JSON.parse(netSection.status()) : null,
            gpu: gpuSection.status ? JSON.parse(gpuSection.status()) : null
        })
    }

    property string version: ''
    // Width is what buys height back: the paged tables, the Wi-Fi list, the
    // interface cards, the thread grid and the storage-lab tiles all lay out in
    // columns, so a wider panel is a shorter one. 1240 px is the floor that
    // keeps every fixed page inside a 1000 px-tall laptop screen; on a bigger
    // display take up to 2000, which is what puts seven interface cards in two
    // rows instead of four. An IPC panelWidth() call overrides the binding.
    property int preferredWidth: Math.round(Math.max(1240, Math.min(2000, panel.availableCardWidth - 60)))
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
    // chip, so the shape and colour change with it, and the caption underneath
    // names the domain and what is constraining it.
    WidgetButton {
        id: button
        anchors.fill: parent
        bar: root.bar
        labelVisible: false
        hasVisualContent: true
        fixedWidth: vertical ? -1 : barRow.implicitWidth + 12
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
            columnSpacing: 5
            rowSpacing: 2
            horizontalItemAlignment: Grid.AlignHCenter
            verticalItemAlignment: Grid.AlignVCenter
            Loader {
                id: chipLoader
                // Keyed on the domain so the chip is rebuilt when the icon
                // switches, rather than a stale one being re-bound.
                sourceComponent: root.barDomain ? root.barDomain.barChip : null
            }
            Column {
                spacing: 0
                // Wider than the bar at 8 px, a headline breaks at its last
                // space ("18.5" over "GiB"), never inside a unit as word
                // wrapping does ("1 Gbit/" over "s").
                TextMetrics {
                    id: headlineMetrics
                    font.family: Style.font.family
                    font.pixelSize: 8
                    font.bold: true
                    text: root.barDomain ? root.barDomain.headline : '—'
                }
                Text {
                    id: barHeadline
                    text: button.vertical && headlineMetrics.width > button.barSize - 2
                          ? headlineMetrics.text.replace(/ (?=\S+$)/, '\n') : headlineMetrics.text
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
                    text: root.barCaption
                    color: root.barDomain ? root.barDomain.barCaptionInk : root.barForeground
                    visible: !button.vertical
                    font.pixelSize: 7
                    font.letterSpacing: 0.6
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
    component Heading: Text {
        color: root.ink
        font.pixelSize: 15
        font.bold: true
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
    component Action: Rectangle {
        id: act
        property string text: ''
        property bool selected: false
        property color accent: root.ink
        property bool hasDot: false
        property color dotColor: root.ink
        property bool dotAlert: false
        signal clicked()
        implicitWidth: tabRow.implicitWidth + 24
        implicitHeight: 34
        radius: 9
        color: act.selected ? Qt.alpha(accent, Style.selectedFillAlpha) : area.containsMouse ? Style.hoverFill : Style.normalFill
        border.color: act.selected ? accent : area.containsMouse ? Style.hoverBorderColor : Style.normalBorderColor
        Behavior on color { ColorAnimation { duration: 120 } }
        Behavior on border.color { ColorAnimation { duration: 120 } }
        Row {
            id: tabRow
            anchors.centerIn: parent
            spacing: 7
            Rectangle {
                visible: act.hasDot
                width: 6; height: 6; radius: 3
                anchors.verticalCenter: parent.verticalCenter
                color: act.dotColor
                opacity: act.selected || act.dotAlert ? 1 : 0.85
                SequentialAnimation on opacity {
                    running: root.opened && act.hasDot && act.dotAlert
                    loops: Animation.Infinite
                    NumberAnimation { to: 0.25; duration: 600 }
                    NumberAnimation { to: 1.0; duration: 600 }
                }
            }
            Text {
                id: caption
                anchors.verticalCenter: parent.verticalCenter
                text: act.text
                color: act.selected ? root.ink : root.inkDim
                font.pixelSize: 12
                font.bold: act.selected
                textFormat: Text.PlainText
            }
        }
        MouseArea {
            id: area
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: act.clicked()
        }
    }

    KeyboardPanel {
        id: panel
        anchorItem: button
        owner: root
        bar: root.bar
        open: root.opened
        focusTarget: body
        // Both dimensions are handed the content's real size. KeyboardPanel
        // fits them to the screen itself (bar and margins already subtracted),
        // and pre-clamping here is what makes a panel scroll while the screen
        // still has room.
        contentWidth: panel.fittedContentWidth(root.preferredWidth)
        contentHeight: panel.fittedContentHeight(shell.implicitHeight)
        Item {
            id: body
            anchors.fill: parent
            focus: true
            Keys.onEscapePressed: { if (root.chooseMode) root.chooseMode = false; else root.close() }
            Keys.onPressed: function (event) {
                if (root.chooseMode) return
                if (netSection && netSection.typingInput) return
                if (event.key === Qt.Key_Left) {
                    root.active = root.pages[Math.max(0, root.pageIndex - 1)].key
                    event.accepted = true
                } else if (event.key === Qt.Key_Right) {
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

            Flickable {
                id: scroller
                anchors.fill: parent
                clip: true
                interactive: contentHeight > height
                contentWidth: width
                contentHeight: shell.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                flickDeceleration: 6000
                maximumFlickVelocity: 2600
                ScrollBar.vertical: ScrollBar {
                    policy: scroller.contentHeight > scroller.height ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                    width: 6
                }
                onVisibleChanged: if (!visible) contentY = 0

                Column {
                    id: shell
                    // The gutter is reserved unconditionally. Deriving it from
                    // "is the content taller than the viewport" was a binding
                    // loop: contentHeight is this Column's implicit height,
                    // which comes from children whose wrapped text height
                    // depends on this width. A page landing within 10px of the
                    // fitted height would drop the gutter, re-wrap a
                    // paragraph, shrink below the viewport and flip back.
                    width: scroller.width - 10
                    spacing: 14

                    // Header: brand waveform mark, product title with live version
                    // badge, and the verdict pill of whichever page you are on.
                    Item {
                        width: parent.width
                        height: headerRow.implicitHeight
                        Row {
                            id: headerRow
                            anchors.left: parent.left
                            anchors.right: verdictPill.left
                            anchors.rightMargin: 12
                            spacing: 12
                            // Crisp Pulse ECG telemetry mark (painted once per tint change).
                            Rectangle {
                                width: 38; height: 38; radius: 10
                                anchors.verticalCenter: parent.verticalCenter
                                color: Qt.alpha(verdictPill.subjectTint, 0.12)
                                border.color: Qt.alpha(verdictPill.subjectTint, 0.48)
                                Canvas {
                                    id: brandMark
                                    anchors.fill: parent
                                    property color strokeTint: verdictPill.subjectTint
                                    onStrokeTintChanged: requestPaint()
                                    onPaint: {
                                        var c = getContext('2d'), w = width, h = height, mid = h * 0.54
                                        c.reset(); c.clearRect(0, 0, w, h)
                                        c.strokeStyle = strokeTint
                                        c.lineWidth = 2.0
                                        c.lineCap = 'round'; c.lineJoin = 'round'
                                        c.beginPath()
                                        c.moveTo(5, mid)
                                        c.lineTo(11, mid)
                                        c.lineTo(14.5, mid - 3.5)
                                        c.lineTo(17.5, mid + 5.5)
                                        c.lineTo(21, mid - 10.5)
                                        c.lineTo(24.5, mid + 7)
                                        c.lineTo(27.5, mid)
                                        c.lineTo(w - 5, mid)
                                        c.stroke()
                                    }
                                }
                            }
                            Column {
                                width: Math.max(180, parent.width - 50)
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 3
                                Row {
                                    spacing: 10
                                    Heading {
                                        text: {
                                            if (root.chooseMode) return 'PULSE'
                                            var s = root.sectionFor(root.active)
                                            return s ? s.sectionTitle.toUpperCase() + ' PULSE' : 'PULSE'
                                        }
                                        font.pixelSize: 19
                                        font.letterSpacing: 3
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    Rectangle {
                                        visible: root.version !== ''
                                        width: verBadge.implicitWidth + 14
                                        height: 20
                                        radius: 10
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: Qt.alpha(verdictPill.subjectTint, 0.14)
                                        border.color: Qt.alpha(verdictPill.subjectTint, 0.45)
                                        Text {
                                            id: verBadge
                                            anchors.centerIn: parent
                                            text: 'v' + root.version
                                            color: root.ink
                                            font.family: Style.font.family
                                            font.pixelSize: 10
                                            font.bold: true
                                            font.letterSpacing: 0.5
                                            textFormat: Text.PlainText
                                        }
                                    }
                                }
                                Label {
                                    width: parent.width
                                    elide: Text.ElideRight
                                    text: {
                                        if (root.chooseMode) return 'Choose what the bar icon shows.'
                                        var s = root.sectionFor(root.active)
                                        return s ? s.sectionBlurb : 'CPU, memory, storage, network and graphics in one place.'
                                    }
                                    font.pixelSize: 11
                                }
                            }
                        }
                        Rectangle {
                            id: verdictPill
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.min(340, Math.max(176, verdictRow.implicitWidth + 32))
                            height: 34
                            radius: 17
                            // On a domain page the pill speaks for that domain.
                            // On Overview, Settings or About it speaks for the
                            // unhappiest domain, which is the reading you most
                            // need to see without choosing a page first.
                            readonly property var subject: root.chooseMode ? root.worst : (root.sectionFor(root.active) || root.worst)
                            readonly property color subjectTint: subject ? subject.tint : root.ink
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0; color: Qt.alpha(verdictPill.subjectTint, 0.20) }
                                GradientStop { position: 1; color: Qt.alpha(verdictPill.subjectTint, 0.08) }
                            }
                            border.color: Qt.alpha(subjectTint, 0.55)
                            Row {
                                id: verdictRow
                                anchors.centerIn: parent
                                spacing: 8
                                Item {
                                    width: 10; height: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 10; height: 10; radius: 5
                                        color: Qt.alpha(verdictPill.subjectTint, 0.28)
                                    }
                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 6; height: 6; radius: 3
                                        color: verdictPill.subjectTint
                                        SequentialAnimation on opacity {
                                            running: root.opened && !!verdictPill.subject && !verdictPill.subject.stale
                                            loops: Animation.Infinite
                                            NumberAnimation { to: 0.3; duration: 900 }
                                            NumberAnimation { to: 1; duration: 900 }
                                        }
                                    }
                                }
                                Label {
                                    // On a domain page this is that domain's own
                                    // phrase. Everywhere else it names the actual
                                    // constraint, so the pill can never say
                                    // "cruising" while Constraints says critical.
                                    width: Math.min(implicitWidth, 290)
                                    elide: Text.ElideRight
                                    text: {
                                        if (!verdictPill.subject) return 'WAITING FOR TELEMETRY'
                                        if (root.sectionFor(root.active) && !root.chooseMode) return verdictPill.subject.verdict
                                        if (root.allClear) return 'ALL CLEAR'
                                        return verdictPill.subject.sectionTitle.toUpperCase() + ' · ' + verdictPill.subject.constraintLabel.toUpperCase()
                                    }
                                    color: root.ink
                                    font.pixelSize: 10
                                    font.letterSpacing: 0.8
                                    font.bold: true
                                }
                            }
                        }
                    }

                    // Page switcher with live per-domain status LEDs + quiet system vitals on right.
                    Item {
                        visible: !root.chooseMode
                        width: parent.width
                        height: visible ? navRow.implicitHeight : 0
                        Row {
                            id: navRow
                            anchors.left: parent.left
                            spacing: 7
                            Repeater {
                                model: root.pages
                                Action {
                                    required property int index
                                    required property var modelData
                                    readonly property var dom: root.sectionFor(modelData.key)
                                    text: modelData.label
                                    selected: root.active === modelData.key
                                    accent: dom ? dom.tint : verdictPill.subjectTint
                                    hasDot: !!dom
                                    dotColor: dom ? (dom.stale ? Commons.Color.urgent : dom.tint) : root.ink
                                    dotAlert: !!dom && (dom.stale || dom.concern >= 0.85)
                                    onClicked: root.active = modelData.key
                                }
                            }
                        }
                        Row {
                            visible: parent.width - navRow.implicitWidth > 180
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 8
                            Rectangle {
                                width: 6; height: 6; radius: 3
                                anchors.verticalCenter: parent.verticalCenter
                                color: root.liveRecorders === root.domains.length ? verdictPill.subjectTint : Commons.Color.urgent
                            }
                            Label {
                                font.pixelSize: 10
                                font.family: Style.font.family
                                color: root.liveRecorders === root.domains.length ? root.inkDim : Commons.Color.urgent
                                text: root.liveRecorders + '/' + root.domains.length + ' live'
                                      + (root.uptimeLabel !== '' ? '  ·  ' + root.uptimeLabel : '')
                            }
                        }
                    }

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
                    Label {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        font.pixelSize: 10
                        text: root.actionStatus || (root.chooseMode
                              ? 'Pick a readout to pin the icon, or Auto to let it follow the constraint  ·  Esc closes'
                              : (root.barAuto ? 'Icon follows the biggest constraint'
                                              : 'Icon pinned to ' + (root.barDomain ? root.barDomain.sectionTitle : root.barSource))
                                + '  ·  right-click it to change  ·  1–9 jump  ·  ← → switch  ·  Esc closes')
                    }
                }
            }
        }
    }
}
