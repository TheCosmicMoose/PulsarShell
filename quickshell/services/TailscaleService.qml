pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Tailscale state for the network flyout and the bar's network icon, from
// `tailscale status --json` (readable without root). Polled every 10 seconds,
// and right after the flyout opens or the switch is used.
//
// Turning it on or off runs `tailscale up` / `tailscale down`, which works
// without sudo once your user is Tailscale's "operator". When that isn't set
// up yet (not signed in, daemon not running, or no operator), the switch opens
// kitty to do it once: start tailscaled, `sudo tailscale set --operator=$USER`,
// then `tailscale up`, which prints the sign-in link on first use.
Singleton {
    id: root

    // ---- State ----
    property bool installed: true
    property bool daemonRunning: false
    property string backendState: ""    // Running, Stopped, NeedsLogin, NoState, Starting
    property string tailnet: ""         // CurrentTailnet.Name
    property string ip: ""              // this machine's Tailscale IPv4
    property bool checked: false        // has status been read at least once

    readonly property bool connected: backendState === "Running"
    readonly property bool signedIn: daemonRunning && backendState !== "NeedsLogin" && backendState !== "NoState" && backendState !== ""

    property bool busy: false           // tailscale up/down running
    property string error: ""

    // "Disconnected", the tailnet name, ... for the flyout.
    readonly property string statusText: {
        if (!installed) return "Not installed"
        if (busy) return connected ? "Disconnecting..." : "Connecting..."
        if (!checked) return ""
        if (!daemonRunning) return "Service not running"
        if (backendState === "NeedsLogin" || backendState === "NoState") return "Not signed in"
        if (connected) return tailnet || "Connected"
        if (backendState === "Starting") return "Connecting..."
        return "Disconnected"
    }

    // ---- Reading status ----
    function refresh() { if (!statusProc.running) statusProc.running = true }

    Process {
        id: statusProc
        command: ["sh", "-c",
            'command -v tailscale >/dev/null 2>&1 || { echo \'{"_missing":true}\'; exit 0; }; ' +
            'tailscale status --json 2>/dev/null || echo \'{"_noDaemon":true}\'']
        stdout: StdioCollector {
            onStreamFinished: root.parse(text)
        }
    }

    function parse(text) {
        let d
        try { d = JSON.parse(text) } catch (e) { return }
        checked = true
        installed = !d._missing
        daemonRunning = installed && !d._noDaemon
        backendState = daemonRunning ? (d.BackendState ?? "") : ""
        tailnet = d.CurrentTailnet?.Name ?? ""
        const ips = d.Self?.TailscaleIPs ?? []
        ip = ips.find(a => a.indexOf(":") < 0) ?? ""
    }

    Timer {
        interval: 10 * 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refresh()
    }

    // ---- Switching ----
    // Turn on when off, off when on. Opens the setup terminal when needed.
    function toggle() {
        if (!installed || busy) return
        error = ""
        if (connected) {
            run(["tailscale", "down"], "down")
        } else if (!signedIn) {
            setup("up")
        } else {
            run(["tailscale", "up", "--timeout=30s"], "up")
        }
    }

    function run(cmd, action) {
        actionProc.action = action
        actionProc.command = cmd
        busy = true
        actionProc.running = true
    }

    Process {
        id: actionProc
        property string action: ""
        stderr: StdioCollector { id: actionErr }
        onExited: code => {
            root.busy = false
            if (code !== 0) {
                const msg = actionErr.text
                if (/access denied|permission denied|operator/i.test(msg)) {
                    root.setup(action)      // needs the operator set once
                } else {
                    root.error = msg.trim().split("\n")[0] || ("tailscale " + action + " failed")
                }
            }
            root.refresh()
        }
    }

    // One-time setup in kitty, then `tailscale up` (or `down`) as your user.
    function setup(action) {
        setupProc.command = ["kitty", "--title", "Tailscale setup", "sh", "-c", setupScript, "sh", action]
        setupProc.running = true
    }

    readonly property string setupScript: `
action=$1
echo "Tailscale setup: this lets the shell switch Tailscale on and off without sudo."
echo
if ! systemctl is-active --quiet tailscaled; then
    echo "Starting the Tailscale service (sudo systemctl enable --now tailscaled)"
    sudo systemctl enable --now tailscaled || { read -r -p "Failed. Press Enter to close. " _; exit 1; }
    for i in 1 2 3 4 5 6 7 8 9 10; do [ -S /run/tailscale/tailscaled.sock ] && break; sleep 0.5; done
fi
echo "Letting $USER control Tailscale (sudo tailscale set --operator=$USER)"
sudo tailscale set --operator="$USER" || { read -r -p "Failed. Press Enter to close. " _; exit 1; }
echo
if [ "$action" = down ]; then
    tailscale down && echo "Tailscale is off."
else
    echo "Connecting (tailscale up). On first use, open the link below to sign in."
    tailscale up && echo && echo "Connected to Tailscale."
fi
echo
read -r -p "Press Enter to close. " _
`

    Process {
        id: setupProc
        onExited: root.refresh()
    }

    // Poll quickly while a connection is coming up, so the switch catches up.
    Timer {
        interval: 1500
        repeat: true
        running: root.busy || setupProc.running || root.backendState === "Starting"
        onTriggered: root.refresh()
    }
}
