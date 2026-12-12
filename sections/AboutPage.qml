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
    width: parent ? parent.width : 0
    implicitHeight: column.implicitHeight

    readonly property color ink: Commons.Color.popups.text
    readonly property color inkDim: Util.alpha(ink, 0.66)
    readonly property color card: Util.alpha(ink, 0.05)
    readonly property color cardEdge: Util.alpha(ink, 0.15)

    readonly property string repoUrl: 'https://github.com/nixfred/pulse'
    readonly property string siteUrl: 'https://nixfred.com'

    readonly property var upstream: [
        {key: 'cpu',  name: 'CPU Pulse',  repo: 'https://github.com/nixfred/omacpu',                 unit: 'cpu-pulse.service'},
        {key: 'ram',  name: 'RAM Pulse',  repo: 'https://github.com/nixfred/ram.plugin.omarchy',     unit: 'ram-pulse.service'},
        {key: 'disk', name: 'Disk Pulse', repo: 'https://github.com/nixfred/disk.pulse',             unit: 'disk-pulse.service'},
        {key: 'net',  name: 'Net Pulse',  repo: 'https://github.com/nixfred/omanet.plugin.omarchy',  unit: 'net-pulse.service'}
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
    component Link: Text {
        id: link
        property string url: ''
        color: linkArea.containsMouse ? root.ink : root.inkDim
        font.pixelSize: 12
        font.underline: linkArea.containsMouse
        textFormat: Text.PlainText
        MouseArea {
            id: linkArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.openUrl(link.url)
        }
    }
    component Stat: Rectangle {
        property string label: ''
        property string value: ''
        property string hint: ''
        radius: 12
        color: root.card
        border.color: root.cardEdge
        Column {
            anchors.fill: parent
            anchors.margins: 12
            spacing: 5
            Label { text: label; font.pixelSize: 10; font.letterSpacing: 1 }
            Heading { text: value; font.pixelSize: 20 }
            Label { text: hint; font.pixelSize: 10 }
        }
    }

    Column {
        id: column
        width: parent.width
        spacing: 14

        Column {
            width: parent.width
            spacing: 6
            Heading { text: 'PULSE'; font.letterSpacing: 2 }
            Label {
                width: parent.width
                wrapMode: Text.WordWrap
                text: 'One widget for the five readings that tell you what a machine is doing: how hard it is thinking, how much it can still remember, how much room it has left, whether it can reach anything, and how hard the GPU is working. Four plugins used to do this from four bar entries. Pulse merges those four and adds GPU behind one auto-switching icon.'
            }
        }

        // Where this came from and where it lives. At the top, because an
        // About page whose links are below the fold is an About page nobody
        // follows.
        Row {
            width: parent.width
            spacing: 12

            // The byline is a button-sized target, not a word in a sentence.
            // An About page whose links need aiming at does not get followed.
            Rectangle {
                id: sitePlate
                width: siteText.implicitWidth + 40
                height: 44
                radius: 10
                color: siteArea.containsMouse ? Qt.alpha(Commons.Color.accent, 0.26) : Qt.alpha(Commons.Color.accent, 0.14)
                border.color: Qt.alpha(Commons.Color.accent, siteArea.containsMouse ? 0.9 : 0.55)
                border.width: 2
                Behavior on color { ColorAnimation { duration: 120 } }
                Text {
                    id: siteText
                    anchors.centerIn: parent
                    text: 'nixfred.com'
                    color: root.ink
                    font.family: Style.font.family
                    font.pixelSize: 19
                    font.bold: true
                    textFormat: Text.PlainText
                }
                MouseArea {
                    id: siteArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.openUrl(root.siteUrl)
                }
            }

            Rectangle {
                width: repoText.implicitWidth + 34
                height: 44
                radius: 10
                color: repoArea.containsMouse ? Style.hoverFill : Style.normalFill
                border.color: repoArea.containsMouse ? Style.hoverBorderColor : Style.normalBorderColor
                Behavior on color { ColorAnimation { duration: 120 } }
                Text {
                    id: repoText
                    anchors.centerIn: parent
                    text: 'github.com/nixfred/pulse'
                    color: root.inkDim
                    font.pixelSize: 14
                    textFormat: Text.PlainText
                }
                MouseArea {
                    id: repoArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.openUrl(root.repoUrl)
                }
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: 'MIT'
                color: root.inkDim
                font.pixelSize: 13
                textFormat: Text.PlainText
            }
        }

        Row {
            width: parent.width
            spacing: 10
            Stat {
                width: (parent.width - 30) / 4
                height: 91
                label: 'VERSION'
                value: host.version !== '' ? 'v' + host.version : '—'
                hint: 'this merged plugin'
            }
            Stat {
                width: (parent.width - 30) / 4
                height: 91
                label: 'RECORDERS'
                value: {
                    var live = 0
                    for (var i = 0; i < host.domains.length; i++) if (host.domains[i] && !host.domains[i].stale) live++
                    return live + ' of ' + host.domains.length
                }
                hint: 'user services, still separate'
            }
            Stat {
                width: (parent.width - 30) / 4
                height: 91
                label: 'RETENTION'
                value: '7 days'
                hint: 'aggregate metrics, this machine only'
            }
            Stat {
                width: (parent.width - 30) / 4
                height: 91
                label: 'LEAVES THE BOX'
                value: 'no telemetry'
                hint: 'local only · ICMP probe + opt-in IP check'
            }
        }

        Column {
            width: parent.width
            spacing: 6
            Label { text: 'WHAT THIS REPLACED'; font.pixelSize: 10; font.letterSpacing: 1.5 }
            Label {
                width: parent.width
                wrapMode: Text.WordWrap
                text: 'Each domain page below is the original plugin\'s dashboard in full — the same tabs, tables, controls and numbers, reading the same recorder and the same seven days of history. The merge added three pages that could not exist before: the Overview, Constraints, and this one.'
            }
            Repeater {
                model: root.upstream
                Row {
                    required property var modelData
                    readonly property var dom: host.sectionFor(modelData.key)
                    spacing: 8
                    Rectangle {
                        width: 7; height: 7; radius: 4
                        anchors.verticalCenter: parent.verticalCenter
                        color: dom ? (dom.stale ? Commons.Color.urgent : dom.tint) : root.inkDim
                    }
                    Label { text: modelData.name; color: root.ink; font.pixelSize: 11; width: 90 }
                    Label { text: modelData.unit; font.pixelSize: 11; width: 136 }
                    Label { text: dom && !dom.stale ? 'live' : 'offline'; color: dom && !dom.stale ? dom.tint : Commons.Color.urgent; font.pixelSize: 10; font.bold: true; width: 46 }
                    Link {
                        text: modelData.repo.replace(/^https?:\/\//, '')
                        url: modelData.repo
                        font.pixelSize: 11
                    }
                }
            }
            Row {
                readonly property var dom: host.sectionFor('gpu')
                spacing: 8
                Rectangle {
                    width: 7; height: 7; radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: dom ? (dom.stale ? Commons.Color.urgent : dom.tint) : root.inkDim
                }
                Label { text: 'GPU Pulse'; color: root.ink; font.pixelSize: 11; width: 90 }
                Label { text: 'gpu-pulse.service'; font.pixelSize: 11; width: 136 }
                Label { text: dom && !dom.stale ? 'live' : 'offline'; color: dom && !dom.stale ? dom.tint : Commons.Color.urgent; font.pixelSize: 10; font.bold: true; width: 46 }
                Label { text: 'built directly into Pulse — never a separate plugin'; font.pixelSize: 11 }
            }
        }

        Label {
            width: parent.width
            wrapMode: Text.WordWrap
            font.pixelSize: 10
            text: 'All five collectors keep their own user units, their own state directories and their own history files, so upgrades cost no recorded history and any one of them can still be debugged on its own.'
        }
    }
}
