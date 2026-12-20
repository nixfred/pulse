import QtQuick
import qs.Commons as Commons

// The same matrix works as a one-click bar picker and as the independent
// per-resource defaults in Settings. Only the picker changes the pin.
Column {
    id: root
    required property var host
    property bool defaultsOnly: false
    spacing: 16

    component Copy: Text {
        font.pixelSize: 13
        color: root.host.inkDim
        textFormat: Text.PlainText
        elide: Text.ElideRight
    }

    Item {
        visible: !root.defaultsOnly
        width: parent.width
        height: 58
        Column {
            spacing: 6
            Copy {
                text: 'Bar readout'
                font.pixelSize: 21
                font.weight: Font.DemiBold
                color: host.ink
            }
            Copy { text: 'Pin a reading below or let Auto follow the highest pressure.' }
        }
        PulseButton {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: host.barAuto ? 'Auto · ' + (host.barDomain ? host.barDomain.sectionTitle : 'Waiting') : 'Switch to Auto'
            selected: host.barAuto
            height: 36
            onClicked: host.pinBar('auto', null)
        }
    }

    Row {
        width: parent.width
        spacing: 12
        Repeater {
            model: host.domains
            Column {
                id: group
                required property var modelData
                readonly property string key: modelData.prefix
                width: (root.width - 4 * 12) / 5
                spacing: 7
                Item {
                    width: parent.width
                    height: 38
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 8; height: 8; radius: 4
                        color: group.modelData.stale ? Commons.Color.urgent : group.modelData.tint
                    }
                    Copy {
                        anchors.verticalCenter: parent.verticalCenter
                        x: 17
                        text: group.modelData.sectionTitle
                        color: host.ink
                        font.weight: Font.DemiBold
                        font.pixelSize: 16
                    }
                    Copy {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: group.modelData.stale ? 'Offline' : host.barDomain !== group.modelData ? ''
                            : host.barAuto ? 'On bar' : 'Pinned'
                        font.pixelSize: 12
                    }
                }
                Repeater {
                    model: group.modelData.modeCount
                    Rectangle {
                        id: option
                        required property int index
                        readonly property bool chosen: (root.defaultsOnly || host.barSource === group.key)
                            && group.modelData.mode === index
                        readonly property string title: group.modelData.modeTitle(index).replace(/^\d+\.\s*/, '')
                        readonly property string reading: group.modelData.stale ? 'Offline' : group.modelData.modeReading(index)
                        width: group.width
                        height: 60
                        radius: 8
                        color: pointer.containsMouse || activeFocus ? Qt.alpha(host.ink, 0.10)
                             : chosen ? Qt.alpha(host.accent, 0.14) : host.card
                        border.color: activeFocus ? host.ink : chosen ? host.accent : 'transparent'
                        activeFocusOnTab: true
                        Accessible.role: Accessible.RadioButton
                        Accessible.name: group.modelData.sectionTitle + ', ' + title + ', ' + reading
                        Accessible.checked: chosen
                        Accessible.onPressAction: pick()
                        Keys.onReturnPressed: pick()
                        Keys.onSpacePressed: pick()
                        function pick() {
                            if (root.defaultsOnly) group.modelData.setMode(index)
                            else host.pinBar(group.key, index)
                        }
                        Column {
                            x: 14
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 40
                            spacing: 3
                            Copy { width: parent.width; text: option.title }
                            Copy {
                                width: parent.width
                                text: option.reading
                                elide: Text.ElideMiddle
                                color: host.ink
                                font.family: Commons.Style.font.family
                                font.pixelSize: 14
                                font.weight: Font.DemiBold
                            }
                        }
                        Rectangle {
                            anchors.right: parent.right
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            width: 12; height: 12; radius: 6
                            border.color: option.chosen ? host.accent : Qt.alpha(host.ink, 0.35)
                            color: 'transparent'
                            Rectangle {
                                visible: option.chosen
                                anchors.centerIn: parent
                                width: 6; height: 6; radius: 3
                                color: host.ink
                            }
                        }
                        MouseArea {
                            id: pointer
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: option.pick()
                        }
                    }
                }
            }
        }
    }
    Rectangle { width: parent.width; height: 1; color: host.rule }
    Row {
        width: parent.width
        spacing: 12
        Repeater {
            model: host.domainKeys
            Item {
                id: controls
                required property string modelData
                width: (root.width - 4 * 12) / 5
                height: 32
                SnoozeControls {
                    visible: !root.defaultsOnly
                    host: root.host
                    domain: controls.modelData
                }
                PulseButton {
                    visible: root.defaultsOnly
                    width: parent.width
                    selected: host.setting(controls.modelData + '.animated', true)
                    text: 'Animation  ·  ' + (selected ? 'On' : 'Off')
                    onClicked: host.setSetting(controls.modelData + '.animated', !selected)
                }
            }
        }
    }
    PulseButton {
        visible: !root.defaultsOnly
        text: 'Open overview'
        onClicked: host.showPage('overview')
    }
}
