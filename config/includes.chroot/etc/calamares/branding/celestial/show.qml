/* === This file is part of Celestial Linux ===
 *
 *   SPDX-License-Identifier: GPL-3.0-or-later
 */

import QtQuick 2.0;
import calamares.slideshow 1.0;

Presentation
{
    id: presentation

    Timer {
        interval: 8000
        running: presentation.activatedInCalamares
        repeat: true
        onTriggered: presentation.goToNextSlide()
    }

    Slide {
        Rectangle {
            anchors.fill: parent
            color: "#1b1b1f"
        }
        Column {
            anchors.centerIn: parent
            spacing: 20
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                color: "#ffffff"
                font.pixelSize: 30
                text: "Installing Celestial Linux"
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                color: "#76a1d0"
                font.pixelSize: 18
                text: "Copying the live system to disk."
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                color: "#c8c8c8"
                font.pixelSize: 16
                text: "This takes several minutes. Do not power off."
            }
        }
    }

    Slide {
        Rectangle {
            anchors.fill: parent
            color: "#1b1b1f"
        }
        Column {
            anchors.centerIn: parent
            spacing: 20
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                color: "#ffffff"
                font.pixelSize: 30
                text: "Snapshots are ready"
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                color: "#76a1d0"
                font.pixelSize: 18
                text: "The installed system keeps read-only snapshots."
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                color: "#c8c8c8"
                font.pixelSize: 16
                text: "Boot one from the GRUB menu after the install."
            }
        }
    }
}
