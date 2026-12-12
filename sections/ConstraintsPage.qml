import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Where this machine is actually weak.
//
// The four domain pages each answer "how is my CPU / RAM / disk / network".
// None of them can answer "which of those is the problem", because none of them
// can see the other three. That question is the reason to merge the plugins at
// all, so it gets its own page.
//
// Every row is scored on one shared 0..1 severity scale (sections/Constraints.js),
// which is what makes CPU heat and disk space comparable in the first place. The
// same scores drive the bar icon, so what the icon is showing you is always the
// top row here.
Item {
    id: root
    required property var host
    width: parent ? parent.width : 0
    implicitHeight: column.implicitHeight

    readonly property color ink: Commons.Color.popups.text
    readonly property color inkDim: Util.alpha(ink, 0.66)
    readonly property color card: Util.alpha(ink, 0.05)
    readonly property color cardEdge: Util.alpha(ink, 0.15)

    // Domains worst first. The ranking is the finding, so the page is ordered
    // by it rather than by a fixed CPU/RAM/Disk/Net order that would bury it.
    // Recomputed only while the page is on screen, and only when a severity
    // actually moves. A sort inside a Repeater's model binding returns a new
    // array identity on every evaluation, which tears down all four cards —
    // and it was doing that every couple of seconds behind a page nobody was
    // looking at.
    property var ranked: []
    function rerank() {
        if (!root.visible) return
        var list = []
        for (var i = 0; i < host.domains.length; i++) if (host.domains[i]) list.push(host.domains[i])
        list.sort(function (a, b) { return b.concern - a.concern })
        if (list.length === root.ranked.length) {
            var same = true
            for (var j = 0; j < list.length; j++) if (list[j] !== root.ranked[j]) { same = false; break }
            if (same) return
        }
        root.ranked = list
    }
    onVisibleChanged: root.rerank()
    Component.onCompleted: root.rerank()
    Timer { interval: 2000; running: root.visible; repeat: true; onTriggered: root.rerank() }
    // One colour scale for severity, independent of any domain's own tint, so
    // a red bar means the same thing in every row on the page.
    function severityColor(severity) {
        if (severity >= 0.85) return Commons.Color.urgent
        if (severity >= 0.62) return Qt.rgba(0.92, 0.66, 0.25, 1)
        if (severity >= 0.34) return Qt.rgba(0.85, 0.80, 0.35, 1)
        return Util.alpha(root.ink, 0.45)
    }
    function severityWord(severity) {
        return severity >= 0.85 ? 'CRITICAL' : severity >= 0.62 ? 'TIGHT'
             : severity >= 0.34 ? 'NOTICEABLE' : 'COMFORTABLE'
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
    component MiniBtn: Rectangle {
        id: mb
        property string label: ''
        property bool active: false
        property color accent: root.ink
        signal clicked()
        implicitWidth: mbText.implicitWidth + 10
        implicitHeight: 20
        radius: 6
        color: mb.active ? Qt.alpha(mb.accent, Style.selectedFillAlpha)
             : mbArea.containsMouse ? Style.hoverFill : Style.normalFill
        border.color: mb.active ? mb.accent
                    : mbArea.containsMouse ? Style.hoverBorderColor : Style.normalBorderColor
        Text {
            id: mbText
            anchors.centerIn: parent
            text: mb.label
            color: mb.active ? root.ink : root.inkDim
            font.pixelSize: 9
            font.bold: mb.active
            textFormat: Text.PlainText
        }
        MouseArea {
            id: mbArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: mb.clicked()
        }
    }

    Column {
        id: column
        width: parent.width
        spacing: 9

        Column {
            width: parent.width
            spacing: 4
            Heading { text: host.allClear ? 'NOTHING IS TIGHT' : 'BIGGEST CONSTRAINT'; font.letterSpacing: 1.5 }
            Row {
                spacing: 10
                Text {
                    text: root.ranked.length ? root.ranked[0].sectionTitle.toUpperCase() : '—'
                    color: root.ranked.length ? root.ranked[0].tint : root.ink
                    font.pixelSize: 26
                    font.bold: true
                    font.letterSpacing: 1
                    textFormat: Text.PlainText
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: !root.ranked.length ? ''
                          : host.allClear ? 'is the closest to a limit, and it is not close'
                          : root.ranked[0].topConstraint ? root.ranked[0].constraintLabel + ' · ' + root.ranked[0].constraintValue : ''
                    color: root.ink
                    font.pixelSize: 15
                    textFormat: Text.PlainText
                }
            }
            Label {
                width: parent.width
                wrapMode: Text.WordWrap
                text: !root.ranked.length ? ''
                      : host.allClear ? 'No reading on this machine has reached the point of costing you something you would notice. The rows below are still ranked, so you can see what would give first.'
                      : root.ranked[0].topConstraint ? root.ranked[0].topConstraint.detail : ''
            }
            Label {
                width: parent.width
                wrapMode: Text.WordWrap
                font.pixelSize: 10
                text: host.barAuto ? 'The bar icon is following this and will move on its own when something else becomes tighter.'
                                   : 'The bar icon is pinned to ' + (host.barDomain ? host.barDomain.sectionTitle : host.barSource)
                                     + ', so it will not move. Right-click the icon to put it back on auto.'
            }
            // Five-domain comparative severity strip: click any chip to jump straight in.
            Row {
                width: parent.width
                spacing: 8
                Repeater {
                    model: root.ranked
                    Rectangle {
                        id: stripItem
                        required property var modelData
                        required property int index
                        readonly property bool hot: stripHover.hovered
                        width: (column.width - 8 * Math.max(0, root.ranked.length - 1)) / Math.max(1, root.ranked.length)
                        height: 28
                        radius: 8
                        color: stripItem.hot ? Qt.alpha(modelData.tint, 0.14) : root.card
                        border.color: stripItem.index === 0 ? Qt.alpha(modelData.tint, 0.55)
                                    : stripItem.hot ? Qt.alpha(modelData.tint, 0.45) : root.cardEdge
                        Behavior on color { ColorAnimation { duration: 120 } }
                        HoverHandler { id: stripHover }
                        Rectangle {
                            anchors.left: parent.left
                            anchors.bottom: parent.bottom
                            anchors.leftMargin: 6
                            anchors.bottomMargin: 3
                            width: (parent.width - 12) * Math.max(0.03, Math.min(1, Number(stripItem.modelData.concern) || 0))
                            height: 2
                            radius: 1
                            color: root.severityColor(stripItem.modelData.concern)
                        }
                        Text {
                            anchors.left: parent.left; anchors.leftMargin: 8
                            anchors.verticalCenter: parent.verticalCenter; anchors.verticalCenterOffset: -1
                            text: '#' + (stripItem.index + 1) + ' ' + stripItem.modelData.sectionTitle.toUpperCase()
                            color: stripItem.modelData.tint
                            font.pixelSize: 10
                            font.bold: true
                            font.letterSpacing: 0.8
                            textFormat: Text.PlainText
                        }
                        Text {
                            anchors.right: parent.right; anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter; anchors.verticalCenterOffset: -1
                            text: Math.round((Number(stripItem.modelData.concern) || 0) * 100) + '%'
                            color: root.severityColor(stripItem.modelData.concern)
                            font.family: Style.font.family
                            font.pixelSize: 10
                            font.bold: true
                            textFormat: Text.PlainText
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: host.showPage(host.domainKeys[host.domains.indexOf(stripItem.modelData)])
                        }
                    }
                }
            }
        }

        // Two columns of domains. Stacked, five blocks needed 1042 px of a
        // 960 px laptop screen; side by side they need three rows instead of
        // five and fit with room to spare. The worst domain is still first,
        // top-left, because the list is ranked before it is laid out.
        Flow {
            width: column.width
            spacing: 10
        Repeater {
            model: root.ranked
            Rectangle {
                id: block
                required property var modelData
                required property int index
                readonly property string key: host.domainKeys[host.domains.indexOf(modelData)]
                readonly property string snoozeRem: host.snoozeRemaining(key)
                readonly property bool hovered: blockHover.hovered
                width: (column.width - 10) / 2
                height: inner.implicitHeight + 24
                radius: 14
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0; color: block.index === 0 ? Qt.alpha(modelData.tint, block.hovered ? 0.14 : 0.09) : block.hovered ? Qt.alpha(modelData.tint, 0.08) : root.card }
                    GradientStop { position: 1; color: root.card }
                }
                border.color: block.index === 0 ? Qt.alpha(modelData.tint, block.hovered ? 0.85 : 0.6) : block.hovered ? Qt.alpha(modelData.tint, 0.45) : root.cardEdge
                border.width: block.index === 0 ? 2 : 1
                Behavior on border.color { ColorAnimation { duration: 140 } }
                HoverHandler { id: blockHover }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: host.showPage(block.key)
                }

                Column {
                    id: inner
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 6

                    Item {
                        width: parent.width
                        height: Math.max(headRow.implicitHeight, cSnooze.implicitHeight)
                        Row {
                            id: headRow
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 8
                            Text {
                                text: String(block.index + 1)
                                color: root.inkDim
                                font.pixelSize: 12
                                font.bold: true
                                width: 14
                                textFormat: Text.PlainText
                            }
                            Heading {
                                text: block.modelData.sectionTitle.toUpperCase()
                                font.pixelSize: 13
                                font.letterSpacing: 1.5
                                color: block.modelData.tint
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                font.pixelSize: 10
                                text: block.modelData.stale ? 'recorder offline'
                                                            : block.modelData.headline + ' ' + block.modelData.tag
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.severityWord(block.modelData.concern)
                                color: root.severityColor(block.modelData.concern)
                                font.pixelSize: 9
                                font.bold: true
                                font.letterSpacing: 1
                                textFormat: Text.PlainText
                            }
                        }
                        Row {
                            id: cSnooze
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 4
                            MiniBtn {
                                visible: block.snoozeRem === ''
                                accent: block.modelData.tint
                                label: 'Snooze 15m'
                                onClicked: host.snoozeDomain(block.key, 15)
                            }
                            MiniBtn {
                                visible: block.snoozeRem === ''
                                accent: block.modelData.tint
                                label: '1h'
                                onClicked: host.snoozeDomain(block.key, 60)
                            }
                            MiniBtn {
                                visible: block.snoozeRem !== ''
                                active: true
                                accent: block.modelData.tint
                                label: 'Snoozed ' + block.snoozeRem + ' ×'
                                onClicked: host.snoozeDomain(block.key, 0)
                            }
                        }
                    }

                    Repeater {
                        // The top few only. A domain's fifth-worst reading is
                        // not a finding, and the page has to fit on one screen
                        // to be read at a glance at all. The slice is cached on
                        // the section, so the delegates are not rebuilt on
                        // every binding evaluation.
                        model: block.modelData.topConstraints
                        Row {
                            required property var modelData
                            width: inner.width
                            spacing: 10

                            // The bar is the comparison. Reading down the page,
                            // the eye ranks the weaknesses before it reads a
                            // single number.
                            Rectangle {
                                width: 4
                                height: 28
                                radius: 2
                                anchors.verticalCenter: parent.verticalCenter
                                color: Util.alpha(root.ink, 0.12)
                                Rectangle {
                                    width: parent.width
                                    height: Math.max(3, parent.height * modelData.severity)
                                    anchors.bottom: parent.bottom
                                    radius: 2
                                    color: root.severityColor(modelData.severity)
                                }
                            }
                            Column {
                                id: readingCol
                                width: 210
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 1
                                Text {
                                    width: parent.width
                                    // Rows that describe the setup rather than
                                    // a limit are marked, so a reader can see
                                    // why they never win the ranking.
                                    text: modelData.label + (modelData.informational ? '  (setup)' : '')
                                    color: root.ink
                                    font.pixelSize: 11
                                    font.bold: true
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                }
                                Text {
                                    // Some readings carry a whole clause, like
                                    // zram's compression ratio. Eliding keeps
                                    // them out of the explanation beside them.
                                    width: parent.width
                                    text: modelData.value
                                    color: root.severityColor(modelData.severity)
                                    font.family: Style.font.family
                                    font.pixelSize: 11
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                }
                            }
                            Text {
                                width: inner.width - 4 - 210 - 20
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.detail
                                color: root.inkDim
                                font.pixelSize: 10
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                            }
                        }
                    }

                }
            }
        }
        } // end of the two-column constraint Flow

        Label {
            width: parent.width
            wrapMode: Text.WordWrap
            font.pixelSize: 10
            text: 'One 0–1 severity scale across all five, so a full graphics card and a busy processor compare directly. Click any card for that domain\'s full dashboard.'
        }
    }
}
