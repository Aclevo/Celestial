/* === This file is part of Celestial Linux ===
 *
 *   SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The Calamares "Update existing system" page (notesqml module). It explains
 * that Calamares installs a fresh system, and points to the ISO update path.
 */

import io.calamares.ui 1.0
import QtQuick 2.7
import QtQuick.Layouts 1.3

Item {
    width: 740
    height: 420

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 12
        spacing: 14

        Text {
            text: qsTr("Updating an existing Celestial system?")
            font.pixelSize: 22
            font.bold: true
            color: "#1b1b1f"
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
        }
        Text {
            text: qsTr("This installer installs a fresh Celestial system and erases the disk it uses. It does not update an existing Celestial system.")
            font.pixelSize: 14
            color: "#1b1b1f"
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
        }
        Text {
            text: qsTr("To update Celestial and keep your files, close this installer and choose \"Update Celestial from this ISO\" in the boot menu. You can also open Celestial Recovery, then Troubleshoot, then Update from ISO.")
            font.pixelSize: 14
            color: "#1b1b1f"
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
        }
        Text {
            text: qsTr("The update works from an ISO file, a mounted ISO, or a CD/DVD drive with the newer ISO inserted. It takes a snapshot first and keeps /home, the kernel, firmware and packages.")
            font.pixelSize: 14
            color: "#1b1b1f"
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
        }
        Text {
            text: qsTr("In a terminal, run:  sudo celestial-iso-update plan")
            font.pixelSize: 13
            font.family: "monospace"
            color: "#1b1b1f"
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
        }
        Item {
            Layout.fillHeight: true
        }
        Text {
            text: qsTr("To install a fresh system instead, press Next.")
            font.pixelSize: 13
            color: "#5a6a7a"
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
        }
    }
}
