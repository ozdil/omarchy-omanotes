import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import "theme"

Item {
    id: root

    property int totalNotes: 0
    property int pinnedNotes: 0
    property int archivedNotes: 0
    property bool e2eeEnabled: false
    property bool isLoading: false
    property string errorMsg: ""
    property var notes: []
    property var selectedNote: null
    property string filterMode: "active" // "active", "pinned", "archived"
    property string searchQuery: ""

    readonly property string enginePath: {
        var base = decodeURIComponent(Qt.resolvedUrl(".").toString().replace(/^file:\/\//, ""));
        var parent = base.replace(/\/qml\/?$/, "");
        return parent + "/omanotes-engine";
    }

    readonly property string statusPath: {
        var base = decodeURIComponent(Qt.resolvedUrl(".").toString().replace(/^file:\/\//, ""));
        var parent = base.replace(/\/qml\/?$/, "");
        return parent + "/omanotes-status";
    }

    readonly property var displayNotes: {
        if (!root.notes || root.notes.length === 0) return [];
        var list = [];
        var query = root.searchQuery.toLowerCase().trim();

        for (var i = 0; i < root.notes.length; i++) {
            var n = root.notes[i];
            if (!n) continue;

            if (root.filterMode === "active" && n.archived) continue;
            if (root.filterMode === "pinned" && (!n.pinned || n.archived)) continue;
            if (root.filterMode === "archived" && !n.archived) continue;

            if (query.length > 0) {
                var titleMatch = (n.title || "").toLowerCase().indexOf(query) !== -1;
                var contentMatch = (n.content || "").toLowerCase().indexOf(query) !== -1;
                var itemMatch = false;
                if (n.checklist_items && n.checklist_items.length > 0) {
                    for (var j = 0; j < n.checklist_items.length; j++) {
                        if ((n.checklist_items[j].text || "").toLowerCase().indexOf(query) !== -1) {
                            itemMatch = true;
                            break;
                        }
                    }
                }
                if (!titleMatch && !contentMatch && !itemMatch) continue;
            }

            list.push(n);
        }
        return list;
    }

    function clearTransientState() {
        root.searchQuery = "";
        noteSearchInput.text = "";
        root.errorMsg = "";
    }

    function refresh() {
        if (!statusProc.running) {
            root.isLoading = true;
            statusProc.running = true;
        }
    }

    function runAction(cmd) {
        if (actionProc.running) return;
        root.errorMsg = "";
        actionProc.command = cmd;
        actionProc.running = true;
    }

    function togglePin(id) {
        if (!id) return;
        root.runAction([root.enginePath, "--toggle-pin", id]);
    }

    function toggleArchive(id) {
        if (!id) return;
        root.runAction([root.enginePath, "--toggle-archive", id]);
    }

    function deleteNote(id) {
        if (!id) return;
        root.runAction([root.enginePath, "--delete", id]);
        root.selectedNote = null;
    }

    function duplicateNote(id) {
        if (!id) return;
        root.runAction([root.enginePath, "--duplicate", id]);
    }

    function toggleItem(noteId, itemId) {
        if (!noteId || !itemId) return;
        root.runAction([root.enginePath, "--toggle-check", noteId, itemId]);
    }

    function addTemplate(type) {
        root.runAction([root.enginePath, "--add-template", type]);
    }

    Process {
        id: statusProc
        command: [root.statusPath]
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                root.isLoading = false;
                try {
                    var cleanText = String(text || "").slice(0, 1048576);
                    var data = JSON.parse(cleanText || "{}");
                    root.totalNotes = Number(data.total_notes) || 0;
                    root.pinnedNotes = Number(data.pinned_notes) || 0;
                    root.archivedNotes = Number(data.archived_notes) || 0;
                    root.e2eeEnabled = !!data.e2ee_enabled;
                    root.notes = data.notes || [];
                    root.errorMsg = data.success === false ? (data.message || "Failed to load notes.") : "";

                    // Reselect current note if still present, else select first note
                    if (root.selectedNote) {
                        var found = false;
                        for (var i = 0; i < root.notes.length; i++) {
                            if (root.notes[i].id === root.selectedNote.id) {
                                root.selectedNote = root.notes[i];
                                found = true;
                                break;
                            }
                        }
                        if (!found) {
                            root.selectedNote = root.notes.length > 0 ? root.notes[0] : null;
                        }
                    } else if (root.notes.length > 0) {
                        root.selectedNote = root.notes[0];
                    }
                } catch(e) {
                    root.errorMsg = "Failed to parse notes status. Run build.sh if the engine is not compiled yet.";
                }
            }
        }
        onExited: (exitCode) => {
            root.isLoading = false;
            if (exitCode !== 0 && root.errorMsg === "") {
                root.errorMsg = "Unable to run omanotes-status (exit " + exitCode + ").";
            }
        }
    }

    Process {
        id: actionProc
        onExited: (exitCode) => {
            if (exitCode !== 0) {
                root.errorMsg = "Action failed (exit " + exitCode + ").";
            }
            root.refresh();
        }
    }

    Component.onCompleted: refresh()
    Component.onDestruction: {
        if (statusProc.running) statusProc.running = false;
        if (actionProc.running) actionProc.running = false;
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 16
        spacing: 14

        // Header Bar
        Rectangle {
            Layout.fillWidth: true
            height: 68
            radius: Theme.radiusMd
            color: Theme.bgSurface
            border.color: Theme.border
            border.width: 1

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 16
                spacing: 12

                Text {
                    textFormat: Text.PlainText
                    text: Theme.iconNote
                    font.family: Theme.iconFont
                    font.pixelSize: 24
                    color: Theme.accent
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 2
                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: "OMANOTES ENCRYPTED VAULT"
                        font.family: Theme.fontFamily
                        font.pixelSize: 15
                        font.bold: true
                        color: Theme.textMain
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: "Argon2id & AES-256-GCM Secure Markdown & Checklist Notes"
                        font.family: Theme.fontFamily
                        font.pixelSize: 11
                        color: Theme.textMuted
                        elide: Text.ElideRight
                    }
                }

                // E2EE Pill
                Rectangle {
                    height: 32
                    implicitWidth: e2eeRow.implicitWidth + 20
                    radius: Theme.radiusSm
                    color: Theme.bgCard
                    border.color: Theme.border
                    border.width: 1

                    RowLayout {
                        id: e2eeRow
                        anchors.centerIn: parent
                        spacing: 8

                        Text {
                            textFormat: Text.PlainText
                            text: root.e2eeEnabled ? Theme.iconLock : Theme.iconUnlock
                            font.family: Theme.iconFont
                            font.pixelSize: 12
                            color: root.e2eeEnabled ? Theme.accentSuccess : Theme.accentWarning
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: root.e2eeEnabled ? "E2EE ENCRYPTED" : "STANDARD VAULT"
                            font.family: Theme.monoFont
                            font.pixelSize: 10
                            font.bold: true
                            color: Theme.textMain
                        }
                    }
                }

                // Add Template Action
                Rectangle {
                    height: 34
                    implicitWidth: addRow.implicitWidth + 20
                    radius: Theme.radiusSm
                    color: addArea.containsMouse ? Theme.bgCardHover : Theme.bgCard
                    border.color: Theme.border
                    border.width: 1

                    RowLayout {
                        id: addRow
                        anchors.centerIn: parent
                        spacing: 6

                        Text {
                            textFormat: Text.PlainText
                            text: Theme.iconPlus
                            font.family: Theme.iconFont
                            font.pixelSize: 12
                            color: Theme.accentSuccess
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: "New Checklist"
                            font.family: Theme.fontFamily
                            font.pixelSize: 11
                            color: Theme.textMain
                        }
                    }

                    MouseArea {
                        id: addArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.addTemplate("daily")
                    }
                }

                // Refresh Button
                Rectangle {
                    width: 36
                    height: 36
                    radius: Theme.radiusSm
                    color: refreshArea.containsMouse ? Theme.bgCardHover : Theme.bgCard
                    border.color: Theme.border
                    border.width: 1

                    Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: Theme.iconRefresh
                        font.family: Theme.iconFont
                        font.pixelSize: 14
                        color: Theme.textMain
                    }

                    MouseArea {
                        id: refreshArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.refresh()
                    }
                }
            }
        }

        // Error / Loading Banner
        Rectangle {
            Layout.fillWidth: true
            visible: root.errorMsg !== "" || (root.isLoading && root.notes.length === 0)
            implicitHeight: bannerText.implicitHeight + 14
            radius: Theme.radiusSm
            color: Theme.bgCard
            border.color: root.errorMsg !== "" ? Theme.accentDanger : Theme.border
            border.width: 1

            Text {
                id: bannerText
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                text: root.errorMsg !== "" ? root.errorMsg : "Loading notes..."
                font.family: Theme.fontFamily
                font.pixelSize: 11
                color: root.errorMsg !== "" ? Theme.accentDanger : Theme.textMuted
            }
        }

        // Main Layout: Master-Detail
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 14

            // Left Sidebar: Filters, Search & Note List
            Rectangle {
                Layout.preferredWidth: 380
                Layout.fillHeight: true
                radius: Theme.radiusMd
                color: Theme.bgSurface
                border.color: Theme.border
                border.width: 1

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 10

                    // Filters & Search
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        Repeater {
                            model: [
                                { id: "active", name: "Active" },
                                { id: "pinned", name: "Pinned" },
                                { id: "archived", name: "Archived" }
                            ]

                            delegate: Rectangle {
                                height: 26
                                Layout.fillWidth: true
                                radius: Theme.radiusSm
                                color: root.filterMode === modelData.id ? Theme.bgCardHover : Theme.bgCard
                                border.color: root.filterMode === modelData.id ? Theme.borderLight : Theme.border
                                border.width: 1

                                Text {
                                    textFormat: Text.PlainText
                                    anchors.centerIn: parent
                                    text: modelData.name
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 10
                                    font.bold: root.filterMode === modelData.id
                                    color: root.filterMode === modelData.id ? Theme.textMain : Theme.textMuted
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.filterMode = modelData.id
                                }
                            }
                        }
                    }

                    // Search Field
                    Rectangle {
                        Layout.fillWidth: true
                        height: 32
                        radius: Theme.radiusSm
                        color: Theme.bgCard
                        border.color: noteSearchInput.activeFocus ? Theme.borderLight : Theme.border
                        border.width: 1

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            spacing: 6

                            Text {
                                textFormat: Text.PlainText
                                text: Theme.iconSearch
                                font.family: Theme.iconFont
                                font.pixelSize: 12
                                color: Theme.textMuted
                            }

                            BoundedTextInput {
                                id: noteSearchInput
                                Layout.fillWidth: true
                                font.family: Theme.fontFamily
                                font.pixelSize: 11
                                color: Theme.textMain
                                placeholderText: "Search notes and items..."
                                placeholderTextColor: Theme.textDim
                                maxLength: 256
                                onTextChanged: root.searchQuery = text
                                Keys.onEscapePressed: {
                                    text = "";
                                    focus = false;
                                }
                            }
                        }
                    }

                    // Notes List
                    ListView {
                        id: notesListView
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        spacing: 6
                        model: root.displayNotes

                        delegate: Rectangle {
                            width: notesListView.width
                            height: 64
                            radius: Theme.radiusSm
                            color: root.selectedNote && root.selectedNote.id === modelData.id ? Theme.bgCardHover : Theme.bgCard
                            border.color: root.selectedNote && root.selectedNote.id === modelData.id ? Theme.accent : Theme.border
                            border.width: 1

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.selectedNote = modelData
                            }

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 10
                                spacing: 4

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6

                                    Text {
                                        textFormat: Text.PlainText
                                        text: modelData.is_checklist ? Theme.iconList : Theme.iconNote
                                        font.family: Theme.iconFont
                                        font.pixelSize: 12
                                        color: Theme.accent
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        Layout.fillWidth: true
                                        text: modelData.title || "Untitled Note"
                                        font.family: Theme.fontFamily
                                        font.pixelSize: 12
                                        font.bold: true
                                        color: Theme.textMain
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        visible: !!modelData.pinned
                                        text: Theme.iconPin
                                        font.family: Theme.iconFont
                                        font.pixelSize: 11
                                        color: Theme.accentWarning
                                    }
                                }

                                Text {
                                    textFormat: Text.PlainText
                                    Layout.fillWidth: true
                                    text: modelData.is_checklist ? ((modelData.checklist_items ? modelData.checklist_items.length : 0) + " items") : (modelData.content || "Empty content")
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 11
                                    color: Theme.textMuted
                                    elide: Text.ElideRight
                                }
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            anchors.centerIn: parent
                            visible: root.displayNotes.length === 0
                            text: "No notes found."
                            font.family: Theme.fontFamily
                            font.pixelSize: 12
                            color: Theme.textMuted
                        }
                    }
                }
            }

            // Right Detail Area: Note Editor & Checklist Inspector
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: Theme.radiusMd
                color: Theme.bgSurface
                border.color: Theme.border
                border.width: 1

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 16
                    spacing: 12
                    visible: root.selectedNote !== null

                    // Title & Actions Toolbar
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: root.selectedNote ? (root.selectedNote.title || "Untitled Note") : ""
                            font.family: Theme.fontFamily
                            font.pixelSize: 15
                            font.bold: true
                            color: Theme.textMain
                            elide: Text.ElideRight
                        }

                        // Toggle Pin
                        Rectangle {
                            width: 32
                            height: 32
                            radius: Theme.radiusSm
                            color: pinArea.containsMouse ? Theme.bgCardHover : Theme.bgCard
                            border.color: Theme.border
                            border.width: 1

                            Text {
                                textFormat: Text.PlainText
                                anchors.centerIn: parent
                                text: Theme.iconPin
                                font.family: Theme.iconFont
                                font.pixelSize: 12
                                color: (root.selectedNote && root.selectedNote.pinned) ? Theme.accentWarning : Theme.textMuted
                            }

                            MouseArea {
                                id: pinArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.selectedNote) root.togglePin(root.selectedNote.id)
                            }
                        }

                        // Toggle Archive
                        Rectangle {
                            width: 32
                            height: 32
                            radius: Theme.radiusSm
                            color: archiveArea.containsMouse ? Theme.bgCardHover : Theme.bgCard
                            border.color: Theme.border
                            border.width: 1

                            Text {
                                textFormat: Text.PlainText
                                anchors.centerIn: parent
                                text: Theme.iconArchive
                                font.family: Theme.iconFont
                                font.pixelSize: 12
                                color: (root.selectedNote && root.selectedNote.archived) ? Theme.accent : Theme.textMuted
                            }

                            MouseArea {
                                id: archiveArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.selectedNote) root.toggleArchive(root.selectedNote.id)
                            }
                        }

                        // Duplicate Note
                        Rectangle {
                            width: 32
                            height: 32
                            radius: Theme.radiusSm
                            color: dupArea.containsMouse ? Theme.bgCardHover : Theme.bgCard
                            border.color: Theme.border
                            border.width: 1

                            Text {
                                textFormat: Text.PlainText
                                anchors.centerIn: parent
                                text: Theme.iconCopy
                                font.family: Theme.iconFont
                                font.pixelSize: 12
                                color: Theme.textMuted
                            }

                            MouseArea {
                                id: dupArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.selectedNote) root.duplicateNote(root.selectedNote.id)
                            }
                        }

                        // Delete Note
                        Rectangle {
                            width: 32
                            height: 32
                            radius: Theme.radiusSm
                            color: delArea.containsMouse ? Theme.bgCardHover : Theme.bgCard
                            border.color: Theme.border
                            border.width: 1

                            Text {
                                textFormat: Text.PlainText
                                anchors.centerIn: parent
                                text: Theme.iconTrash
                                font.family: Theme.iconFont
                                font.pixelSize: 12
                                color: Theme.accentDanger
                            }

                            MouseArea {
                                id: delArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.selectedNote) root.deleteNote(root.selectedNote.id)
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 1
                        color: Theme.border
                    }

                    // Checklist view if note is checklist
                    ListView {
                        id: checklistListView
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        spacing: 8
                        visible: root.selectedNote && root.selectedNote.is_checklist
                        model: (root.selectedNote && root.selectedNote.checklist_items) ? root.selectedNote.checklist_items : []

                        delegate: Rectangle {
                            width: checklistListView.width
                            height: 38
                            radius: Theme.radiusSm
                            color: Theme.bgCard
                            border.color: Theme.border
                            border.width: 1

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (root.selectedNote) {
                                        root.toggleItem(root.selectedNote.id, modelData.id);
                                    }
                                }
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 12
                                anchors.rightMargin: 12
                                spacing: 10

                                Text {
                                    textFormat: Text.PlainText
                                    text: modelData.checked ? Theme.iconCheckSquare : Theme.iconSquare
                                    font.family: Theme.iconFont
                                    font.pixelSize: 14
                                    color: modelData.checked ? Theme.accentSuccess : Theme.textMuted
                                }

                                Text {
                                    textFormat: Text.PlainText
                                    Layout.fillWidth: true
                                    text: modelData.text || ""
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 12
                                    font.strikeout: !!modelData.checked
                                    color: modelData.checked ? Theme.textMuted : Theme.textMain
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    // Content TextArea if standard note
                    ScrollView {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: root.selectedNote && !root.selectedNote.is_checklist
                        clip: true

                        TextArea {
                            textFormat: TextEdit.PlainText
                            text: (root.selectedNote && root.selectedNote.content) ? root.selectedNote.content : ""
                            font.family: Theme.fontFamily
                            font.pixelSize: 13
                            color: Theme.textMain
                            wrapMode: Text.WordWrap
                            readOnly: true
                            background: Rectangle { color: "transparent" }
                        }
                    }
                }

                Text {
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    visible: root.selectedNote === null
                    text: "Select a note from the left panel to inspect and manage."
                    font.family: Theme.fontFamily
                    font.pixelSize: 13
                    color: Theme.textMuted
                }
            }
        }
    }
}
