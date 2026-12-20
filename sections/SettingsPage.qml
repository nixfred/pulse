import QtQuick

Column {
    id: root
    required property var host
    spacing: 16

    component Copy: Text {
        font.pixelSize: 13
        textFormat: Text.PlainText
        color: root.host.inkDim
        elide: Text.ElideRight
    }
    Row {
        spacing: 8
        Copy {
            width: 150
            anchors.verticalCenter: parent.verticalCenter
            text: 'Bar source'
            font.pixelSize: 19
            font.weight: Font.DemiBold
            color: host.ink
        }
        PulseButton {
            selected: host.barAuto
            text: 'Auto'
            width: 104
            onClicked: host.pinBar('auto', null)
        }
        Repeater {
            model: host.domains
            PulseButton {
                required property var modelData
                text: modelData.sectionTitle
                width: 104
                selected: host.barSource === modelData.prefix
                onClicked: host.pinBar(modelData.prefix, null)
            }
        }
    }
    Row {
        spacing: 10
        PulseButton {
            selected: host.setting('pulseOnHigh', true) !== false
            text: 'Pulse on high pressure  ·  ' + (selected ? 'On' : 'Off')
            onClicked: host.setSetting('pulseOnHigh', !selected)
        }
        PulseButton {
            selected: host.setting('ram.groupByApp', true) !== false
            text: 'Group RAM by app  ·  ' + (selected ? 'On' : 'Off')
            onClicked: host.setSetting('ram.groupByApp', !selected)
        }
        PulseButton {
            text: 'Followed disk  ·  ' + host.setting('disk.mountpoint', '/') + '    Change'
            width: Math.min(380, implicitWidth)
            onClicked: host.inspect('disk')
        }
    }
    Rectangle { width: parent.width; height: 1; color: host.rule }
    Copy {
        text: 'Choose what each resource displays. Changing a readout here keeps the current bar source.'
    }
    ChooserPage {
        width: parent.width
        host: root.host
        defaultsOnly: true
    }
}
