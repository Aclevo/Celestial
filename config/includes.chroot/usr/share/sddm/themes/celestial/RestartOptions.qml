/*
    Celestial SDDM theme: Restart options page.

    The login screen runs as the unprivileged sddm user. No polkit agent runs
    before login, so each choice runs /usr/libexec/celestial-greeter-restart,
    which asks for the administrator password with kdialog and verifies it
    through PAM in the setuid helper /usr/libexec/celestial-sddm-auth.
*/

import QtQuick 2.15
import QtQuick.Layouts 1.15
import QtQuick.Controls 2.15 as QQC2

import org.kde.plasma.components 3.0 as PlasmaComponents3
import org.kde.kirigami 2.20 as Kirigami
import org.kde.plasma.plasma5support as Plasma5Support

FocusScope {
    id: root

    property string userName: ""
    property string message: ""
    signal cancelled()

    function focusFirst() {
        userspaceButton.forceActiveFocus()
    }

    function restart(action) {
        message = ""
        // The account name is passed as an argument; the password never is.
        const name = root.userName.replace(/'/g, "'\\''")
        runner.connectSource("/usr/libexec/celestial-greeter-restart " + action + " '" + name + "'")
    }

    QQC2.StackView.onActivating: Qt.callLater(focusFirst)
    Keys.onEscapePressed: root.cancelled()

    Plasma5Support.DataSource {
        id: runner
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source)
            const code = data["exit code"] !== undefined ? data["exit code"] : data["exitCode"]
            if (code !== 0 && code !== undefined) {
                const err = (data["stderr"] || data["stdout"] || "").trim()
                root.message = err.length > 0 ? err : "The restart action did not start."
            }
        }
    }

    ColumnLayout {
        anchors.centerIn: parent
        width: Math.min(Math.max(parent.width - Kirigami.Units.gridUnit * 4, 420),
                        Kirigami.Units.gridUnit * 26)
        spacing: Kirigami.Units.largeSpacing

        PlasmaComponents3.Label {
            Layout.alignment: Qt.AlignHCenter
            text: "Restart options"
            font.pointSize: Kirigami.Theme.defaultFont.pointSize + 4
            font.bold: true
        }

        PlasmaComponents3.Label {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignHCenter
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: "Choose what to restart. You need an administrator password."
        }

        PlasmaComponents3.Button {
            id: userspaceButton
            Layout.fillWidth: true
            text: "Restart userspace (Soft Reboot Low) - kernel stays loaded"
            onClicked: root.restart("userspace")
        }
        PlasmaComponents3.Label {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            opacity: 0.8
            font.pointSize: Kirigami.Theme.defaultFont.pointSize - 1
            text: "Restarts systemd, all services and apps, and logs out. The kernel, drivers and firmware stay loaded."
        }

        PlasmaComponents3.Button {
            Layout.fillWidth: true
            text: "Restart kernel (Soft Reboot High) - firmware stays loaded"
            onClicked: root.restart("kernel")
        }
        PlasmaComponents3.Label {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            opacity: 0.8
            font.pointSize: Kirigami.Theme.defaultFont.pointSize - 1
            text: "Starts the installed kernel and initrd again with kexec. Apps and services close; firmware stays loaded."
        }

        PlasmaComponents3.Button {
            Layout.fillWidth: true
            text: "Restart SDDM - login screen restarts"
            onClicked: root.restart("sddm")
        }
        PlasmaComponents3.Label {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            opacity: 0.8
            font.pointSize: Kirigami.Theme.defaultFont.pointSize - 1
            text: "Restarts only the login screen. Services and the kernel keep running."
        }

        PlasmaComponents3.Button {
            Layout.fillWidth: true
            text: "Full restart - everything restarts"
            onClicked: root.restart("full")
        }
        PlasmaComponents3.Label {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            opacity: 0.8
            font.pointSize: Kirigami.Theme.defaultFont.pointSize - 1
            text: "Normal reboot. Apps, services, kernel and firmware all restart."
        }

        PlasmaComponents3.Label {
            Layout.fillWidth: true
            visible: root.message.length > 0
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
            color: "#ff9b9b"
            text: root.message
        }

        PlasmaComponents3.Button {
            Layout.alignment: Qt.AlignHCenter
            text: "Back"
            onClicked: root.cancelled()
        }
    }
}
