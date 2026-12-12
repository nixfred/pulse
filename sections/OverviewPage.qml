import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Constraints.js" as Constraints

// The page that only exists because all five are together: how is this machine,
// answered in one glance, with a way into whichever domain the answer implicates.
//
// Each card is that domain's own chip, its own readout in its own grammar, its
// own verdict, its calibrated pressure gauge and its own history trace — not a
// re-derived summary. Clicking a card opens that domain's full dashboard.
Item {
    id: root
    required property var host
    width: parent ? parent.width : 0
    implicitHeight: grid.implicitHeight + 10 + footer.implicitHeight

    readonly property color ink: Commons.Color.popups.text
    readonly property color inkDim: Util.alpha(ink, 0.66)
    readonly property color card: Util.alpha(ink, 0.05)
    readonly property color cardEdge: Util.alpha(ink, 0.15)
    readonly property color scopeBg: Util.alpha(ink, 0.03)
    readonly property color scopeEdge: Util.alpha(ink, 0.10)

    Column {
        id: grid
        width: parent.width
        spacing: 10
        Repeater {
            model: host.domains
            Rectangle {
                id: cardRect
                required property var modelData
                required property int index
                readonly property string key: host.domainKeys[index]
                readonly property bool worst: host.worst === modelData
                readonly property bool isPinned: !host.barAuto && host.barSource === key
                readonly property bool isBarActive: host.barDomain === modelData
                readonly property string snoozeRem: host.snoozeRemaining(key)
                readonly property bool hovered: cardHover.hovered
                readonly property string badgeText: {
                    if (modelData.stale) return 'OFFLINE'
                    if (cardRect.snoozeRem !== '') return 'SNOOZED ' + cardRect.snoozeRem.toUpperCase()
                    if (cardRect.isPinned) return 'PINNED'
                    if (cardRect.worst && !host.allClear) return 'BOTTLENECK'
                    if (cardRect.isBarActive && host.barAuto) return 'ON BAR'
                    return ''
                }
                readonly property color badgeTint: modelData.stale ? Commons.Color.urgent
                                                 : cardRect.snoozeRem !== '' ? root.inkDim
                                                 : modelData.tint

                width: grid.width
                height: 118
                radius: 14
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop {
                        position: 0
                        color: cardRect.worst ? Qt.alpha(modelData.tint, cardRect.hovered ? 0.17 : 0.12)
                             : cardRect.hovered ? Qt.alpha(modelData.tint, 0.11)
                             : Qt.alpha(modelData.tint, 0.04)
                    }
                    GradientStop { position: 0.42; color: cardRect.hovered ? Util.alpha(root.ink, 0.07) : root.card }
                    GradientStop { position: 1; color: root.card }
                }
                // The worst domain wears its own tint on the border, so the
                // card you need is the one that stands out before you read a
                // single number. Hovering any card lifts its border cleanly.
                border.color: cardRect.worst ? Qt.alpha(modelData.tint, cardRect.hovered ? 0.90 : 0.68)
                            : cardRect.hovered ? Qt.alpha(modelData.tint, 0.55)
                            : root.cardEdge
                border.width: cardRect.worst ? 2 : 1
                Behavior on border.color { ColorAnimation { duration: 140 } }

                // HoverHandler reacts to card hover without stealing pointer
                // hover events from the embedded history graph's crosshair.
                HoverHandler {
                    id: cardHover
                }

                Row {
                    id: cardRow
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 14

                    Loader {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 88
                        height: 88
                        sourceComponent: cardRect.modelData.cardChip
                    }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 218
                        spacing: 3

                        Row {
                            width: parent.width
                            spacing: 7
                            Text {
                                text: cardRect.modelData.sectionTitle.toUpperCase()
                                color: cardRect.hovered || cardRect.worst ? cardRect.modelData.tint : root.inkDim
                                font.pixelSize: 10
                                font.bold: cardRect.worst || cardRect.hovered
                                font.letterSpacing: 1.5
                                anchors.verticalCenter: parent.verticalCenter
                                textFormat: Text.PlainText
                            }
                            Rectangle {
                                visible: cardRect.badgeText !== ''
                                width: badgeLabel.implicitWidth + 10
                                height: 15
                                radius: 7
                                anchors.verticalCenter: parent.verticalCenter
                                color: Qt.alpha(cardRect.badgeTint, 0.16)
                                border.color: Qt.alpha(cardRect.badgeTint, 0.50)
                                Text {
                                    id: badgeLabel
                                    anchors.centerIn: parent
                                    text: cardRect.badgeText
                                    color: cardRect.badgeTint
                                    font.pixelSize: 8
                                    font.bold: true
                                    font.letterSpacing: 0.7
                                    textFormat: Text.PlainText
                                }
                            }
                        }

                        Row {
                            width: parent.width
                            spacing: 7
                            Text {
                                id: headlineText
                                text: cardRect.modelData.headline
                                color: root.ink
                                font.family: Style.font.family
                                font.pixelSize: 25
                                font.bold: true
                                width: Math.min(implicitWidth, Math.max(40, parent.width - tagText.implicitWidth - 7))
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                            }
                            Text {
                                id: tagText
                                text: cardRect.modelData.tag
                                color: cardRect.modelData.tint
                                font.pixelSize: 9
                                font.bold: true
                                font.letterSpacing: 0.7
                                anchors.baseline: headlineText.baseline
                                textFormat: Text.PlainText
                            }
                        }

                        Text {
                            width: parent.width
                            elide: Text.ElideRight
                            text: cardRect.modelData.verdict
                            color: root.inkDim
                            font.pixelSize: 9
                            font.bold: true
                            font.letterSpacing: 0.4
                            textFormat: Text.PlainText
                        }

                        // The card's own worst reading (plus Disk runway when filling), cleanly elided.
                        Text {
                            width: parent.width
                            elide: Text.ElideRight
                            text: cardRect.modelData.constraintLabel + ' · ' + cardRect.modelData.constraintValue
                                  + (cardRect.key === 'disk' && cardRect.modelData.runwayText ? ' · ' + cardRect.modelData.runwayText : '')
                            color: root.inkDim
                            font.pixelSize: 9
                            textFormat: Text.PlainText
                        }

                        // Calibrated 0..1 constraint pressure bar on the shared scale.
                        Rectangle {
                            width: parent.width
                            height: 3
                            radius: 2
                            color: Util.alpha(root.ink, 0.11)
                            Rectangle {
                                width: parent.width * Math.max(0.02, Math.min(1, Number(cardRect.modelData.concern) || 0))
                                height: parent.height
                                radius: 2
                                color: cardRect.modelData.stale ? Commons.Color.urgent : cardRect.modelData.tint
                                Behavior on width { NumberAnimation { duration: 320 } }
                            }
                        }
                    }

                    // The same history line the domain's own Overview draws,
                    // framed inside a subtle scope well. Hovering inspects live.
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        // Exact Row math: 4 items -> 3 gaps of 14px = 42px.
                        width: Math.max(120, cardRow.width - 88 - 218 - 62 - 42)
                        height: 90
                        radius: 10
                        color: root.scopeBg
                        border.color: cardRect.hovered ? Qt.alpha(cardRect.modelData.tint, 0.24) : root.scopeEdge
                        clip: true
                        Behavior on border.color { ColorAnimation { duration: 140 } }
                        Loader {
                            anchors.fill: parent
                            anchors.leftMargin: 6
                            anchors.rightMargin: 6
                            anchors.topMargin: 2
                            anchors.bottomMargin: 2
                            sourceComponent: cardRect.modelData.cardGraph
                            onLoaded: { if (item) { item.width = Qt.binding(function () { return parent.width }); item.height = Qt.binding(function () { return parent.height }) } }
                        }
                    }

                    Item {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 62
                        height: 24
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.right: parent.right
                            anchors.rightMargin: cardRect.hovered ? 0 : 4
                            text: 'Open  →'
                            color: cardRect.hovered ? cardRect.modelData.tint : root.inkDim
                            font.pixelSize: 11
                            font.bold: cardRect.hovered
                            textFormat: Text.PlainText
                            Behavior on anchors.rightMargin { NumberAnimation { duration: 120 } }
                            Behavior on color { ColorAnimation { duration: 120 } }
                        }
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    // Deliberately NOT hoverEnabled so the embedded history
                    // graph's MouseArea keeps hover crosshair inspection.
                    cursorShape: Qt.PointingHandCursor
                    acceptedButtons: Qt.LeftButton
                    onClicked: host.showPage(cardRect.key)
                }
            }
        }
    }

    Text {
        id: footer
        anchors.top: grid.bottom
        anchors.topMargin: 10
        width: parent.width
        wrapMode: Text.WordWrap
        color: root.inkDim
        font.pixelSize: 10
        textFormat: Text.PlainText
        text: Constraints.lastHourMover(host.domains) + '  ·  click a card for its full dashboard  ·  hover any trace to inspect'
    }
}
