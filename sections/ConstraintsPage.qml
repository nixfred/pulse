import QtQuick
import QtQuick.Controls as Controls
import "Constraints.js" as Constraints

// By default track the leader. Selecting a resource locks the detail view
// to that resource even if new samples change its place in the ranking.
Item {
    id: root
    required property var host
    property var selected: null
    readonly property var subject: selected || host.worst
    readonly property var ranked: host.domains.slice().sort(function(a, b) {
        return b.concern - a.concern
    })
    implicitHeight: 554

    component Copy: Text {
        font.pixelSize: 13
        color: root.host.inkDim
        textFormat: Text.PlainText
        elide: Text.ElideRight
    }

    Column {
        id: ranking
        width: Math.round(parent.width * 0.355)
        spacing: 6
        Item {
            width: parent.width
            height: 44
            Copy {
                anchors.verticalCenter: parent.verticalCenter
                text: 'Pressure ranking'
                font.pixelSize: 19
                font.weight: Font.DemiBold
                color: host.ink
            }
            PulseButton {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: 'Follow highest'
                selected: !root.selected
                onClicked: root.selected = null
            }
        }
        // Stable delegates retain focus as readings change.
        Repeater {
            model: host.domains.length
            Rectangle {
                id: entry
                required property int index
                readonly property var domain: root.ranked[index]
                readonly property bool current: root.subject === domain
                readonly property color tint: host.severityColor(domain.concern)
                width: ranking.width
                height: 94
                radius: 10
                color: area.containsMouse || activeFocus ? Qt.alpha(host.ink, 0.09)
                     : current ? Qt.alpha(tint, 0.10) : host.card
                border.color: activeFocus ? host.ink : current ? Qt.alpha(tint, 0.54) : 'transparent'
                activeFocusOnTab: true
                Accessible.role: Accessible.Button
                Accessible.name: domain.sectionTitle + ' ' + domain.constraintLabel
                Accessible.onPressAction: root.selected = domain
                Keys.onReturnPressed: root.selected = domain
                Keys.onSpacePressed: root.selected = domain
                MouseArea {
                    id: area
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.selected = entry.domain
                }
                Copy {
                    x: 14; y: 14
                    text: (entry.index + 1) + '   ' + entry.domain.sectionTitle
                    font.pixelSize: 15
                    font.weight: Font.DemiBold
                    color: host.ink
                }
                Copy {
                    x: 148; y: 16
                    text: entry.domain.stale ? 'Offline' : Constraints.band(entry.domain.concern)
                    font.capitalization: Font.Capitalize
                    color: host.ink
                }
                SnoozeControls {
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    y: 10
                    host: root.host
                    domain: entry.domain.prefix
                }
                Copy {
                    x: 14; y: 45
                    width: parent.width - 28
                    text: entry.domain.constraintLabel + '   ·   ' + entry.domain.constraintValue
                }
                Rectangle {
                    x: 14; y: 74
                    width: parent.width - 28
                    height: 5; radius: 3
                    color: host.rule
                    Rectangle {
                        width: parent.width * entry.domain.concern
                        height: parent.height; radius: 3
                        color: entry.tint
                    }
                }
            }
        }
    }
    Column {
        x: ranking.width + 26
        width: parent.width - x
        spacing: 8
        Item {
            width: parent.width
            height: 44
            Copy {
                anchors.verticalCenter: parent.verticalCenter
                color: host.ink
                font.pixelSize: 19
                font.weight: Font.DemiBold
                text: root.subject.sectionTitle + ' readings'
            }
            PulseButton {
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                text: 'Open ' + root.subject.sectionTitle
                selected: true
                onClicked: host.inspect(root.subject.prefix)
            }
        }
        Copy {
            width: parent.width
            text: 'Longer bars mean more pressure. Setup details stay out of the ranking.'
        }
        ListView {
            id: readings
            width: parent.width
            height: root.implicitHeight - y
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            Controls.ScrollBar.vertical: Controls.ScrollBar {}
            // Keep the scroll position on live updates, reset it on selection.
            property var resource: root.subject
            onResourceChanged: positionViewAtBeginning()
            model: resource.constraints.length
            delegate: Item {
                id: reading
                required property int index
                readonly property var sample: readings.resource.constraints[index]
                width: readings.width - 12
                height: Math.max(70, explanation.implicitHeight + 28, details.implicitHeight + 22)
                visible: !!sample
                Rectangle { width: parent.width; height: 1; color: host.rule }
                Column {
                    id: details
                    x: 0
                    width: Math.round(parent.width * 0.32)
                    spacing: 5
                    anchors.verticalCenter: parent.verticalCenter
                    Copy {
                        width: parent.width
                        text: reading.sample ? reading.sample.label : ''
                        font.weight: Font.DemiBold
                        color: host.ink
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                    }
                    Copy {
                        width: parent.width
                        text: reading.sample ? (reading.sample.informational ? 'Setup · ' : '') + reading.sample.value : ''
                        font.pixelSize: 12
                    }
                    Rectangle {
                        width: parent.width
                        height: 4; radius: 2
                        visible: !!reading.sample && !reading.sample.informational
                        color: host.rule
                        Rectangle {
                            width: reading.sample ? parent.width * reading.sample.severity : 0
                            height: parent.height; radius: 2
                            color: host.severityColor(reading.sample ? reading.sample.severity : 0)
                        }
                    }
                }
                Copy {
                    id: explanation
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width * 0.68 - 22
                    wrapMode: Text.Wrap
                    lineHeight: 1.18
                    text: reading.sample ? reading.sample.detail : ''
                }
            }
        }
    }
}
