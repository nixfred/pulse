import QtQuick

Row {
    id: root
    required property var host
    required property string domain
    readonly property string remaining: host.snoozeRemaining(domain)
    spacing: 4

    PulseButton {
        visible: root.remaining === ''
        text: 'Snooze 15m'
        implicitHeight: 28
        onClicked: root.host.snoozeDomain(root.domain, 15)
    }
    PulseButton {
        visible: root.remaining === ''
        text: '1h'
        implicitHeight: 28
        onClicked: root.host.snoozeDomain(root.domain, 60)
    }
    PulseButton {
        visible: root.remaining !== ''
        text: 'Resume · ' + root.remaining
        implicitHeight: 28
        selected: true
        onClicked: root.host.snoozeDomain(root.domain, 0)
    }
}
