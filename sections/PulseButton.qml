import QtQuick
import qs.Commons as Commons

// One focus, hover and selection treatment for navigation and actions.
Rectangle {
    id: button
    property string text: ''
    property bool selected: false
    property bool flat: false
    property color accent: Commons.Color.accent
    property int textSize: 12
    signal clicked()

    readonly property color ink: Commons.Color.popups.text
    readonly property bool highlighted: pointer.containsMouse || activeFocus
    implicitWidth: Math.ceil(caption.implicitWidth) + 24
    implicitHeight: 32
    radius: 7
    color: pointer.pressed ? Qt.alpha(accent, 0.26)
         : selected ? Qt.alpha(accent, 0.16)
         : highlighted ? Qt.alpha(ink, 0.10)
         : flat ? 'transparent' : Qt.alpha(ink, 0.045)
    border.width: activeFocus ? 2 : 1
    border.color: activeFocus ? ink : selected ? Qt.alpha(accent, 0.65)
                : flat ? 'transparent' : Qt.alpha(ink, highlighted ? 0.28 : 0.13)
    opacity: enabled ? 1 : 0.48
    Behavior on color { ColorAnimation { duration: 120 } }

    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: text
    Accessible.onPressAction: if (enabled) clicked()
    Keys.onSpacePressed: clicked()
    Keys.onReturnPressed: clicked()
    Keys.onEnterPressed: clicked()
    Text {
        id: caption
        anchors.centerIn: parent
        width: Math.min(implicitWidth, Math.max(0, button.width - 10))
        text: button.text
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: button.selected || button.highlighted ? button.ink : Qt.alpha(button.ink, 0.84)
        font.pixelSize: button.textSize
        font.weight: button.selected ? Font.DemiBold : Font.Normal
    }
    MouseArea {
        id: pointer
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: button.clicked()
    }
}
