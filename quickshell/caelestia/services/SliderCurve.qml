pragma Singleton

import Quickshell

Singleton {
    readonly property real exponent: 2

    function position(level: real, max: real): real {
        return max * Math.pow(Math.max(0, level) / max, 1 / exponent);
    }

    function percent(level: real): string {
        const scaled = level * 100;
        return scaled >= 0.05 && scaled < 0.95 ? scaled.toFixed(1) : Math.round(scaled).toString();
    }

    function level(position: real, max: real): real {
        return max * Math.pow(Math.max(0, position) / max, exponent);
    }
}
