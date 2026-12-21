pragma Singleton

import QtQuick
import Quickshell
import qs.config

// Every design value of the shell. Config-derived values update live.
Singleton {
    id: root

    readonly property var _accentPresets: ({
        blue: "#8AB4FF",
        violet: "#B69CFF",
        cyan: "#6FE3E1",
        mint: "#7EE0A8",
        amber: "#FFC46B",
        rose: "#FF8FA3"
    })

    // Settings as JSON text, empty until Config is ready. A string property
    // signals only on a real change, so an unrelated config edit neither
    // recomputes nor warns again.
    readonly property string _accentSetting: Config.ready ? JSON.stringify(Config.get("look.accent", "blue")) : ""
    readonly property string _fontUiSetting: Config.ready ? JSON.stringify(Config.get("look.fontUi", "Inter")) : ""
    readonly property string _fontMonoSetting: Config.ready ? JSON.stringify(Config.get("look.fontMono", "JetBrainsMono Nerd Font")) : ""

    // Last setting already checked for a warning.
    property string _accentChecked: ""
    property string _fontUiChecked: ""
    property string _fontMonoChecked: ""

    readonly property string _accentHex: _parseAccent(_accentSetting) || _accentPresets.blue

    readonly property var _fontUiPick: _pickFont(_fontUiSetting, "Inter", ["Inter", "Noto Sans", "DejaVu Sans"])
    readonly property var _fontMonoPick: _pickFont(_fontMonoSetting, "JetBrainsMono Nerd Font", ["JetBrainsMono Nerd Font", "JetBrains Mono", "DejaVu Sans Mono"])

    readonly property string fontUi: _fontUiPick.family
    readonly property string fontMono: _fontMonoPick.family

    readonly property bool motionOn: Config.get("look.reducedMotion", false) !== true

    // "#RRGGBB" for a preset name or a hex value, "" when invalid.
    function _parseAccent(setting: string): string {
        if (setting === "")
            return "";
        const v = JSON.parse(setting);
        if (typeof v !== "string")
            return "";
        if (Object.prototype.hasOwnProperty.call(root._accentPresets, v))
            return root._accentPresets[v];
        return /^#[0-9a-fA-F]{6}$/.test(v) ? v : "";
    }

    function _pickFont(setting: string, preset: string, fallbacks: var): var {
        const wanted = setting === "" ? preset : JSON.parse(setting);
        const families = Qt.fontFamilies();
        if (typeof wanted === "string" && families.indexOf(wanted) !== -1)
            return { family: wanted, missing: false };
        const found = fallbacks.find(f => families.indexOf(f) !== -1);
        return { family: found || fallbacks[fallbacks.length - 1], missing: true };
    }

    function _checkAccent(): void {
        const setting = root._accentSetting;
        if (setting === "" || setting === root._accentChecked)
            return;
        root._accentChecked = setting;
        if (root._parseAccent(setting) === "")
            console.warn("Tokens: invalid look.accent, using blue:", setting);
    }

    function _checkFontUi(): void {
        const setting = root._fontUiSetting;
        if (setting === "" || setting === root._fontUiChecked)
            return;
        root._fontUiChecked = setting;
        if (root._fontUiPick.missing)
            console.warn("Tokens: look.fontUi not found:", setting, "using", root._fontUiPick.family);
    }

    function _checkFontMono(): void {
        const setting = root._fontMonoSetting;
        if (setting === "" || setting === root._fontMonoChecked)
            return;
        root._fontMonoChecked = setting;
        if (root._fontMonoPick.missing)
            console.warn("Tokens: look.fontMono not found:", setting, "using", root._fontMonoPick.family);
    }

    on_AccentSettingChanged: _checkAccent()
    on_FontUiPickChanged: _checkFontUi()
    on_FontMonoPickChanged: _checkFontMono()

    Component.onCompleted: {
        _checkAccent();
        _checkFontUi();
        _checkFontMono();
    }

    // Next to "accent" QML would read "onAccent: ..." as its signal handler,
    // so the token is declared in a base type that has no "accent".
    component OnAccentColor: QtObject {
        readonly property color onAccent: "#0B0D12"
    }

    component ColorTokens: OnAccentColor {
        required property color accent

        readonly property color bg: "#0B0D12"
        readonly property color surface: "#12141C"
        readonly property color surfaceSolid: "#161922"
        readonly property color surfaceRaised: "#1D212C"
        readonly property color surfaceSunken: "#0E1016"
        readonly property color stroke: Qt.rgba(1, 1, 1, 0.08)
        readonly property color edgeHighlightTop: Qt.rgba(1, 1, 1, 0.16)
        readonly property color edgeHighlightBottom: Qt.rgba(1, 1, 1, 0.03)
        readonly property color divider: Qt.rgba(1, 1, 1, 0.07)
        readonly property color text: "#EEF1F7"
        readonly property color textDim: "#A7AEBE"
        readonly property color textFaint: "#6C7385"
        readonly property color hover: Qt.rgba(1, 1, 1, 0.06)
        readonly property color press: Qt.rgba(1, 1, 1, 0.10)
        readonly property color accentSoft: Qt.rgba(accent.r, accent.g, accent.b, 0.18)
        readonly property color accentGlow: Qt.rgba(accent.r, accent.g, accent.b, 0.35)
        readonly property color success: "#6EE7A0"
        readonly property color warning: "#FFC46B"
        readonly property color danger: "#FF6B7A"
        readonly property color shadow: Qt.rgba(0, 0, 0, 0.45)
    }

    component ScrimTokens: QtObject {
        readonly property color light: Qt.rgba(11 / 255, 13 / 255, 18 / 255, 0.35)
        readonly property color medium: Qt.rgba(11 / 255, 13 / 255, 18 / 255, 0.45)
        readonly property color heavy: Qt.rgba(11 / 255, 13 / 255, 18 / 255, 0.55)
    }

    component CardTokens: QtObject {
        readonly property real orbitAlpha: 0.85
    }

    component PacTokens: QtObject {
        required property color pellet

        readonly property color body: "#FFD54A"
        readonly property color ghostCyan: "#5EE6F2"
        readonly property color ghostPink: "#FF9BD2"
        readonly property color ghostOrange: "#FFB45E"
        readonly property color ghostRed: "#FF5E6C"
        readonly property color scared: "#4F6BFF"
        readonly property color scaredFlash: "#F2F4FF"
        readonly property color eyeWhite: "#F5F7FF"
        readonly property color eyePupil: "#1F2A6B"
    }

    component EarthTokens: QtObject {
        readonly property color cityLights: "#FFC98A"
        readonly property color atmosphere: "#7FB2FF"
        readonly property color sun: "#FFE7B0"
    }

    component RadiusTokens: QtObject {
        readonly property int xs: 6
        readonly property int sm: 10
        readonly property int md: 14
        readonly property int lg: 20
        readonly property int xl: 28
        // Qt clamps a Rectangle radius to half the short side.
        readonly property int pill: 999
    }

    component StrokeTokens: QtObject {
        readonly property int hairline: 1
        readonly property int focus: 2
    }

    component SpaceTokens: QtObject {
        readonly property int s1: 4
        readonly property int s2: 8
        readonly property int s3: 12
        readonly property int s4: 16
        readonly property int s5: 24
        readonly property int s6: 32
        readonly property int s7: 48
    }

    component BarTokens: QtObject {
        readonly property int height: 36
        readonly property int marginTop: 8
        readonly property int marginSide: 12
        readonly property int exclusive: 48
        readonly property int itemSize: 28
    }

    component IconTokens: QtObject {
        readonly property int sm: 16
        readonly property int md: 18
        readonly property int lg: 22
        readonly property int xl: 32
    }

    component PopupTokens: QtObject {
        readonly property int gap: 8
        readonly property int padding: 16
    }

    component HitTokens: QtObject {
        readonly property int min: 28
    }

    component OpacityTokens: QtObject {
        readonly property real disabled: 0.4
    }

    component FontStyle: QtObject {
        required property int size
        required property int weight
        property real letterSpacing: 0
    }

    component FontTokens: QtObject {
        readonly property FontStyle caption: FontStyle { size: 11; weight: Font.Medium }
        readonly property FontStyle small: FontStyle { size: 12; weight: Font.Normal }
        readonly property FontStyle body: FontStyle { size: 13; weight: Font.Normal }
        readonly property FontStyle label: FontStyle { size: 14; weight: Font.Medium; letterSpacing: 0.2 }
        readonly property FontStyle title: FontStyle { size: 16; weight: Font.DemiBold }
        readonly property FontStyle heading: FontStyle { size: 20; weight: Font.DemiBold }
        readonly property FontStyle display: FontStyle { size: 28; weight: Font.Light }
    }

    component DurTokens: QtObject {
        required property real factor

        readonly property int fast: Math.round(120 * factor)
        readonly property int normal: Math.round(200 * factor)
        readonly property int slow: Math.round(280 * factor)
        readonly property int emphasis: Math.round(350 * factor)
    }

    // Easing.bezierCurve format: two control points, then the end point.
    component EaseTokens: QtObject {
        readonly property var standard: [0.2, 0.0, 0.0, 1.0, 1, 1]
        readonly property var decel: [0.05, 0.7, 0.1, 1.0, 1, 1]
        readonly property var accel: [0.3, 0.0, 0.8, 0.15, 1, 1]
        readonly property var spring: [0.34, 1.56, 0.64, 1.0, 1, 1]
        readonly property var spin: [0.65, 0.0, 0.35, 1.0, 1, 1]
    }

    component GlassTokens: QtObject {
        required property var setting

        readonly property real level: typeof setting === "number" && !isNaN(setting) ? Math.max(0, Math.min(1, setting)) : 0.6
        readonly property real tintAlpha: 0.94 - 0.36 * level
        readonly property bool blurEnabled: level > 0
    }

    readonly property ColorTokens color: ColorTokens { accent: root._accentHex }
    readonly property ScrimTokens scrim: ScrimTokens {}
    readonly property CardTokens card: CardTokens {}
    readonly property PacTokens pac: PacTokens { pellet: root.color.textDim }
    readonly property EarthTokens earth: EarthTokens {}
    readonly property RadiusTokens radius: RadiusTokens {}
    readonly property StrokeTokens stroke: StrokeTokens {}
    readonly property SpaceTokens space: SpaceTokens {}
    readonly property BarTokens bar: BarTokens {}
    readonly property IconTokens icon: IconTokens {}
    readonly property PopupTokens popup: PopupTokens {}
    readonly property HitTokens hit: HitTokens {}
    readonly property OpacityTokens opacity: OpacityTokens {}
    readonly property FontTokens font: FontTokens {}
    readonly property DurTokens dur: DurTokens { factor: root.motionOn ? 1 : 0.5 }
    readonly property EaseTokens ease: EaseTokens {}
    readonly property GlassTokens glass: GlassTokens { setting: Config.get("look.glass", 0.6) }
}
