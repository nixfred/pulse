import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// What this plugin is, what it replaced, and where each part came from.
// Per-domain detail — versions, recorder state, retention — stays on each
// domain's own About tab, because that is where it was and where it belongs.
Item {
    id: root
    required property var host
    implicitHeight: column.implicitHeight
    readonly property string repoUrl: 'https://github.com/nixfred/pulse'
    readonly property string siteUrl: 'https://nixfred.com'

    readonly property var upstream: [
        {key: 'cpu',  name: 'CPU Pulse',  repo: 'https://github.com/nixfred/omacpu',                 unit: 'cpu-pulse.service'},
        {key: 'ram',  name: 'RAM Pulse',  repo: 'https://github.com/nixfred/ram.plugin.omarchy',     unit: 'ram-pulse.service'},
        {key: 'disk', name: 'Disk Pulse', repo: 'https://github.com/nixfred/disk.pulse',             unit: 'disk-pulse.service'},
        {key: 'net',  name: 'Net Pulse',  repo: 'https://github.com/nixfred/omanet.plugin.omarchy',  unit: 'net-pulse.service'},
        {key: 'gpu',  name: 'GPU Pulse',  repo: '',                                                   unit: 'gpu-pulse.service'}
    ]

    // Detached, and the panel closes first — the same thing the ported sections
    // do. A tracked Process meant a cold browser start could block the shell's
    // event loop, the page opened behind a popup the same click dismissed, and
    // a second click was swallowed by the `running` guard while a stale
    // "Opening…" line still said it had worked. Some xdg-open handlers also
    // exit non-zero after a successful hand-off, so there is nothing useful to
    // report either way.
    function openUrl(url) {
        if (!url) return
        host.close()
        Quickshell.execDetached(['xdg-open', String(url)])
    }

    component Copy: Text {
        font.pixelSize: 13
        textFormat: Text.PlainText
        color: root.host.inkDim
        elide: Text.ElideRight
    }

    Column {
        id: column
        width: parent.width
        spacing: 16
        Row {
            width: parent.width
            spacing: 10
            Copy {
                width: parent.width - links.implicitWidth - 10
                anchors.verticalCenter: parent.verticalCenter
                text: 'Pulse ' + (host.version ? 'v' + host.version : '')
                font.pixelSize: 24
                font.weight: Font.DemiBold
                color: host.ink
            }
            Row {
                id: links
                spacing: 8
                PulseButton { text: 'nixfred.com'; onClicked: root.openUrl(root.siteUrl) }
                PulseButton { text: 'View on GitHub'; onClicked: root.openUrl(root.repoUrl) }
            }
        }
        Copy {
            text: 'Pulse compares CPU, RAM, disk, network and graphics pressure to show which resource is limiting your machine.'
            font.pixelSize: 14
        }
        Rectangle { width: parent.width; height: 1; color: host.rule }
        Copy {
            text: 'Recorders   ·   ' + host.liveRecorders + ' of ' + host.domains.length + ' live'
            color: host.ink
            font.pixelSize: 17
            font.weight: Font.DemiBold
        }
        Repeater {
            model: root.upstream
            Rectangle {
                id: line
                required property var modelData
                readonly property var domain: host.sectionFor(modelData.key)
                width: column.width
                height: 54
                radius: 8
                color: host.card
                Row {
                    x: 16
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 12
                    Rectangle {
                        width: 8; height: 8; radius: 4
                        color: line.domain.stale ? Commons.Color.urgent : line.domain.tint
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Copy { width: 132; text: line.modelData.name; color: host.ink; font.weight: Font.DemiBold }
                    Copy { width: 192; text: line.modelData.unit; font.family: Style.font.family }
                    Copy { width: 108; text: line.domain.stale ? 'Offline' : 'Live' }
                    Copy { text: line.modelData.repo ? line.modelData.repo.replace(/^https?:\/\//, '') : 'Built into Pulse' }
                }
                PulseButton {
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: line.modelData.repo ? 'Original plugin' : 'GPU dashboard'
                    onClicked: line.modelData.repo ? root.openUrl(line.modelData.repo) : host.inspect('gpu')
                }
            }
        }
        Copy {
            width: parent.width
            wrapMode: Text.WordWrap
            text: 'Measurements stay local. Pulse keeps seven days of detailed history and up to five years of hourly network totals. Network checks use ping and an optional public IP lookup.'
        }
        Copy { text: 'MIT license   ·   nixfred.com' }
    }
}
