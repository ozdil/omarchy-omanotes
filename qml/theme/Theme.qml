pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root

    readonly property string homeDir: Quickshell.env("HOME") || ""
    readonly property string omarchyStateDir: (Quickshell.env("XDG_STATE_HOME") || (homeDir + "/.local/state")) + "/omarchy/current"

    property string themeName: "monotone"
    property bool isDarkTheme: true

    // Dynamic Color Palette
    property color bgDark: "#0a0a0a"
    property color bgBase: "#111111"
    property color bgSurface: "#1a1a1a"
    property color bgCard: "#222222"
    property color bgCardHover: "#2c2c2c"
    property color border: "#333333"
    property color borderLight: "#444444"

    property color textMain: "#e5e5e5"
    property color textMuted: "#888888"
    property color textDim: "#555555"

    property color accent: "#b8b8b8"
    property color accentHover: "#cccccc"
    property color accentSuccess: "#a6da95"
    property color accentWarning: "#eed49f"
    property color accentDanger: "#ed8796"

    readonly property int radiusSm: 4
    readonly property int radiusMd: 8
    readonly property int radiusLg: 12

    readonly property string fontFamily: "JetBrainsMono Nerd Font"
    readonly property string monoFont: "JetBrainsMono Nerd Font"
    readonly property string iconFont: "JetBrainsMono Nerd Font"

    // Themeable Monochrome Icons (Unicode Font Glyph Standard - Zero Emoji Policy)
    readonly property string iconNote: "\uf249"
    readonly property string iconList: "\uf03a"
    readonly property string iconPin: "\uf08d"
    readonly property string iconArchive: "\uf187"
    readonly property string iconLock: "\uf023"
    readonly property string iconUnlock: "\uf09c"
    readonly property string iconCloud: "\uf0c2"
    readonly property string iconPlus: "\uf067"
    readonly property string iconTrash: "\uf1f8"
    readonly property string iconCopy: "\uf0c5"
    readonly property string iconSearch: "\uf002"
    readonly property string iconRefresh: "\uf021"
    readonly property string iconCheck: "\uf00c"
    readonly property string iconSquare: "\uf0c8"
    readonly property string iconCheckSquare: "\uf14a"
    readonly property string iconTag: "\uf02b"

    property string lastLoadedRaw: ""

    function parseColor(val, fallback) {
        if (val !== undefined && val !== null) {
            var s = String(val).trim()
            if (s.length > 0) {
                try {
                    return Qt.color(s)
                } catch (e) {}
            }
        }
        return Qt.color(fallback)
    }

    function loadColors(raw) {
        if (!raw || raw.trim().length === 0 || raw === lastLoadedRaw) return
        lastLoadedRaw = raw

        var dict = {}
        var lines = String(raw).split("\n")
        for (var i = 0; i < lines.length; i++) {
            var line = lines[i].trim()
            if (!line || line.charAt(0) === '#') continue
            var match = line.match(/^([A-Za-z0-9_-]+)\s*=\s*(?:"([^"\r\n]*)"|'([^'\r\n]*)'|([^\s#\r\n]+))(?:\s+#.*)?$/)
            if (match) {
                var val = match[2] !== undefined ? match[2] : (match[3] !== undefined ? match[3] : match[4])
                dict[match[1].toLowerCase()] = String(val || "").trim()
            }
        }

        var modeRaw = String(dict["mode"] || "").trim().toLowerCase()
        var baseFallback = (modeRaw === "light") ? "#f5f5f5" : "#111111"
        var baseStr = dict["background"] || dict["bg"] || baseFallback
        var baseColor = parseColor(baseStr, baseFallback)

        if (modeRaw === "light" || modeRaw === "dark") {
            root.isDarkTheme = (modeRaw !== "light")
        } else {
            var lum = 0.2126 * baseColor.r + 0.7152 * baseColor.g + 0.0722 * baseColor.b
            root.isDarkTheme = (lum < 0.5)
        }

        var fgFallback = root.isDarkTheme ? "#e5e5e5" : "#1a1a1a"
        var fgColor = parseColor(dict["foreground"] || dict["fg"], fgFallback)
        var accColor = parseColor(dict["accent"] || dict["color4"] || dict["color6"], "#b8b8b8")
        var hasSel = !!(dict["selection"] || dict["selection_background"])
        var selColor = hasSel ? parseColor(dict["selection"] || dict["selection_background"], root.isDarkTheme ? "#222222" : "#e6e6e6") : baseColor
        var hasMut = !!(dict["muted"] || dict["color8"])
        var mutColor = hasMut ? parseColor(dict["muted"] || dict["color8"], root.isDarkTheme ? "#888888" : "#666666") : Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.55)

        root.bgBase = baseColor

        if (root.isDarkTheme) {
            root.bgDark = dict["dark_background"] ? parseColor(dict["dark_background"], "#0a0a0a") : Qt.darker(baseColor, 1.25)
            root.bgSurface = dict["lighter_background"] ? parseColor(dict["lighter_background"], "#1a1a1a") : (hasSel ? selColor : Qt.lighter(baseColor, 1.3))
            root.bgCard = (hasSel && selColor !== baseColor) ? selColor : Qt.lighter(baseColor, 1.5)
            root.bgCardHover = Qt.lighter(root.bgCard, 1.15)
            root.border = hasMut ? mutColor : Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.2)
            root.borderLight = Qt.rgba(accColor.r, accColor.g, accColor.b, 0.35)
            root.textMain = dict["bright_foreground"] ? parseColor(dict["bright_foreground"], fgFallback) : fgColor
            root.textMuted = dict["light_foreground"] ? parseColor(dict["light_foreground"], fgFallback) : (hasMut ? mutColor : Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.65))
            root.textDim = dict["dark_foreground"] ? parseColor(dict["dark_foreground"], fgFallback) : (dict["color8"] ? parseColor(dict["color8"], fgFallback) : Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.4))
        } else {
            root.bgDark = Qt.darker(baseColor, 1.08)
            root.bgSurface = Qt.lighter(baseColor, 1.02)
            root.bgCard = Qt.darker(baseColor, 1.04)
            root.bgCardHover = Qt.darker(root.bgCard, 1.06)
            root.border = hasMut ? mutColor : Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.2)
            root.borderLight = Qt.rgba(accColor.r, accColor.g, accColor.b, 0.35)
            root.textMain = dict["bright_foreground"] ? parseColor(dict["bright_foreground"], fgFallback) : fgColor
            root.textMuted = dict["light_foreground"] ? parseColor(dict["light_foreground"], fgFallback) : (hasMut ? mutColor : Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.65))
            root.textDim = Qt.rgba(fgColor.r, fgColor.g, fgColor.b, 0.4)
        }

        root.accent = accColor
        root.accentHover = Qt.lighter(accColor, 1.15)
        root.accentSuccess = parseColor(dict["bright_green"] || dict["green"], "#a6da95")
        root.accentWarning = parseColor(dict["yellow"] || dict["bright_yellow"], "#eed49f")
        root.accentDanger = parseColor(dict["red"] || dict["bright_red"], "#ed8796")
    }

    property FileView colorsFile: FileView {
        id: colorsFile
        path: root.omarchyStateDir + "/theme/colors.toml"
        watchChanges: true
        printErrors: false
        onLoaded: root.loadColors(text())
        onFileChanged: reload()
    }

    property FileView themeNameFile: FileView {
        id: themeNameFile
        path: root.omarchyStateDir + "/theme.name"
        watchChanges: true
        printErrors: false
        onLoaded: {
            var n = text().trim()
            if (n.length > 0 && n !== root.themeName) {
                root.themeName = n
                root.lastLoadedRaw = ""
                colorsFile.reload()
            }
        }
        onFileChanged: {
            reload()
            root.lastLoadedRaw = ""
            colorsFile.reload()
        }
    }
}
