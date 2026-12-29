import QtQuick
import Quickshell
import Quickshell.Io

// Password entry that is deliberately NOT a Qt text editor.
//
// TextInput/TextField read the full foreign clipboard text on every clipboard
// change (QQuickTextInput::q_canPasteChanged) without a byte limit or deadline,
// and TextEdit has no echo mode: it exposes the plain secret to the input
// method (surrounding text), the Wayland primary selection and accessibility.
// This item keeps the secret in a private string, never accepts input-method
// events, has no selection or copy path, renders only a bullet mask, and
// routes paste through a bounded, deadlined wl-paste process.
FocusScope {
    id: control

    property string text: ""
    property int maxLength: 256
    property int maxPasteBytes: 4096
    property string placeholderText: ""
    property color maskColor: "#c0caf5"
    property color placeholderTextColor: "#666666"
    property color cursorColor: maskColor
    property alias font: mask.font
    property int leftPadding: 0
    property int rightPadding: 0
    property string pasteNotice: ""

    signal accepted()

    implicitHeight: Math.max(mask.implicitHeight, 20)
    activeFocusOnTab: true

    Accessible.role: Accessible.EditableText
    Accessible.passwordEdit: true
    Accessible.name: placeholderText

    function utf8ByteLength(str) {
        var s = String(str || "");
        var bytes = 0;
        for (var i = 0; i < s.length; i++) {
            var c = s.charCodeAt(i);
            if (c < 0x80) {
                bytes += 1;
            } else if (c < 0x800) {
                bytes += 2;
            } else if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
                var next = s.charCodeAt(i + 1);
                if (next >= 0xdc00 && next <= 0xdfff) {
                    bytes += 4;
                    i++;
                } else {
                    bytes += 3;
                }
            } else {
                bytes += 3;
            }
        }
        return bytes;
    }

    function codePointCount(str) {
        var s = String(str || "");
        var count = 0;
        for (var i = 0; i < s.length; i++) {
            var c = s.charCodeAt(i);
            if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
                var next = s.charCodeAt(i + 1);
                if (next >= 0xdc00 && next <= 0xdfff) i++;
            }
            count++;
        }
        return count;
    }

    function clear() {
        text = "";
        pasteNotice = "";
        pasteProcess.collectedBytes = 0;
        pasteProcess.collectedText = "";
        pasteProcess.overflowed = false;
        if (pasteProcess.running) pasteProcess.running = false;
    }

    function appendClean(raw) {
        // Strip C0, DEL, and C1 control characters
        var clean = String(raw || "").replace(/[\u0000-\u001f\u007f-\u009f]/g, "");
        var room = Math.max(0, maxLength - text.length);
        if (clean.length > room) {
            clean = clean.substring(0, room);
            // Avoid leaving a dangling high surrogate
            if (clean.length > 0) {
                var last = clean.charCodeAt(clean.length - 1);
                if (last >= 0xd800 && last <= 0xdbff) {
                    clean = clean.substring(0, clean.length - 1);
                }
            }
        }
        if (clean.length > 0 && utf8ByteLength(text + clean) <= maxPasteBytes) {
            text = text + clean;
        } else if (clean.length > 0) {
            // Trim to maxPasteBytes UTF-8 limit without splitting code points
            var out = "";
            var used = utf8ByteLength(text);
            for (var i = 0; i < clean.length; i++) {
                var ch = clean.charAt(i);
                var code = clean.charCodeAt(i);
                if (code >= 0xd800 && code <= 0xdbff && i + 1 < clean.length) {
                    var low = clean.charCodeAt(i + 1);
                    if (low >= 0xdc00 && low <= 0xdfff) {
                        ch += clean.charAt(i + 1);
                        i++;
                    }
                }
                var chBytes = utf8ByteLength(ch);
                if (used + chBytes > maxPasteBytes || (text.length + out.length + ch.length) > maxLength) break;
                out += ch;
                used += chBytes;
            }
            if (out.length > 0) text = text + out;
        }
    }

    function startBoundedPaste() {
        if (pasteProcess.running) return;
        control.pasteNotice = "";
        pasteProcess.collectedBytes = 0;
        pasteProcess.collectedText = "";
        pasteProcess.overflowed = false;
        pasteProcess.command = ["timeout", "--signal=KILL", "1", "wl-paste", "--no-newline", "--type", "text/plain;charset=utf-8"];
        pasteProcess.running = true;
    }

    Component.onDestruction: control.clear()

    Process {
        id: pasteProcess
        property int collectedBytes: 0
        property string collectedText: ""
        property bool overflowed: false

        onRunningChanged: {
            if (!running) {
                collectedText = "";
                collectedBytes = 0;
            }
        }

        stdout: SplitParser {
            splitMarker: ""
            onRead: (chunk) => {
                if (pasteProcess.overflowed) {
                    pasteProcess.collectedText = "";
                    pasteProcess.running = false;
                    return;
                }
                pasteProcess.collectedBytes += control.utf8ByteLength(chunk);
                if (pasteProcess.collectedBytes > control.maxPasteBytes) {
                    pasteProcess.overflowed = true;
                    pasteProcess.collectedText = "";
                    pasteProcess.running = false;
                    return;
                }
                pasteProcess.collectedText += chunk;
            }
        }

        onExited: (exitCode) => {
            var pasted = collectedText;
            var wasOverflowed = overflowed;
            collectedText = "";
            collectedBytes = 0;
            overflowed = false;
            if (wasOverflowed || exitCode === 124 || exitCode === 137) {
                control.pasteNotice = "Clipboard content exceeded byte limit or timed out.";
                return;
            }
            if (exitCode !== 0 || pasted.length === 0) return;
            control.appendClean(pasted);
        }
    }

    // Key handling without input-method participation (Item does not set
    // ItemAcceptsInputMethod), so the secret is never sent to an IME.
    Item {
        id: keySink
        anchors.fill: parent
        focus: true

        Keys.onPressed: (event) => {
            event.accepted = true;
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                control.accepted();
                return;
            }
            if (event.matches(StandardKey.Paste) ||
                (event.modifiers & Qt.ControlModifier && (event.key === Qt.Key_V || event.key === Qt.Key_Insert)) ||
                (event.modifiers & Qt.ShiftModifier && event.key === Qt.Key_Insert)) {
                control.startBoundedPaste();
                return;
            }
            if (event.key === Qt.Key_Backspace) {
                if (event.modifiers & Qt.ControlModifier) {
                    control.text = "";
                } else if (control.text.length > 0) {
                    var n = control.text.length;
                    if (n >= 2) {
                        var low = control.text.charCodeAt(n - 1);
                        var high = control.text.charCodeAt(n - 2);
                        if (low >= 0xdc00 && low <= 0xdfff && high >= 0xd800 && high <= 0xdbff) {
                            control.text = control.text.slice(0, -2);
                            return;
                        }
                    }
                    control.text = control.text.slice(0, -1);
                }
                return;
            }
            if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab || event.key === Qt.Key_Escape) {
                event.accepted = false;
                return;
            }
            // Printable characters, including Shift-modified ones; Ctrl/Alt/Meta
            // shortcuts (copy, cut, select-all, ...) are swallowed without effect.
            if (event.text.length > 0 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
                control.appendClean(event.text);
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        cursorShape: Qt.IBeamCursor
        onPressed: (mouse) => {
            mouse.accepted = true;
            keySink.forceActiveFocus();
        }
    }

    Text {
        id: mask
        anchors.fill: parent
        anchors.leftMargin: control.leftPadding
        anchors.rightMargin: control.rightPadding
        verticalAlignment: Text.AlignVCenter
        textFormat: Text.PlainText
        clip: true
        color: control.text.length > 0 ? control.maskColor : control.placeholderTextColor
        text: control.text.length > 0 ? "\u2022".repeat(control.codePointCount(control.text)) : (keySink.activeFocus ? "" : control.placeholderText)
        elide: control.text.length > 0 ? Text.ElideNone : Text.ElideRight
    }

    Rectangle {
        visible: keySink.activeFocus
        width: 1
        height: Math.max(12, mask.font.pixelSize > 0 ? mask.font.pixelSize + 2 : 14)
        anchors.verticalCenter: parent.verticalCenter
        x: control.leftPadding + Math.min(mask.contentWidth, Math.max(0, control.width - control.leftPadding - control.rightPadding - 1)) * (control.text.length > 0 ? 1 : 0)
        color: control.cursorColor
    }
}
