import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as QQC2
import org.kde.plasma.plasmoid
import org.kde.plasma.components as PlasmaComponents3
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.plasma5support as Plasma5Support
import org.kde.kirigami as Kirigami
import org.kde.notification as Notifications

PlasmoidItem {
    id: root

    readonly property int lookaheadHours: Plasmoid.configuration.lookaheadHours
    readonly property int warnMinutesBefore: Plasmoid.configuration.warnMinutesBefore
    readonly property int pollIntervalSeconds: Plasmoid.configuration.pollIntervalSeconds

    property var allEvents: []
    property var calendars: []
    property var warnedKeys: ({})
    property string backendError: ""
    // Advanced by tickTimer so countdowns and warnings stay live between
    // backend polls instead of freezing on the poll-time snapshot.
    property double nowMs: Date.now()

    // Event editor state ("" uid = creating a new event)
    property bool editorVisible: false
    property string editingUid: ""
    property string editorError: ""
    property bool mutationBusy: false
    property string confirmDeleteUid: ""
    // uid|start of the event whose details are expanded in the popup ("" = none)
    property string expandedKey: ""

    readonly property var nextEvent: allEvents.length > 0 ? allEvents[0] : null
    // Today's most relevant event for the panel: a currently-ongoing meeting
    // if there is one, otherwise the next upcoming one. Tomorrow's (and later)
    // meetings are ignored.
    readonly property var nextTodayEvent: {
        let upcoming = null
        for (const e of allEvents) {
            if (!e.isToday) {
                continue
            }
            if (minutesUntil(e) <= 0) {
                // Ongoing until it ends; ended events are skipped.
                if (root.nowMs < new Date(e.end).getTime()) {
                    return e
                }
            } else if (upcoming === null) {
                upcoming = e
            }
        }
        return upcoming
    }
    // The panel swaps the time/countdown for a plain "Join" button once the
    // meeting is under a minute away or already running.
    readonly property bool panelJoinNow: root.nextTodayEvent
            && root.nextTodayEvent.joinUrl
            && root.minutesUntil(root.nextTodayEvent) < 1
    readonly property var writableCalendars: calendars.filter(c => c.writable)

    Plasmoid.icon: "view-calendar-day"

    preferredRepresentation: compactRepresentation

    function minutesUntil(event) {
        return (new Date(event.start).getTime() - root.nowMs) / 60000
    }

    function formatCountdown(minutes) {
        const total = Math.round(minutes)
        if (total <= 0) {
            return i18n("now")
        }
        const h = Math.floor(total / 60)
        const m = total % 60
        if (h > 0) {
            return i18n("in %1h %2m", h, m)
        }
        return i18n("in %1m", m)
    }

    // Live countdown for today's events; a plain "Tomorrow"/weekday label for
    // anything further out, so upcoming meetings don't show a ticking "in 26h".
    function dayLabel(event) {
        const start = new Date(event.start)
        const now = new Date(root.nowMs)
        const startDay = new Date(start.getFullYear(), start.getMonth(), start.getDate())
        const today = new Date(now.getFullYear(), now.getMonth(), now.getDate())
        const dayDiff = Math.round((startDay.getTime() - today.getTime()) / 86400000)
        if (dayDiff <= 0) {
            const minutes = root.minutesUntil(event)
            return minutes > 0 ? root.formatCountdown(minutes) : ""
        }
        if (dayDiff === 1) {
            return i18n("Tomorrow")
        }
        return start.toLocaleDateString(Qt.locale(), "ddd")
    }

    // Panel label for the next meeting: its start time until 30 minutes out,
    // then a live countdown.
    function compactLabel(event) {
        const minutes = root.minutesUntil(event)
        if (minutes <= 30) {
            return root.formatCountdown(minutes)
        }
        if (event.allDay) {
            return i18n("All day")
        }
        return new Date(event.start).toLocaleTimeString(Qt.locale(), Locale.ShortFormat)
    }

    function formatFullDate(event) {
        return new Date(event.start).toLocaleDateString(Qt.locale(), Locale.LongFormat)
    }

    function formatTimeRange(event) {
        if (event.allDay) {
            return i18n("All day")
        }
        const start = new Date(event.start)
        const end = new Date(event.end)
        return start.toLocaleTimeString(Qt.locale(), Locale.ShortFormat) + " – " + end.toLocaleTimeString(Qt.locale(), Locale.ShortFormat)
    }

    function providerIcon(provider) {
        return provider && provider !== "generic" ? "camera-web" : "link"
    }

    function shellQuote(value) {
        return "'" + String(value).replace(/'/g, "'\\''") + "'"
    }

    function pad2(n) {
        return (n < 10 ? "0" : "") + n
    }

    function isoDate(d) {
        return d.getFullYear() + "-" + pad2(d.getMonth() + 1) + "-" + pad2(d.getDate())
    }

    function isoTime(d) {
        return pad2(d.getHours()) + ":" + pad2(d.getMinutes())
    }

    function checkWarnings() {
        const stillRelevant = ({})
        for (const event of root.allEvents) {
            const minutes = minutesUntil(event)
            if (minutes <= 0) {
                continue
            }
            // Key on uid+start: occurrences of a recurring event share a uid,
            // and each occurrence deserves its own warning.
            const key = event.uid + "|" + event.start
            stillRelevant[key] = root.warnedKeys[key] === true
            if (minutes <= root.warnMinutesBefore && !root.warnedKeys[key]) {
                const n = notificationComponent.createObject(root, {
                    title: event.title || i18n("Meeting starting soon"),
                    text: root.formatCountdown(minutes) + (event.location ? " — " + event.location : "")
                })
                n.sendEvent()
                stillRelevant[key] = true
            }
        }
        root.warnedKeys = stillRelevant
    }

    Component {
        id: notificationComponent
        Notifications.Notification {
            componentName: "plasma_workspace"
            eventId: "notification"
            iconName: "view-calendar-day"
            autoDelete: true
        }
    }

    Plasma5Support.DataSource {
        id: executable
        engine: "executable"
        connectedSources: []

        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            const stdout = (data["stdout"] || "").trim()
            if (!stdout) {
                const stderr = (data["stderr"] || "").trim()
                root.backendError = stderr.split("\n").pop() || i18n("Backend produced no output")
                return
            }
            try {
                const parsed = JSON.parse(stdout)
                root.allEvents = parsed.events || []
                root.calendars = parsed.calendars || []
                root.backendError = ""
                root.nowMs = Date.now()
                root.checkWarnings()
            } catch (e) {
                root.backendError = i18n("Could not parse backend output")
                console.warn("Meetings widget: failed to parse backend output:", e, stdout)
            }
        }

        function refresh() {
            const cmd = "'@UV@' run --project '@REPO_DIR@' '@REPO_DIR@/backend/meetings.py' " + root.lookaheadHours
            connectSource(cmd)
        }
    }

    Plasma5Support.DataSource {
        id: mutator
        engine: "executable"
        connectedSources: []

        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            root.mutationBusy = false
            const stdout = (data["stdout"] || "").trim()
            let result = null
            try {
                result = JSON.parse(stdout)
            } catch (e) {
                result = null
            }
            if (result && result.ok) {
                root.editorVisible = false
                root.editorError = ""
                executable.refresh()
            } else {
                root.editorError = (result && result.error)
                        || (data["stderr"] || "").trim().split("\n").pop()
                        || i18n("The calendar change failed")
            }
        }

        function run(args) {
            root.mutationBusy = true
            root.editorError = ""
            connectSource("'@UV@' run --project '@REPO_DIR@' '@REPO_DIR@/backend/meetings.py' " + args)
        }
    }

    Timer {
        id: pollTimer
        interval: root.pollIntervalSeconds * 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: executable.refresh()
    }

    Timer {
        id: tickTimer
        interval: 30 * 1000
        running: true
        repeat: true
        onTriggered: {
            root.nowMs = Date.now()
            root.checkWarnings()
        }
    }

    Timer {
        id: confirmDeleteTimer
        interval: 4000
        onTriggered: root.confirmDeleteUid = ""
    }

    onLookaheadHoursChanged: executable.refresh()

    compactRepresentation: MouseArea {
        implicitWidth: compactRow.implicitWidth
        implicitHeight: compactRow.implicitHeight
        Layout.minimumWidth: compactRow.implicitWidth + Kirigami.Units.smallSpacing * 2
        Layout.preferredWidth: Layout.minimumWidth
        Layout.maximumWidth: Layout.minimumWidth

        onClicked: root.expanded = !root.expanded

        RowLayout {
            id: compactRow
            anchors.fill: parent
            spacing: Kirigami.Units.smallSpacing

            Kirigami.Icon {
                source: "view-calendar-day"
                Layout.fillHeight: true
                Layout.preferredWidth: height
                Layout.maximumHeight: Kirigami.Units.iconSizes.medium
            }

            PlasmaComponents3.Label {
                visible: root.nextTodayEvent !== null && !root.panelJoinNow
                text: root.nextTodayEvent ? root.compactLabel(root.nextTodayEvent) : ""
                color: root.nextTodayEvent && root.minutesUntil(root.nextTodayEvent) <= root.warnMinutesBefore
                       ? Kirigami.Theme.negativeTextColor
                       : Kirigami.Theme.textColor
            }

            PlasmaComponents3.ToolButton {
                visible: root.panelJoinNow
                display: QQC2.AbstractButton.TextOnly
                text: i18n("Join")
                Layout.fillHeight: true
                onClicked: {
                    if (root.nextTodayEvent) {
                        Qt.openUrlExternally(root.nextTodayEvent.joinUrl)
                    }
                }
            }

            PlasmaComponents3.Label {
                visible: root.nextTodayEvent !== null && text.length > 0
                text: root.nextTodayEvent ? root.nextTodayEvent.title : ""
                elide: Text.ElideRight
                maximumLineCount: 1
                opacity: 0.85
                Layout.maximumWidth: Kirigami.Units.gridUnit * 10
            }
        }
    }

    fullRepresentation: PlasmaExtras.Representation {
        Layout.preferredWidth: Kirigami.Units.gridUnit * 22
        // Shrink to fit the content rather than always reserving a tall popup,
        // but cap it so a long list scrolls instead of growing without bound.
        readonly property int desiredBody:
            (editor.visible ? editor.implicitHeight + Kirigami.Units.smallSpacing * 2 : 0)
            + (errorLabel.visible ? errorLabel.implicitHeight + Kirigami.Units.smallSpacing * 2 : 0)
            + Math.max(eventList.contentHeight, Kirigami.Units.gridUnit * 3)
        Layout.minimumHeight: Kirigami.Units.gridUnit * 8
        Layout.preferredHeight: Math.min(Kirigami.Units.gridUnit * 30,
                                         desiredBody + heading.implicitHeight + Kirigami.Units.smallSpacing * 2)

        header: PlasmaExtras.PlasmoidHeading {
            id: heading
            RowLayout {
                anchors.fill: parent
                PlasmaComponents3.Label {
                    text: i18n("Meetings")
                    font.bold: true
                    Layout.fillWidth: true
                }
                PlasmaComponents3.ToolButton {
                    icon.name: root.editorVisible ? "dialog-cancel" : "list-add"
                    display: QQC2.AbstractButton.IconOnly
                    text: root.editorVisible ? i18n("Cancel") : i18n("New event")
                    enabled: root.editorVisible || root.writableCalendars.length > 0
                    onClicked: {
                        if (root.editorVisible) {
                            root.editorVisible = false
                        } else {
                            root.editingUid = ""
                            editor.reset(null)
                            root.editorVisible = true
                        }
                    }
                }
                PlasmaComponents3.ToolButton {
                    icon.name: "view-refresh"
                    onClicked: executable.refresh()
                }
            }
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            ColumnLayout {
                id: editor
                visible: root.editorVisible
                Layout.fillWidth: true
                Layout.margins: Kirigami.Units.smallSpacing
                spacing: Kirigami.Units.smallSpacing

                property string calendarId: ""

                function reset(event) {
                    const base = event ? new Date(event.start) : new Date(Date.now() + 3600 * 1000)
                    const end = event ? new Date(event.end) : new Date(base.getTime() + 1800 * 1000)
                    titleField.text = event ? event.title : ""
                    locationField.text = event ? event.location : ""
                    dateField.text = root.isoDate(base)
                    startField.text = root.isoTime(base)
                    endField.text = root.isoTime(end)
                    allDayCheck.checked = event ? event.allDay : false
                    calendarCombo.currentIndex = 0
                    root.editorError = ""
                }

                function submit() {
                    const quote = root.shellQuote
                    const dateText = dateField.text.trim()
                    const startIso = dateText + "T" + (allDayCheck.checked ? "00:00" : startField.text.trim())
                    const endIso = dateText + "T" + (allDayCheck.checked ? "00:00" : endField.text.trim())
                    let args
                    if (root.editingUid === "") {
                        const calendar = root.writableCalendars[calendarCombo.currentIndex]
                        if (!calendar) {
                            root.editorError = i18n("No writable calendar available")
                            return
                        }
                        args = "add --calendar " + calendar.id + (allDayCheck.checked ? " --all-day" : "")
                    } else {
                        args = "modify --uid " + quote(root.editingUid)
                    }
                    args += " --summary " + quote(titleField.text.trim())
                            + " --location " + quote(locationField.text.trim())
                            + " --start " + quote(startIso)
                            + " --end " + quote(endIso)
                    mutator.run(args)
                }

                PlasmaComponents3.TextField {
                    id: titleField
                    Layout.fillWidth: true
                    placeholderText: i18n("Title")
                }

                RowLayout {
                    Layout.fillWidth: true
                    PlasmaComponents3.TextField {
                        id: dateField
                        Layout.preferredWidth: Kirigami.Units.gridUnit * 6
                        placeholderText: "2026-01-31"
                    }
                    PlasmaComponents3.TextField {
                        id: startField
                        visible: !allDayCheck.checked
                        Layout.preferredWidth: Kirigami.Units.gridUnit * 3.5
                        placeholderText: "14:00"
                    }
                    PlasmaComponents3.Label {
                        visible: !allDayCheck.checked
                        text: "–"
                    }
                    PlasmaComponents3.TextField {
                        id: endField
                        visible: !allDayCheck.checked
                        Layout.preferredWidth: Kirigami.Units.gridUnit * 3.5
                        placeholderText: "15:00"
                    }
                    PlasmaComponents3.CheckBox {
                        id: allDayCheck
                        text: i18n("All day")
                        visible: root.editingUid === ""
                    }
                }

                PlasmaComponents3.TextField {
                    id: locationField
                    Layout.fillWidth: true
                    placeholderText: i18n("Location or meeting link")
                }

                RowLayout {
                    Layout.fillWidth: true
                    PlasmaComponents3.ComboBox {
                        id: calendarCombo
                        visible: root.editingUid === ""
                        Layout.fillWidth: true
                        model: root.writableCalendars.map(c => c.name)
                    }
                    Item { Layout.fillWidth: root.editingUid !== "" }
                    PlasmaComponents3.Button {
                        icon.name: "document-save"
                        text: root.editingUid === "" ? i18n("Add") : i18n("Save")
                        enabled: !root.mutationBusy && titleField.text.trim().length > 0
                        onClicked: editor.submit()
                    }
                }

                Kirigami.Separator {
                    Layout.fillWidth: true
                }
            }

            PlasmaComponents3.Label {
                id: errorLabel
                visible: root.editorError.length > 0
                text: root.editorError
                color: Kirigami.Theme.negativeTextColor
                wrapMode: Text.Wrap
                Layout.fillWidth: true
                Layout.margins: Kirigami.Units.smallSpacing
            }

            ListView {
                id: eventList
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                model: root.allEvents
                spacing: Kirigami.Units.smallSpacing
                QQC2.ScrollBar.vertical: QQC2.ScrollBar {}

                // Centered overlay rather than a ListView header: an invisible
                // header still reserves its height, leaving a blank gap above
                // the list once events exist.
                PlasmaExtras.PlaceholderMessage {
                    anchors.centerIn: parent
                    width: parent.width - Kirigami.Units.gridUnit * 4
                    visible: root.allEvents.length === 0
                    iconName: root.backendError ? "data-warning" : "view-calendar-day"
                    text: root.backendError
                          ? i18n("Could not read the calendar")
                          : i18n("No meetings in the next %1 hours", root.lookaheadHours)
                    explanation: root.backendError
                }

                section.property: "isToday"
                section.criteria: ViewSection.FullString
                section.delegate: Kirigami.ListSectionHeader {
                    width: eventList.width
                    text: section === "true" ? i18n("Today") : i18n("Upcoming")
                }

                delegate: PlasmaExtras.ListItem {
                    width: eventList.width

                    readonly property string eventKey: modelData.uid + "|" + modelData.start
                    readonly property bool expanded: root.expandedKey === eventKey

                    contentItem: ColumnLayout {
                        spacing: Kirigami.Units.smallSpacing

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing

                            // Clicking the text area toggles the detail view;
                            // the action buttons keep their own clicks.
                            MouseArea {
                                Layout.fillWidth: true
                                implicitHeight: infoRow.implicitHeight
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.expandedKey = expanded ? "" : eventKey

                                RowLayout {
                                    id: infoRow
                                    width: parent.width
                                    spacing: Kirigami.Units.smallSpacing

                                    Kirigami.Icon {
                                        source: "arrow-right"
                                        Layout.preferredWidth: Kirigami.Units.iconSizes.small
                                        Layout.preferredHeight: Kirigami.Units.iconSizes.small
                                        opacity: 0.6
                                        rotation: expanded ? 90 : 0
                                        Behavior on rotation {
                                            NumberAnimation { duration: Kirigami.Units.shortDuration }
                                        }
                                    }

                                ColumnLayout {
                                    id: infoColumn
                                    Layout.fillWidth: true
                                    spacing: 0

                                    RowLayout {
                                        PlasmaComponents3.Label {
                                            text: root.formatTimeRange(modelData)
                                            font.pointSize: Kirigami.Theme.smallFont.pointSize
                                            opacity: 0.7
                                        }
                                        PlasmaComponents3.Label {
                                            readonly property double minutes: root.minutesUntil(modelData)
                                            readonly property string label: root.dayLabel(modelData)
                                            text: label.length > 0 ? "· " + label : ""
                                            visible: text.length > 0
                                            font.pointSize: Kirigami.Theme.smallFont.pointSize
                                            color: modelData.isToday && minutes <= root.warnMinutesBefore
                                                   ? Kirigami.Theme.negativeTextColor
                                                   : Kirigami.Theme.textColor
                                            opacity: 0.85
                                        }
                                    }
                                    PlasmaComponents3.Label {
                                        text: modelData.title
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                    PlasmaComponents3.Label {
                                        text: modelData.location
                                        visible: modelData.location.length > 0
                                        elide: Text.ElideRight
                                        opacity: 0.6
                                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                                        Layout.fillWidth: true
                                    }
                                }
                                }
                            }

                            PlasmaComponents3.Button {
                                visible: modelData.joinUrl !== null
                                display: QQC2.AbstractButton.TextOnly
                                text: i18n("Join")
                                onClicked: Qt.openUrlExternally(modelData.joinUrl)
                            }

                            PlasmaComponents3.ToolButton {
                                icon.name: "document-edit"
                                display: QQC2.AbstractButton.IconOnly
                                text: modelData.recurs
                                      ? i18n("Edit (applies to the whole recurring series)")
                                      : i18n("Edit")
                                PlasmaComponents3.ToolTip.text: text
                                PlasmaComponents3.ToolTip.visible: hovered
                                onClicked: {
                                    root.editingUid = modelData.uid
                                    editor.reset(modelData)
                                    root.editorVisible = true
                                }
                            }

                            PlasmaComponents3.ToolButton {
                                readonly property bool confirming: root.confirmDeleteUid === modelData.uid
                                icon.name: confirming ? "dialog-warning" : "edit-delete"
                                display: QQC2.AbstractButton.IconOnly
                                text: confirming
                                      ? (modelData.recurs ? i18n("Click again to delete the whole recurring series") : i18n("Click again to delete"))
                                      : i18n("Delete")
                                PlasmaComponents3.ToolTip.text: text
                                PlasmaComponents3.ToolTip.visible: hovered || confirming
                                enabled: !root.mutationBusy
                                onClicked: {
                                    if (confirming) {
                                        root.confirmDeleteUid = ""
                                        confirmDeleteTimer.stop()
                                        mutator.run("delete --uid " + root.shellQuote(modelData.uid))
                                    } else {
                                        root.confirmDeleteUid = modelData.uid
                                        confirmDeleteTimer.restart()
                                    }
                                }
                            }
                        }

                        // Expanded detail view for the clicked meeting.
                        ColumnLayout {
                            visible: expanded
                            Layout.fillWidth: true
                            Layout.leftMargin: Kirigami.Units.smallSpacing
                            Layout.bottomMargin: Kirigami.Units.smallSpacing
                            spacing: Kirigami.Units.smallSpacing

                            PlasmaComponents3.Label {
                                text: root.formatFullDate(modelData)
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                                opacity: 0.7
                            }
                            PlasmaComponents3.Label {
                                visible: modelData.location.length > 0
                                text: modelData.location
                                wrapMode: Text.Wrap
                                Layout.fillWidth: true
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                                opacity: 0.7
                            }
                            PlasmaComponents3.Label {
                                text: modelData.description.length > 0
                                      ? modelData.description
                                      : i18n("No description")
                                opacity: modelData.description.length > 0 ? 1.0 : 0.5
                                font.italic: modelData.description.length === 0
                                wrapMode: Text.Wrap
                                Layout.fillWidth: true
                            }
                        }
                    }
                }
            }
        }
    }
}
