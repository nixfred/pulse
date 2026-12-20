import QtQuick
import qs.Commons as Commons
import "Constraints.js" as Constraints

Item {
    id: root
    required property var host
    readonly property var lead: host.worst
    readonly property var finding: lead ? lead.topConstraint : null
    readonly property bool clear: host.allClear
    readonly property color signalColor: lead ? host.severityColor(lead.concern) : host.accent
    readonly property int rowHeight: 98
    implicitHeight: table.implicitHeight

    component Copy: Text {
        color: root.host.inkDim
        font.pixelSize: 13
        textFormat: Text.PlainText
        elide: Text.ElideRight
    }

    // Use the same colors as the graph, with neutral labels so the key
    // stays legible on light themes and on low-contrast accent colors.
    function traceKeys(d) {
        switch (d.prefix) {
        case 'cpu': return [['Busy', d.tint], ['Temp', d.heat]]
        case 'ram': return [['Used', d.tint], ['Swap', d.themeAccent]]
        case 'disk': return [['Read', d.tint], ['Write', d.themeAccent], ['Busy', d.rampWarn], ['Used', d.themeText]]
        case 'net': return [['Down', d.tint], ['Up', d.themeAccent], ['Latency', d.themeUrgent]]
        case 'gpu': return [['Busy', d.tint], ['VRAM', d.memTrace], ['Temp', d.heat]]
        }
        return []
    }

    // The diagnosis follows the actual leading reading, even when a different
    // metric is pinned to the bar. The resource rows never change order.
    Rectangle {
        id: summary
        width: Math.round(parent.width * 0.30)
        height: root.implicitHeight
        radius: 14
        color: Qt.alpha(root.signalColor, 0.065)
        border.color: Qt.alpha(root.signalColor, 0.22)

        Column {
            id: diagnosis
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 24
            spacing: 15
            Row {
                width: parent.width
                spacing: 10
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 10; height: 10; radius: 5
                    color: root.signalColor
                }
                Copy {
                    font.pixelSize: 17
                    font.weight: Font.DemiBold
                    color: host.ink
                    text: !root.lead ? 'Waiting for data' : root.clear ? 'All clear'
                        : root.lead.stale ? 'Recorder offline' : 'Highest pressure'
                }
            }
            Copy {
                width: parent.width
                font.pixelSize: 29
                font.weight: Font.DemiBold
                color: host.ink
                maximumLineCount: 2
                wrapMode: Text.Wrap
                text: !root.lead ? 'Checking recorders' : root.clear ? 'No active bottleneck'
                    : root.lead.stale ? root.lead.sectionTitle + ' data is missing'
                    : root.lead.sectionTitle + ' · ' + root.lead.constraintLabel
            }
            Copy {
                visible: !root.clear && !!root.lead && !root.lead.stale
                width: parent.width
                font.family: Commons.Style.font.family
                color: host.ink
                font.pixelSize: 34
                font.weight: Font.Medium
                text: root.finding ? root.finding.value : ''
            }
            Copy {
                width: parent.width
                wrapMode: Text.Wrap
                maximumLineCount: 6
                font.pixelSize: 14
                lineHeight: 1.2
                text: root.clear
                    ? 'All five recorders are reporting. No resource has crossed the first pressure threshold.'
                    : root.finding ? root.finding.detail : 'Waiting for the first sample.'
            }
            Row {
                spacing: 8
                PulseButton {
                    visible: !!root.lead && !root.clear
                    text: root.lead ? 'Open ' + root.lead.sectionTitle : ''
                    accent: root.signalColor
                    selected: true
                    implicitHeight: 36
                    onClicked: host.inspect(root.lead.prefix)
                }
                PulseButton {
                    text: 'All constraints'
                    selected: root.clear
                    implicitHeight: 36
                    onClicked: host.showPage('constraints')
                }
            }
        }

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 24
            spacing: 12
            Rectangle { width: parent.width; height: 1; color: host.rule }
            Copy {
                color: host.ink
                text: 'Last hour'
                font.pixelSize: 15
                font.weight: Font.DemiBold
            }
            Copy {
                width: parent.width
                wrapMode: Text.Wrap
                maximumLineCount: 3
                lineHeight: 1.15
                text: Constraints.lastHourMover(host.domains)
            }
        }
    }

    Column {
        id: table
        x: summary.width + 24
        width: parent.width - x
        Item {
            height: 50
            width: parent.width
            Copy {
                anchors.verticalCenter: parent.verticalCenter
                text: 'Resources'
                color: host.ink
                font.pixelSize: 18
                font.weight: Font.DemiBold
            }
            Row {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4
                Repeater {
                    model: [{name:'1 hour', span:3600}, {name:'24 hours', span:86400}, {name:'7 days', span:604800}]
                    PulseButton {
                        required property var modelData
                        flat: true
                        text: modelData.name
                        selected: host.overviewRange === modelData.span
                        onClicked: host.overviewRange = modelData.span
                    }
                }
            }
        }
        Repeater {
            model: host.domains
            Rectangle {
                id: resource
                required property var modelData
                readonly property var domain: modelData
                readonly property bool leading: root.lead === domain && !root.clear
                readonly property color severity: host.severityColor(domain.concern)
                readonly property string snoozed: host.snoozeRemaining(domain.prefix)
                readonly property bool highlighted: hover.hovered || activeFocus
                width: table.width
                height: root.rowHeight
                color: highlighted ? Qt.alpha(host.ink, 0.07)
                    : leading ? Qt.alpha(severity, 0.055) : 'transparent'
                border.color: activeFocus ? host.ink : 'transparent'
                radius: 8
                Behavior on color { ColorAnimation { duration: 140 } }
                Rectangle { width: parent.width; height: 1; color: host.rule }
                activeFocusOnTab: true
                Accessible.role: Accessible.Button
                Accessible.name: 'Open ' + domain.sectionTitle + ', ' + domain.headline + ', ' + domain.constraintLabel
                Accessible.onPressAction: host.inspect(domain.prefix)
                Keys.onReturnPressed: host.inspect(domain.prefix)
                Keys.onSpacePressed: host.inspect(domain.prefix)
                HoverHandler { id: hover; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: host.inspect(resource.domain.prefix) }

                Loader {
                    x: 7
                    anchors.verticalCenter: parent.verticalCenter
                    width: 62; height: 62
                    sourceComponent: resource.domain.cardChip
                }
                Column {
                    x: 80
                    width: 186
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4
                    Copy {
                        width: parent.width
                        font.weight: Font.DemiBold
                        color: host.ink
                        text: resource.domain.sectionTitle + (resource.snoozed ? '  ·  ' + resource.snoozed + ' muted'
                              : host.barDomain === resource.domain ? (host.barAuto ? '  ·  Auto' : '  ·  Pinned') : '')
                    }
                    Copy {
                        width: parent.width
                        color: host.ink
                        text: resource.domain.stale ? 'Offline' : resource.domain.headline
                        font.family: Commons.Style.font.family
                        font.pixelSize: 22
                        font.weight: Font.DemiBold
                    }
                    Copy {
                        width: parent.width
                        text: resource.domain.stale ? 'No recent sample' : resource.domain.tag
                        font.pixelSize: 11
                    }
                }
                Loader {
                    id: graph
                    anchors.left: parent.left
                    anchors.leftMargin: 276
                    anchors.right: metric.left
                    anchors.rightMargin: 20
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.verticalCenterOffset: visible ? -10 : 0
                    height: 58
                    sourceComponent: resource.domain.cardGraph
                    visible: !resource.domain.stale && !!item && item.points.length > 0
                }
                Row {
                    anchors.left: graph.left
                    anchors.top: graph.bottom
                    anchors.topMargin: 4
                    spacing: 14
                    visible: graph.visible && graph.width > 235
                    Repeater {
                        model: root.traceKeys(resource.domain)
                        Row {
                            required property var modelData
                            spacing: 5
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 10; height: 3; radius: 1
                                color: parent.modelData[1]
                            }
                            Copy { text: parent.modelData[0]; font.pixelSize: 11 }
                        }
                    }
                }
                Copy {
                    visible: !graph.visible
                    width: graph.width
                    anchors.centerIn: graph
                    horizontalAlignment: Text.AlignHCenter
                    text: resource.domain.stale ? 'Recorder offline' : 'Waiting for samples'
                }
                Column {
                    id: metric
                    anchors.right: parent.right
                    anchors.rightMargin: 32
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(220, table.width * 0.225)
                    spacing: 6
                    Copy {
                        width: parent.width
                        color: host.ink
                        font.weight: resource.leading ? Font.DemiBold : Font.Normal
                        text: resource.domain.constraintLabel
                    }
                    Copy {
                        width: parent.width
                        text: resource.domain.constraintValue
                              + (resource.domain.prefix === 'disk' && resource.domain.runwayText
                                 ? ' · ' + resource.domain.runwayText : '')
                    }
                    Rectangle {
                        width: parent.width
                        height: 4; radius: 2
                        color: host.rule
                        Rectangle {
                            width: parent.width * resource.domain.concern
                            height: parent.height; radius: 2
                            color: resource.severity
                            Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                    }
                }
                Canvas {
                    width: 16; height: 18
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    property color stroke: resource.highlighted ? host.ink : host.inkDim
                    onStrokeChanged: requestPaint()
                    onPaint: {
                        var c = getContext('2d')
                        c.reset(); c.beginPath(); c.lineWidth = 1.7; c.strokeStyle = stroke
                        c.moveTo(5, 4); c.lineTo(10, 9); c.lineTo(5, 14); c.stroke()
                    }
                }
            }
        }
    }
}
