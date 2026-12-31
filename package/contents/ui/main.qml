import QtQuick
import org.kde.plasma.plasmoid

PlasmoidItem {
    id: root

    Plasmoid.icon: "system-reboot"

    fullRepresentation: FullRepresentation {
        expanded: root.expanded
    }

    toolTipMainText: i18n("Next Boot")
    toolTipSubText: i18n("Select next boot entry and reboot")
}
