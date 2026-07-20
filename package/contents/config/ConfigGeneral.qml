import QtQuick
import QtQuick.Controls as QQC2
import org.kde.kirigami as Kirigami

Kirigami.FormLayout {
    id: page

    property alias cfg_lookaheadHours: lookaheadSpin.value
    property alias cfg_warnMinutesBefore: warnSpin.value
    property alias cfg_pollIntervalSeconds: pollSpin.value

    QQC2.SpinBox {
        id: lookaheadSpin
        Kirigami.FormData.label: i18n("Show upcoming meetings for the next (hours):")
        from: 24
        to: 48
        stepSize: 1
    }

    QQC2.SpinBox {
        id: warnSpin
        Kirigami.FormData.label: i18n("Warn this many minutes before a meeting starts:")
        from: 1
        to: 60
        stepSize: 1
    }

    QQC2.SpinBox {
        id: pollSpin
        Kirigami.FormData.label: i18n("Refresh the calendar every (seconds):")
        from: 60
        to: 3600
        stepSize: 60
    }
}
