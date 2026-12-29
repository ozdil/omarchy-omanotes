import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "qml"

Panel {
  id: root
  moduleName: "ozdil.omanotes"
  ipcTarget: "ozdil.omanotes"
  manageIpc: false

  // ---- Omarchy 4.6 Theme & Layout Tokens (zero hardcoded surface/text hex values)
  readonly property bool vertical: bar ? bar.vertical === true : false
  readonly property real barSize: {
    if (bar) {
      if (bar.barSize && bar.barSize > 0) return bar.barSize
      if (bar.size && bar.size > 0) return bar.size
      var dim = root.vertical ? bar.width : bar.height
      if (dim && dim > 0) return dim
    }
    return (Style.bar && Style.bar.iconSlot) ? Style.bar.iconSlot : 28
  }
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color warning: (bar && bar.warning) ? bar.warning : root.urgent
  readonly property color textSecondary: Util.alpha(foreground, 0.85)
  readonly property color textTertiary: Util.alpha(foreground, 0.65)
  readonly property color subtleFill: Util.alpha(foreground, 0.06)
  readonly property color hoverFill: bar ? Style.hoverFillFor(bar.foreground, Commons.Color.accent) : Util.alpha(foreground, 0.08)
  readonly property color selectedFill: bar ? Style.selectedFillFor(bar.foreground, Commons.Color.accent) : Util.alpha(accent, 0.16)
  readonly property string fontFamily: (bar && bar.fontFamily) || Style.font.family
  readonly property color borderSubtle: Util.alpha(foreground, 0.22)
  readonly property color barIconColor: (root.opened || root.e2eeEnabled) ? root.barForeground : Util.alpha(root.barForeground, 0.72)

  implicitWidth: root.vertical ? root.barSize : button.implicitWidth
  implicitHeight: root.vertical ? button.implicitHeight : root.barSize

  // ---- Plugin Settings & State
  readonly property int autoRefreshMs: Math.max(5, Math.min(300, parseInt(root.setting("autoRefreshSec", 10), 10) || 10)) * 1000
  property var allNotes: []
  property int totalNotes: 0
  property int pinnedNotesCount: 0
  property int archivedNotesCount: 0
  property bool e2eeEnabled: false
  property var cloudConfig: ({})
  property bool isLoading: false
  property bool hasLoadedOnce: false
  property string errorMsg: ""

  // ---- UI Navigation & Filter State
  property string filterMode: "all" // "all", "pinned", "checklist", "yellow", "green", "blue", "purple", "red", "teal"
  property string searchQuery: ""
  property string activeView: "notes" // "notes", "archived", "settings"
  property string toastMsg: ""
  property bool toastIsError: false
  property int cursorIndex: 0
  property bool cursorActive: false

  // ---- New Note Creation State
  property bool isCreatingChecklist: false
  property string newNoteTitle: ""
  property string newNoteContent: ""
  property string newNoteColor: "yellow"

  // ---- Settings Edit State
  property string e2eeInputPassword: ""
  property string cloudProviderInput: "rclone"
  property string cloudRemoteInput: "gdrive:OmarchyNotes"
  property string cloudGitInput: ""
  property bool isSyncing: false
  property bool showAboutModal: false

  // ---- Manifest Metadata (no hardcoded user home paths or self-declared verified flags)
  readonly property string homeDir: Quickshell.env("HOME") || ""
  readonly property string configDir: Quickshell.env("XDG_CONFIG_HOME") || (homeDir !== "" ? homeDir + "/.config" : "")
  readonly property string manifestPath: decodeURIComponent(Qt.resolvedUrl("manifest.json").toString().replace(/^file:\/\//, ""))
  readonly property string manifestFallbackPath: configDir !== "" ? (configDir + "/omarchy/plugins/ozdil.omanotes/manifest.json") : ""

  property string pluginName: "OmaNotes"
  property string pluginVersion: "1.5.0"
  property string pluginDescription: "Zero-Knowledge E2EE Google Keep alternative for Omarchy Linux with Argon2id v2 KDF, encrypted checklists, and cloud sync."
  property string pluginAuthor: "Ozan Özdil (ozdil)"
  property string pluginLicense: "MIT"

  // ---- Stdin Framing Payload Buffers (cleared immediately after handoff or exit)
  property string pendingActionPayload: ""
  property string pendingSyncPayload: ""
  property string pendingToastOnSuccess: ""
  property bool pendingClearComposer: false

  // ---- Filtered Note Lists
  readonly property var pinnedNotesList: {
    var out = []
    if (!root.allNotes) return out
    if (root.filterMode !== "all" && root.filterMode !== "pinned") return out
    for (var i = 0; i < root.allNotes.length; i++) {
      var n = root.allNotes[i]
      if (n && !n.archived && n.pinned && root.matchesFilter(n)) out.push(n)
    }
    return out
  }

  readonly property var otherNotesList: {
    var out = []
    if (!root.allNotes) return out
    if (root.filterMode === "pinned") return out
    for (var i = 0; i < root.allNotes.length; i++) {
      var n = root.allNotes[i]
      if (n && !n.archived && !n.pinned && root.matchesFilter(n)) out.push(n)
    }
    return out
  }

  readonly property var archivedNotesList: {
    var out = []
    if (!root.allNotes) return out
    for (var i = 0; i < root.allNotes.length; i++) {
      var n = root.allNotes[i]
      if (n && n.archived && root.matchesSearch(n)) out.push(n)
    }
    return out
  }

  readonly property var activeNavNotes: root.activeView === "archived"
    ? root.archivedNotesList
    : root.pinnedNotesList.concat(root.otherNotesList)

  readonly property string selectedNavNoteId: {
    if (!root.cursorActive || root.activeView === "settings") return ""
    if (root.cursorIndex < 0 || root.cursorIndex >= root.activeNavNotes.length) return ""
    var n = root.activeNavNotes[root.cursorIndex]
    return (n && n.id) ? String(n.id) : ""
  }

  readonly property bool inputHasFocus:
    e2eePwdField.activeFocus ||
    cloudRemoteField.activeFocus ||
    cloudGitField.activeFocus ||
    newNoteTitleField.activeFocus ||
    newNoteContentField.activeFocus ||
    searchField.activeFocus

  function loadManifest(rawJson) {
    try {
      if (!rawJson || String(rawJson).trim() === "") return
      var parsed = JSON.parse(rawJson)
      if (parsed.name) root.pluginName = String(parsed.name)
      if (parsed.version) root.pluginVersion = String(parsed.version)
      if (parsed.description) root.pluginDescription = String(parsed.description)
      if (parsed.author) root.pluginAuthor = String(parsed.author)
      if (parsed.license) root.pluginLicense = String(parsed.license)
    } catch (e) {}
  }

  function safeOpenUrl(url) {
    if (typeof url !== "string") return false
    if (/[\s\x00-\x1f\x7f-\x9f\xa0\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff\\]/.test(url)) return false
    if (!/^https:\/\/[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?(?::\d{1,5})?(?:[/?#].*)?$/i.test(url)) return false
    Qt.openUrlExternally(url)
    return true
  }

  function resolveEnginePath() {
    return decodeURIComponent(Qt.resolvedUrl("omanotes-engine").toString().replace(/^file:\/\//, ""))
  }

  function showToast(msg, isError) {
    root.toastMsg = String(msg || "")
    root.toastIsError = !!isError
    toastTimer.restart()
  }

  function clearSecrets() {
    root.e2eeInputPassword = ""
    root.pendingActionPayload = ""
    root.pendingSyncPayload = ""
    if (typeof e2eePwdField !== "undefined" && e2eePwdField) {
      e2eePwdField.clear()
    }
  }

  function refresh() {
    if (!statusProc.running) {
      root.isLoading = true
      statusProc.running = true
    }
  }

  function switchView(viewName) {
    root.activeView = viewName
    root.cursorIndex = 0
    root.cursorActive = false
    if (scrollArea && scrollArea.contentItem) {
      scrollArea.contentItem.contentY = 0
    }
  }

  function runAction(cmd, payload, toastText, clearComposer) {
    if (actionProc.running) {
      root.showToast("Another action is in progress...", false)
      return false
    }
    root.errorMsg = ""
    root.pendingActionPayload = payload || ""
    root.pendingToastOnSuccess = toastText || ""
    root.pendingClearComposer = !!clearComposer
    actionProc.command = cmd
    actionProc.running = true
    return true
  }

  // --- Note & Checklist Actions ---
  function addFromClipboard(color) {
    root.runAction(
      [root.resolveEnginePath(), "--add-clipboard", color || root.newNoteColor],
      "",
      "Added note from clipboard",
      false
    )
  }

  function addTemplate(type) {
    var label = (type === "shopping" ? "Grocery List" : (type === "daily" ? "Daily Priorities" : (type === "idea" ? "New Idea" : "Reminder")))
    root.runAction(
      [root.resolveEnginePath(), "--add-template", type],
      "",
      "Created " + label,
      false
    )
  }

  function duplicateNote(id) {
    if (!id) return
    root.runAction([root.resolveEnginePath(), "--duplicate", id], "", "Note duplicated", false)
  }

  function clearCompleted(id) {
    if (!id) return
    root.runAction([root.resolveEnginePath(), "--clear-completed", id], "", "Completed items cleared", false)
  }

  function deleteNote(id) {
    if (!id) return
    root.runAction([root.resolveEnginePath(), "--delete", id], "", "Note deleted", false)
  }

  function togglePin(id) {
    if (!id) return
    root.runAction([root.resolveEnginePath(), "--toggle-pin", id], "", "", false)
  }

  function toggleArchive(id) {
    if (!id) return
    root.runAction([root.resolveEnginePath(), "--toggle-archive", id], "", "Note archive updated", false)
  }

  function setNoteColor(id, color) {
    if (!id || !color) return
    root.runAction([root.resolveEnginePath(), "--set-color", id, color], "", "", false)
  }

  function toggleCheckItem(noteId, itemId) {
    if (!noteId || !itemId) return
    root.runAction([root.resolveEnginePath(), "--toggle-check", noteId, itemId], "", "", false)
  }

  function addManualNote() {
    var title = root.newNoteTitle.trim()
    var content = root.newNoteContent.trim()
    if (!title && !content) return

    var payload = {
      title: title || "Quick Note",
      content: content,
      color: root.newNoteColor,
      is_checklist: root.isCreatingChecklist,
      tags: []
    }
    root.runAction([root.resolveEnginePath(), "--add"], JSON.stringify(payload), "Note saved", true)
  }

  function saveE2EEPassword() {
    var pwd = root.e2eeInputPassword
    var ok = root.runAction(
      [root.resolveEnginePath(), "--set-e2ee"],
      JSON.stringify({ password: pwd }),
      pwd ? "E2EE Master Password updated" : "E2EE Encryption disabled",
      false
    )
    if (ok) {
      root.e2eeInputPassword = ""
      e2eePwdField.clear()
    }
  }

  function saveCloudSettings() {
    var payload = {
      provider: root.cloudProviderInput,
      rclone_remote: root.cloudRemoteInput,
      git_remote: root.cloudGitInput,
      auto_sync: false
    }
    root.runAction([root.resolveEnginePath(), "--set-cloud"], JSON.stringify(payload), "Cloud configuration saved", false)
  }

  function triggerCloudSync() {
    if (root.isSyncing || syncProc.running) return
    root.isSyncing = true
    var pwd = root.e2eeInputPassword
    root.pendingSyncPayload = JSON.stringify({ password: pwd })
    root.e2eeInputPassword = ""
    e2eePwdField.clear()
    syncProc.command = [root.resolveEnginePath(), "--sync"]
    syncProc.running = true
    root.showToast("Syncing with cloud...", false)
  }

  function hasCheckedItems(note) {
    if (!note || !note.is_checklist || !note.checklist_items) return false
    for (var i = 0; i < note.checklist_items.length; i++) {
      if (note.checklist_items[i] && note.checklist_items[i].checked) return true
    }
    return false
  }

  // ---- Theme-adaptive semantic card tints (no hardcoded hex surface/text colors)
  function getCardHue(colorKey) {
    switch (colorKey) {
      case "yellow": return Qt.rgba(0.92, 0.72, 0.24, 1.0)
      case "green":  return Qt.rgba(0.32, 0.76, 0.45, 1.0)
      case "blue":   return Qt.rgba(0.34, 0.62, 0.90, 1.0)
      case "purple": return Qt.rgba(0.70, 0.44, 0.84, 1.0)
      case "red":    return Qt.rgba(0.88, 0.36, 0.40, 1.0)
      case "teal":   return Qt.rgba(0.26, 0.72, 0.72, 1.0)
      default:       return root.foreground
    }
  }

  function getCardBg(colorKey) {
    if (!colorKey || colorKey === "default") return root.subtleFill
    return Util.alpha(root.getCardHue(colorKey), 0.14)
  }

  function getCardBorder(colorKey) {
    if (!colorKey || colorKey === "default") return root.borderSubtle
    return Util.alpha(root.getCardHue(colorKey), 0.52)
  }

  function matchesSearch(note) {
    var q = root.searchQuery.toLowerCase().trim()
    if (q === "") return true
    var t = String(note.title || "").toLowerCase()
    var c = String(note.content || "").toLowerCase()
    if (t.indexOf(q) !== -1 || c.indexOf(q) !== -1) return true
    if (note.checklist_items && note.checklist_items.length > 0) {
      for (var i = 0; i < note.checklist_items.length; i++) {
        if (String(note.checklist_items[i].text || "").toLowerCase().indexOf(q) !== -1) return true
      }
    }
    return false
  }

  function matchesFilter(note) {
    if (root.filterMode === "pinned" && !note.pinned) return false
    if (root.filterMode === "checklist" && !note.is_checklist) return false
    if (["yellow", "green", "blue", "purple", "red", "teal"].indexOf(root.filterMode) !== -1) {
      if (note.color !== root.filterMode) return false
    }
    return root.matchesSearch(note)
  }

  onOpenedChanged: {
    if (opened) {
      root.showAboutModal = false
      root.cursorActive = false
      root.cursorIndex = 0
      root.refresh()
      Qt.callLater(function() { keyCatcher.forceActiveFocus() })
    } else {
      root.clearSecrets()
    }
  }

  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): void { root.refresh() }
    function sync(): void { root.triggerCloudSync() }
    function paste(): void { root.addFromClipboard("yellow") }
  }

  Process {
    id: statusProc
    command: [root.resolveEnginePath(), "--status"]
    stdout: StdioCollector {
      id: statusStdout
      waitForEnd: true
      onStreamFinished: {
        root.isLoading = false
        root.hasLoadedOnce = true
        try {
          var cleanText = String(text || "").slice(0, 524288)
          if (cleanText.trim() === "") return
          var d = JSON.parse(cleanText)
          if (d.success) {
            root.allNotes = d.notes || []
            root.totalNotes = Number(d.total_notes) || 0
            root.pinnedNotesCount = Number(d.pinned_notes) || 0
            root.archivedNotesCount = Number(d.archived_notes) || 0
            root.e2eeEnabled = !!d.e2ee_enabled
            root.cloudConfig = d.cloud || ({})
            root.errorMsg = ""
            if (d.cloud) {
              root.cloudProviderInput = d.cloud.provider || "rclone"
              root.cloudRemoteInput = d.cloud.rclone_remote || "gdrive:OmarchyNotes"
              root.cloudGitInput = d.cloud.git_remote || ""
            }
          } else {
            root.errorMsg = String(d.message || "Failed to load notes state.")
          }
        } catch (e) {
          root.errorMsg = "Unable to parse engine output. Compile omanotes-engine with build.sh."
        }
      }
    }
    stderr: StdioCollector {
      id: statusStderr
      waitForEnd: true
    }
    onExited: function(exitCode) {
      root.isLoading = false
      root.hasLoadedOnce = true
      if (exitCode !== 0 && root.errorMsg === "") {
        var detail = String(statusStderr.text || "").trim().slice(0, 200)
        root.errorMsg = detail !== "" ? detail : "Engine exited with status " + exitCode + ". Run build.sh to compile."
      }
    }
  }

  FileView {
    id: manifestWatcher
    path: root.manifestPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: root.loadManifest(text())
    onLoadFailed: {
      if (root.manifestFallbackPath !== "") manifestFallbackWatcher.reload()
    }
    onFileChanged: reload()
  }

  FileView {
    id: manifestFallbackWatcher
    path: root.manifestFallbackPath
    watchChanges: root.manifestFallbackPath !== ""
    atomicWrites: true
    printErrors: false
    onLoaded: {
      if (root.manifestFallbackPath !== "") root.loadManifest(text())
    }
    onFileChanged: {
      if (root.manifestFallbackPath !== "") reload()
    }
  }

  Process {
    id: actionProc
    stdinEnabled: true
    stderr: StdioCollector {
      id: actionStderr
      waitForEnd: true
    }
    onStarted: {
      if (root.pendingActionPayload !== "") {
        actionProc.write(root.pendingActionPayload + "\n")
        root.pendingActionPayload = ""
      }
    }
    onExited: function(exitCode) {
      root.pendingActionPayload = ""
      var msg = root.pendingToastOnSuccess
      var clearComp = root.pendingClearComposer
      root.pendingToastOnSuccess = ""
      root.pendingClearComposer = false
      if (exitCode !== 0) {
        var errText = String(actionStderr.text || "").trim().slice(0, 180)
        root.showToast(errText !== "" ? errText : ("Action failed (exit " + exitCode + ")"), true)
      } else {
        if (clearComp) {
          root.newNoteTitle = ""
          root.newNoteContent = ""
        }
        if (msg !== "") root.showToast(msg, false)
      }
      root.refresh()
    }
  }

  Process {
    id: syncProc
    stdinEnabled: true
    onStarted: {
      if (root.pendingSyncPayload !== "") {
        syncProc.write(root.pendingSyncPayload + "\n")
        root.pendingSyncPayload = ""
      }
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.isSyncing = false
        try {
          var cleanText = String(text || "").slice(0, 65536)
          var d = JSON.parse(cleanText)
          root.showToast(d.message || "Sync completed", d.success === false)
        } catch (e) {
          root.showToast("Sync response could not be parsed", true)
        }
        root.refresh()
      }
    }
    stderr: StdioCollector {
      id: syncStderr
      waitForEnd: true
    }
    onExited: function(exitCode) {
      root.pendingSyncPayload = ""
      if (exitCode !== 0 && root.isSyncing) {
        root.isSyncing = false
        var errText = String(syncStderr.text || "").trim().slice(0, 180)
        root.showToast(errText !== "" ? errText : ("Sync failed (exit " + exitCode + ")"), true)
      } else if (root.isSyncing) {
        root.isSyncing = false
      }
    }
  }

  Timer {
    id: toastTimer
    interval: 3500
    onTriggered: {
      root.toastMsg = ""
      root.toastIsError = false
    }
  }

  Timer {
    id: autoRefreshTimer
    interval: root.autoRefreshMs
    repeat: true
    running: root.opened
    onTriggered: root.refresh()
  }

  Component.onCompleted: refresh()

  Component.onDestruction: {
    root.clearSecrets()
    if (statusProc.running) statusProc.running = false
    if (actionProc.running) actionProc.running = false
    if (syncProc.running) syncProc.running = false
    if (autoRefreshTimer.running) autoRefreshTimer.running = false
    if (toastTimer.running) toastTimer.running = false
  }

  // ---- Shared Note Card Component (no fragile parent.parent.parent lookups)
  Component {
    id: noteCardComponent

    BorderSurface {
      id: cardSurface
      property var note: ({})
      property bool isArchivedView: false
      readonly property string noteId: (note && note.id) ? String(note.id) : ""
      readonly property bool isCursorSelected: root.selectedNavNoteId !== "" && root.selectedNavNoteId === noteId

      radius: Style.cornerRadius
      color: root.getCardBg(note.color)
      borderSpec: Border.controlSpec(
        isCursorSelected ? "selected" : "normal",
        root.foreground,
        isCursorSelected ? root.accent : root.getCardBorder(note.color)
      )
      implicitHeight: cardCol.implicitHeight + Style.space(20)
      clip: true

      Column {
        id: cardCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Style.space(10)
        spacing: Style.space(6)

        RowLayout {
          width: parent.width
          spacing: Style.space(4)

          Text {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            textFormat: Text.PlainText
            text: cardSurface.note.title || "Untitled"
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
            color: root.foreground
            elide: Text.ElideRight
          }

          Button {
            visible: !cardSurface.isArchivedView
            bordered: false
            text: cardSurface.note.pinned ? "󰤱" : "󰤰"
            tooltipText: cardSurface.note.pinned ? "Unpin note" : "Pin note"
            foreground: cardSurface.note.pinned ? root.accent : root.textSecondary
            fontFamily: root.fontFamily
            onClicked: root.togglePin(cardSurface.noteId)
          }
        }

        // Checklist view (interactive checkboxes)
        Column {
          width: parent.width
          spacing: Style.space(4)
          visible: cardSurface.note.is_checklist && cardSurface.note.checklist_items && cardSurface.note.checklist_items.length > 0

          Repeater {
            model: cardSurface.note.checklist_items || []
            delegate: RowLayout {
              id: checkDelegate
              required property var modelData
              width: parent.width
              spacing: Style.space(4)

              Button {
                bordered: false
                text: checkDelegate.modelData.checked ? "󰄲" : "󰄱"
                foreground: checkDelegate.modelData.checked ? root.accent : root.foreground
                fontFamily: root.fontFamily
                onClicked: root.toggleCheckItem(cardSurface.noteId, checkDelegate.modelData.id)
              }

              Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                textFormat: Text.PlainText
                text: checkDelegate.modelData.text || ""
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.strikeout: !!checkDelegate.modelData.checked
                color: checkDelegate.modelData.checked ? root.textTertiary : root.foreground
                wrapMode: Text.WordWrap
              }
            }
          }
        }

        // Plaintext view
        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: cardSurface.note.content || ""
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          color: root.textSecondary
          wrapMode: Text.WordWrap
          visible: !cardSurface.note.is_checklist && (cardSurface.note.content || "") !== ""
        }

        // Bottom actions (mouse-first tools)
        RowLayout {
          width: parent.width
          spacing: Style.space(2)

          Row {
            spacing: Style.space(3)
            visible: !cardSurface.isArchivedView
            Repeater {
              model: ["yellow", "green", "blue", "purple", "red", "teal"]
              delegate: Rectangle {
                id: swatchDelegate
                required property string modelData
                width: Style.space(12)
                height: Style.space(12)
                radius: Style.space(6)
                color: root.getCardBg(swatchDelegate.modelData)
                border.color: cardSurface.note.color === swatchDelegate.modelData ? root.accent : root.getCardBorder(swatchDelegate.modelData)
                border.width: cardSurface.note.color === swatchDelegate.modelData ? 2 : 1
                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.setNoteColor(cardSurface.noteId, swatchDelegate.modelData)
                }
              }
            }
          }

          Item { Layout.fillWidth: true }

          Button {
            visible: root.hasCheckedItems(cardSurface.note)
            bordered: false
            text: "󰃢"
            tooltipText: "Clear completed items"
            foreground: root.textSecondary
            fontFamily: root.fontFamily
            onClicked: root.clearCompleted(cardSurface.noteId)
          }

          Button {
            bordered: false
            text: cardSurface.isArchivedView ? "󰁯" : "󰀼"
            tooltipText: cardSurface.isArchivedView ? "Unarchive note" : "Archive note"
            foreground: root.textSecondary
            fontFamily: root.fontFamily
            onClicked: root.toggleArchive(cardSurface.noteId)
          }

          Button {
            bordered: false
            text: "󰆏"
            tooltipText: "Duplicate note"
            foreground: root.textSecondary
            fontFamily: root.fontFamily
            onClicked: root.duplicateNote(cardSurface.noteId)
          }

          Button {
            bordered: false
            text: "󰅖"
            tooltipText: "Delete note"
            foreground: root.urgent
            fontFamily: root.fontFamily
            onClicked: root.deleteNote(cardSurface.noteId)
          }
        }
      }
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰠮"
    useActiveColor: false
    foreground: root.barIconColor
    tooltipText: "OmaNotes: " + root.totalNotes + " notes" + (root.e2eeEnabled ? " (E2EE Protected)" : "")
    onPressed: function(b) {
      root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(660))
    contentHeight: panel.fittedContentHeight(
      root.showAboutModal
        ? aboutColumn.implicitHeight + Style.space(28)
        : panelColumn.implicitHeight + Style.space(24),
      Style.space(840)
    )

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: root.inputHasFocus

      onCloseRequested: {
        if (root.showAboutModal) {
          root.showAboutModal = false
        } else {
          root.close()
        }
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) {
        if (root.showAboutModal || root.activeView === "settings") return
        if (dy !== 0 && root.activeNavNotes.length > 0) {
          root.cursorActive = true
          root.cursorIndex = Math.max(0, Math.min(root.activeNavNotes.length - 1, root.cursorIndex + dy))
        }
      }
      onActivateRequested: {
        if (root.showAboutModal || root.activeView === "settings") return
        if (root.cursorActive && root.selectedNavNoteId !== "") {
          if (root.activeView === "archived") root.toggleArchive(root.selectedNavNoteId)
          else root.togglePin(root.selectedNavNoteId)
        }
      }
      onTextKey: function(t) {
        if (t === "a" || t === "A") {
          root.showAboutModal = !root.showAboutModal
          return
        }
        if (root.showAboutModal) return
        if (t === "r" || t === "R") {
          root.refresh()
        } else if (t === "v" || t === "V") {
          root.addFromClipboard("yellow")
        } else if (t === "s" || t === "S") {
          root.triggerCloudSync()
        } else if (t === "1") {
          root.switchView("notes")
        } else if (t === "2") {
          root.switchView("archived")
        } else if (t === "3") {
          root.switchView("settings")
        } else if (t === "/") {
          if (root.activeView === "settings") root.switchView("notes")
          Qt.callLater(function() { searchField.forceActiveFocus() })
        }
      }

      // ---- About View (inherits panel surface automatically for dark & light themes)
      Flickable {
        id: aboutFlick
        anchors.fill: parent
        visible: root.showAboutModal
        contentWidth: width
        contentHeight: aboutColumn.implicitHeight + Style.space(8)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height

        Column {
          id: aboutColumn
          width: aboutFlick.width
          spacing: Style.space(12)

          RowLayout {
            width: parent.width
            spacing: Style.space(8)

            Text {
              Layout.fillWidth: true
              Layout.minimumWidth: 0
              textFormat: Text.PlainText
              text: root.pluginName
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
            }

            Button {
              text: "\uf00d"
              tooltipText: "Close"
              bordered: true
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.showAboutModal = false
            }
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            text: "Version: " + root.pluginVersion + "\nDeveloper: " + root.pluginAuthor + "\nLicense: " + root.pluginLicense + "\n\n" + root.pluginDescription
            color: root.textSecondary
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            lineHeight: 1.35
          }

          PanelSeparator {
            width: parent.width
            foreground: root.foreground
          }

          Button {
            width: parent.width
            text: "GitHub / Source Code"
            iconText: "󰊤"
            bordered: true
            foreground: root.foreground
            accent: root.accent
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            onClicked: root.safeOpenUrl("https://github.com/ozdil/omarchy-omanotes")
          }

          Button {
            width: parent.width
            text: "Buy Me a Coffee"
            iconText: "󰅶"
            bordered: true
            foreground: root.foreground
            accent: root.accent
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            onClicked: root.safeOpenUrl("https://buymeacoffee.com/ozdil")
          }
        }
      }

      // ---- Main Panel Content
      ScrollView {
        id: scrollArea
        anchors.fill: parent
        visible: !root.showAboutModal
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical.policy: panelColumn.implicitHeight > height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff

        Column {
          id: panelColumn
          width: scrollArea.availableWidth
          spacing: Style.space(12)

          // ==================== Top Header ====================
          RowLayout {
            width: parent.width
            spacing: Style.space(10)

            Column {
              Layout.fillWidth: true
              Layout.minimumWidth: 0
              spacing: Style.space(2)

              Row {
                spacing: Style.space(8)
                width: parent.width

                Text {
                  textFormat: Text.PlainText
                  text: "OmaNotes"
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: true
                }

                BorderSurface {
                  anchors.verticalCenter: parent.verticalCenter
                  radius: Style.cornerRadius
                  color: root.e2eeEnabled ? root.selectedFill : "transparent"
                  borderSpec: Border.controlSpec(root.e2eeEnabled ? "selected" : "normal", root.foreground, root.accent)
                  implicitHeight: Style.space(18)
                  implicitWidth: e2eeBadgeText.implicitWidth + Style.space(10)

                  Text {
                    id: e2eeBadgeText
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    text: root.e2eeEnabled ? "E2EE ENCRYPTED" : "LOCAL"
                    color: root.e2eeEnabled ? root.accent : root.textTertiary
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption - 1
                    font.bold: true
                  }
                }
              }

              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.cloudConfig.last_sync_msg || "Zero-Knowledge Google Keep for Omarchy Linux"
                color: root.textTertiary
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
              }
            }

            Row {
              spacing: Style.space(6)

              Button {
                iconText: "󰋽"
                tooltipText: "About"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                bordered: true
                onClicked: root.showAboutModal = !root.showAboutModal
              }

              Button {
                text: root.isSyncing ? "Syncing..." : "Sync"
                iconText: "󰓦"
                enabled: !root.isSyncing
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.triggerCloudSync()
              }
            }
          }

          // ==================== View Tab Strip ====================
          RowLayout {
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: [
                { id: "notes", label: "Notes (" + Math.max(0, root.totalNotes - root.archivedNotesCount) + ")" },
                { id: "archived", label: "Archived (" + root.archivedNotesCount + ")" },
                { id: "settings", label: "Settings" }
              ]
              delegate: Button {
                required property var modelData
                Layout.fillWidth: true
                text: modelData.label
                selected: root.activeView === modelData.id
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.switchView(modelData.id)
              }
            }
          }

          // ==================== Toast / Error Banner ====================
          BorderSurface {
            width: parent.width
            visible: root.toastMsg !== ""
            radius: Style.cornerRadius
            color: root.subtleFill
            borderSpec: Border.flat(root.toastIsError ? root.urgent : root.accent, 1)
            implicitHeight: toastText.implicitHeight + Style.space(12)

            Text {
              id: toastText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(10)
              anchors.rightMargin: Style.space(10)
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              horizontalAlignment: Text.AlignHCenter
              text: root.toastMsg
              color: root.toastIsError ? root.urgent : root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }

          BorderSurface {
            width: parent.width
            visible: root.errorMsg !== ""
            radius: Style.cornerRadius
            color: root.subtleFill
            borderSpec: Border.flat(root.urgent, 1)
            implicitHeight: errBannerText.implicitHeight + Style.space(12)

            Text {
              id: errBannerText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(10)
              anchors.rightMargin: Style.space(10)
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              text: root.errorMsg
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          PanelSeparator {
            width: parent.width
            foreground: root.foreground
          }

          // ==================== SETTINGS VIEW ====================
          Column {
            width: parent.width
            visible: root.activeView === "settings"
            spacing: Style.space(12)

            PanelSectionHeader {
              text: "Zero-Knowledge End-to-End Encryption (E2EE)"
              width: parent.width
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Text {
              width: parent.width
              wrapMode: Text.WordWrap
              textFormat: Text.PlainText
              text: "Notes are encrypted locally with Argon2id v2 and AES-256-GCM before being sent to the cloud. Losing your master password makes encrypted backups unrecoverable."
              color: root.textTertiary
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              Rectangle {
                Layout.fillWidth: true
                implicitHeight: Style.space(34)
                radius: Style.space(6)
                color: "transparent"
                border.width: 1
                border.color: e2eePwdField.activeFocus ? root.accent : root.borderSubtle

                BoundedPasswordInput {
                  id: e2eePwdField
                  anchors.fill: parent
                  leftPadding: Style.space(8)
                  rightPadding: Style.space(8)
                  font.family: root.fontFamily
                  placeholderTextColor: root.textTertiary
                  maskColor: root.foreground
                  maxLength: 256
                  placeholderText: "Enter E2EE Master Password..."
                  onTextChanged: if (root.e2eeInputPassword !== text) root.e2eeInputPassword = text
                  onAccepted: root.saveE2EEPassword()
                  Keys.onEscapePressed: keyCatcher.forceActiveFocus()

                  Connections {
                    target: root
                    function onE2eeInputPasswordChanged() {
                      if (e2eePwdField.text !== root.e2eeInputPassword) {
                        e2eePwdField.text = root.e2eeInputPassword
                      }
                    }
                  }
                }
              }

              Button {
                text: "Save Key"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.saveE2EEPassword()
              }

              Button {
                text: "Clear"
                tooltipText: "Clear password from memory"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: {
                  root.clearSecrets()
                  root.showToast("Password cleared from memory", false)
                }
              }
            }

            Text {
              width: parent.width
              visible: e2eePwdField.pasteNotice !== ""
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              text: e2eePwdField.pasteNotice
              color: root.warning
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            PanelSeparator {
              width: parent.width
              foreground: root.foreground
            }

            PanelSectionHeader {
              text: "Cloud Sync Provider"
              width: parent.width
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Flow {
              width: parent.width
              spacing: Style.space(8)

              Button {
                text: "Google Drive / rclone"
                selected: root.cloudProviderInput === "rclone"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.cloudProviderInput = "rclone"
              }

              Button {
                text: "Private Git Repo"
                selected: root.cloudProviderInput === "git"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.cloudProviderInput = "git"
              }

              Button {
                text: "Local Only"
                selected: root.cloudProviderInput === "none"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.cloudProviderInput = "none"
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(6)
              visible: root.cloudProviderInput === "rclone"

              Text {
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: "rclone Remote Target (e.g. gdrive:OmarchyNotes or nextcloud:Notes)"
                color: root.textTertiary
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              Rectangle {
                width: parent.width
                implicitHeight: Style.space(34)
                radius: Style.space(6)
                color: "transparent"
                border.width: 1
                border.color: cloudRemoteField.activeFocus ? root.accent : root.borderSubtle

                BoundedTextInput {
                  id: cloudRemoteField
                  anchors.fill: parent
                  leftPadding: Style.space(8)
                  rightPadding: Style.space(8)
                  verticalAlignment: TextEdit.AlignVCenter
                  font.family: root.fontFamily
                  placeholderTextColor: root.textTertiary
                  color: root.foreground
                  maxLength: 512
                  placeholderText: "gdrive:OmarchyNotes"
                  Component.onCompleted: text = root.cloudRemoteInput
                  onTextChanged: if (root.cloudRemoteInput !== text) root.cloudRemoteInput = text
                  onAccepted: root.saveCloudSettings()
                  Keys.onEscapePressed: keyCatcher.forceActiveFocus()

                  Connections {
                    target: root
                    function onCloudRemoteInputChanged() {
                      if (cloudRemoteField.text !== root.cloudRemoteInput) {
                        cloudRemoteField.text = root.cloudRemoteInput
                      }
                    }
                  }
                }
              }

              Text {
                width: parent.width
                visible: cloudRemoteField.pasteNotice !== ""
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                text: cloudRemoteField.pasteNotice
                color: root.warning
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(6)
              visible: root.cloudProviderInput === "git"

              Text {
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: "Local Git Repository Directory (commits notes.enc; HTTPS or SSH origin only)"
                color: root.textTertiary
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              Rectangle {
                width: parent.width
                implicitHeight: Style.space(34)
                radius: Style.space(6)
                color: "transparent"
                border.width: 1
                border.color: cloudGitField.activeFocus ? root.accent : root.borderSubtle

                BoundedTextInput {
                  id: cloudGitField
                  anchors.fill: parent
                  leftPadding: Style.space(8)
                  rightPadding: Style.space(8)
                  verticalAlignment: TextEdit.AlignVCenter
                  font.family: root.fontFamily
                  placeholderTextColor: root.textTertiary
                  color: root.foreground
                  maxLength: 1024
                  placeholderText: "~/Documents/notes-vault"
                  Component.onCompleted: text = root.cloudGitInput
                  onTextChanged: if (root.cloudGitInput !== text) root.cloudGitInput = text
                  onAccepted: root.saveCloudSettings()
                  Keys.onEscapePressed: keyCatcher.forceActiveFocus()

                  Connections {
                    target: root
                    function onCloudGitInputChanged() {
                      if (cloudGitField.text !== root.cloudGitInput) {
                        cloudGitField.text = root.cloudGitInput
                      }
                    }
                  }
                }
              }

              Text {
                width: parent.width
                visible: cloudGitField.pasteNotice !== ""
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                text: cloudGitField.pasteNotice
                color: root.warning
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            Button {
              text: "Save Cloud Configuration"
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              onClicked: root.saveCloudSettings()
            }
          }

          // ==================== SEARCH BAR (Notes & Archived Views) ====================
          Rectangle {
            width: parent.width
            visible: root.activeView !== "settings"
            implicitHeight: Style.space(34)
            radius: Style.space(6)
            color: root.subtleFill
            border.width: 1
            border.color: searchField.activeFocus ? root.accent : root.borderSubtle

            RowLayout {
              anchors.fill: parent
              anchors.leftMargin: Style.space(8)
              anchors.rightMargin: Style.space(6)
              spacing: Style.space(6)

              Text {
                textFormat: Text.PlainText
                text: "󰍉"
                color: root.textTertiary
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }

              BoundedTextInput {
                id: searchField
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                verticalAlignment: TextEdit.AlignVCenter
                font.family: root.fontFamily
                placeholderTextColor: root.textTertiary
                color: root.foreground
                maxLength: 256
                placeholderText: "Search notes and checklist items... (/)"
                onTextChanged: if (root.searchQuery !== text) root.searchQuery = text
                Keys.onEscapePressed: keyCatcher.forceActiveFocus()

                Connections {
                  target: root
                  function onSearchQueryChanged() {
                    if (searchField.text !== root.searchQuery) {
                      searchField.text = root.searchQuery
                    }
                  }
                }
              }

              Button {
                visible: root.searchQuery !== ""
                bordered: false
                text: "󰅖"
                tooltipText: "Clear search"
                foreground: root.textSecondary
                fontFamily: root.fontFamily
                onClicked: root.searchQuery = ""
              }
            }
          }

          // ==================== ARCHIVED VIEW ====================
          Column {
            width: parent.width
            visible: root.activeView === "archived"
            spacing: Style.space(10)

            PanelSectionHeader {
              text: "ARCHIVED NOTES"
              width: parent.width
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Text {
              width: parent.width
              visible: root.archivedNotesList.length === 0
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              horizontalAlignment: Text.AlignHCenter
              text: root.searchQuery.trim() !== "" ? "No archived notes match your search." : "No archived notes yet."
              color: root.textTertiary
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Flow {
              width: parent.width
              spacing: Style.space(10)
              visible: root.archivedNotesList.length > 0

              Repeater {
                model: root.archivedNotesList
                delegate: Loader {
                  required property var modelData
                  width: Math.max(Style.space(180), Math.floor((parent.width - Style.space(10)) / 2))
                  sourceComponent: noteCardComponent
                  onLoaded: {
                    item.note = modelData
                    item.isArchivedView = true
                  }
                  onModelDataChanged: if (item) item.note = modelData
                }
              }
            }
          }

          // ==================== MAIN NOTES VIEW ====================
          Column {
            width: parent.width
            visible: root.activeView === "notes"
            spacing: Style.space(12)

            // ---------- 1-TAP KEYBOARDLESS ACTION BAR ----------
            Flow {
              width: parent.width
              spacing: Style.space(6)

              Button {
                text: "Paste from Clipboard"
                iconText: "󰅌"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.addFromClipboard("yellow")
              }

              Button {
                text: "Groceries"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.addTemplate("shopping")
              }

              Button {
                text: "Priorities"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.addTemplate("daily")
              }

              Button {
                text: "Idea"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.addTemplate("idea")
              }
            }

            // ---------- KEYBOARDLESS FILTER CHIPS ----------
            Flow {
              width: parent.width
              spacing: Style.space(6)

              Button {
                text: "All (" + Math.max(0, root.totalNotes - root.archivedNotesCount) + ")"
                selected: root.filterMode === "all"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.filterMode = "all"
              }

              Button {
                text: "Pinned (" + root.pinnedNotesCount + ")"
                selected: root.filterMode === "pinned"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.filterMode = "pinned"
              }

              Button {
                text: "󰄲 Checklist"
                selected: root.filterMode === "checklist"
                foreground: root.foreground
                accent: root.accent
                fontFamily: root.fontFamily
                onClicked: root.filterMode = "checklist"
              }

              Row {
                spacing: Style.space(4)
                Repeater {
                  model: ["yellow", "green", "blue", "purple", "red", "teal"]
                  delegate: Rectangle {
                    id: filterSwatch
                    required property string modelData
                    width: Style.space(22)
                    height: Style.space(22)
                    radius: Style.space(11)
                    color: root.getCardBg(filterSwatch.modelData)
                    border.color: root.filterMode === filterSwatch.modelData ? root.accent : root.getCardBorder(filterSwatch.modelData)
                    border.width: root.filterMode === filterSwatch.modelData ? 2 : 1

                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: {
                        root.filterMode = (root.filterMode === filterSwatch.modelData ? "all" : filterSwatch.modelData)
                      }
                    }
                  }
                }
              }
            }

            // ---------- MANUAL "TAKE A NOTE..." COMPOSER ----------
            BorderSurface {
              width: parent.width
              radius: Style.cornerRadius
              color: root.getCardBg(root.newNoteColor)
              borderSpec: Border.controlSpec("normal", root.foreground, root.getCardBorder(root.newNoteColor))
              implicitHeight: newNoteCol.implicitHeight + Style.space(20)
              clip: true

              Column {
                id: newNoteCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Style.space(10)
                spacing: Style.space(8)

                Rectangle {
                  width: parent.width
                  implicitHeight: Style.space(34)
                  radius: Style.space(6)
                  color: "transparent"
                  border.width: 1
                  border.color: newNoteTitleField.activeFocus ? root.accent : root.borderSubtle

                  BoundedTextInput {
                    id: newNoteTitleField
                    anchors.fill: parent
                    leftPadding: Style.space(8)
                    rightPadding: Style.space(8)
                    verticalAlignment: TextEdit.AlignVCenter
                    font.family: root.fontFamily
                    placeholderTextColor: root.textTertiary
                    color: root.foreground
                    maxLength: 256
                    placeholderText: "Title..."
                    onTextChanged: if (root.newNoteTitle !== text) root.newNoteTitle = text
                    onAccepted: newNoteContentField.forceActiveFocus()
                    Keys.onEscapePressed: keyCatcher.forceActiveFocus()

                    Connections {
                      target: root
                      function onNewNoteTitleChanged() {
                        if (newNoteTitleField.text !== root.newNoteTitle) {
                          newNoteTitleField.text = root.newNoteTitle
                        }
                      }
                    }
                  }
                }

                Rectangle {
                  width: parent.width
                  implicitHeight: root.isCreatingChecklist ? Style.space(64) : Style.space(36)
                  radius: Style.space(6)
                  color: "transparent"
                  border.width: 1
                  border.color: newNoteContentField.activeFocus ? root.accent : root.borderSubtle

                  BoundedTextInput {
                    id: newNoteContentField
                    anchors.fill: parent
                    leftPadding: Style.space(8)
                    rightPadding: Style.space(8)
                    topPadding: Style.space(6)
                    bottomPadding: Style.space(6)
                    multiline: root.isCreatingChecklist
                    verticalAlignment: root.isCreatingChecklist ? TextEdit.AlignTop : TextEdit.AlignVCenter
                    font.family: root.fontFamily
                    placeholderTextColor: root.textTertiary
                    color: root.foreground
                    maxLength: 4096
                    placeholderText: root.isCreatingChecklist ? "Checklist items (one per line)..." : "Take a note..."
                    onTextChanged: if (root.newNoteContent !== text) root.newNoteContent = text
                    onAccepted: if (!root.isCreatingChecklist) root.addManualNote()
                    Keys.onEscapePressed: keyCatcher.forceActiveFocus()

                    Connections {
                      target: root
                      function onNewNoteContentChanged() {
                        if (newNoteContentField.text !== root.newNoteContent) {
                          newNoteContentField.text = root.newNoteContent
                        }
                      }
                    }
                  }
                }

                RowLayout {
                  width: parent.width
                  spacing: Style.space(6)

                  Row {
                    spacing: Style.space(4)
                    Repeater {
                      model: ["yellow", "green", "blue", "purple", "red", "teal"]
                      delegate: Rectangle {
                        id: composerSwatch
                        required property string modelData
                        width: Style.space(18)
                        height: Style.space(18)
                        radius: Style.space(9)
                        color: root.getCardBg(composerSwatch.modelData)
                        border.color: root.newNoteColor === composerSwatch.modelData ? root.accent : root.getCardBorder(composerSwatch.modelData)
                        border.width: root.newNoteColor === composerSwatch.modelData ? 2 : 1

                        MouseArea {
                          anchors.fill: parent
                          cursorShape: Qt.PointingHandCursor
                          onClicked: root.newNoteColor = composerSwatch.modelData
                        }
                      }
                    }
                  }

                  Item { Layout.fillWidth: true }

                  Button {
                    text: root.isCreatingChecklist ? "󰄲 List" : "󰠮 Note"
                    selected: root.isCreatingChecklist
                    foreground: root.foreground
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onClicked: root.isCreatingChecklist = !root.isCreatingChecklist
                  }

                  Button {
                    text: "Save"
                    iconText: "󰐕"
                    foreground: root.foreground
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onClicked: root.addManualNote()
                  }
                }
              }
            }

            // ---------- LOADING / EMPTY STATE ----------
            Text {
              width: parent.width
              visible: root.isLoading && !root.hasLoadedOnce
              textFormat: Text.PlainText
              horizontalAlignment: Text.AlignHCenter
              text: "Loading notes..."
              color: root.textTertiary
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Text {
              width: parent.width
              visible: root.hasLoadedOnce && root.errorMsg === "" && root.pinnedNotesList.length === 0 && root.otherNotesList.length === 0
              textFormat: Text.PlainText
              wrapMode: Text.WordWrap
              horizontalAlignment: Text.AlignHCenter
              text: (root.searchQuery.trim() !== "" || root.filterMode !== "all")
                ? "No notes match the current filter."
                : "No active notes yet. Create one above or paste from clipboard."
              color: root.textTertiary
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            // ---------- PINNED SECTION ----------
            Column {
              width: parent.width
              spacing: Style.space(8)
              visible: root.pinnedNotesList.length > 0

              PanelSectionHeader {
                text: "PINNED"
                width: parent.width
                foreground: root.foreground
                fontFamily: root.fontFamily
              }

              Flow {
                width: parent.width
                spacing: Style.space(10)

                Repeater {
                  model: root.pinnedNotesList
                  delegate: Loader {
                    required property var modelData
                    width: Math.max(Style.space(180), Math.floor((parent.width - Style.space(10)) / 2))
                    sourceComponent: noteCardComponent
                    onLoaded: {
                      item.note = modelData
                      item.isArchivedView = false
                    }
                    onModelDataChanged: if (item) item.note = modelData
                  }
                }
              }
            }

            // ---------- OTHER NOTES SECTION ----------
            Column {
              width: parent.width
              spacing: Style.space(8)
              visible: root.otherNotesList.length > 0

              PanelSectionHeader {
                text: "NOTES"
                width: parent.width
                foreground: root.foreground
                fontFamily: root.fontFamily
              }

              Flow {
                width: parent.width
                spacing: Style.space(10)

                Repeater {
                  model: root.otherNotesList
                  delegate: Loader {
                    required property var modelData
                    width: Math.max(Style.space(180), Math.floor((parent.width - Style.space(10)) / 2))
                    sourceComponent: noteCardComponent
                    onLoaded: {
                      item.note = modelData
                      item.isArchivedView = false
                    }
                    onModelDataChanged: if (item) item.note = modelData
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
