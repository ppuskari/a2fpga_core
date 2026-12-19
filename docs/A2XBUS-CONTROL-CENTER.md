# A2XBus Control Center — host-only test candidate

Based on A7R6-CATALOG. No new FPGA, MCU, Apple disk or wire protocol changes.
Existing standalone CLI commands still work. Stop your old manually launched gateway
and publish listener before starting the console; it will not kill or adopt external
processes. No service starts automatically unless you pass --start or press a key.

## Debian SSH console

Python 3 standard library curses; ffmpeg remains required for radio. Use a terminal
at least 80x24 (wider recommended). From tools/a2xbus:

    python3 -u a2xbus_host_console.py --show-commands
    python3 -u a2xbus_host_console.py --start

Defaults: bind 192.168.7.74, card 192.168.7.72, Windows 192.168.5.235 and 192.168.7.61 (dual-homed). Port 48722
radio PCM; TCP/UDP 48723 control/discovery; 48724 capture; 48725 publication.
Default allowlist is card, both Windows interfaces, Debian itself; routes from Windows or Debian
to card; publish from card and subscribe from Windows to card. Explicit permissions
only; trusted LAN, no WAN exposure. No network or firewall changes made.
Capture, metadata and timing on; two radio streams; gain .8. Live directories are
OFF by default: enable only if you have actual decoder/directory egress isolation
from internal/private networks, then set isolated_egress=true and live_directory
to ["radio-browser","internet-radio"] before starting. This reproduces the existing
mandatory gateway safety check, not a new network isolation mechanism.

Up/Down/Tab selects radio/capture or publisher. Enter starts/stops selected service,
A starts both, X stops both, PageUp/PageDown scroll the selected bounded log.
C/M/T toggle capture/metadata/timing while stopped. E edits one setting by name
(strings unquoted, lists/bools/numbers JSON; use config file for long values).
S saves to ~/.config/a2xbus/host.json; --config overrides it. Q ends both managed
services and restores terminal. Ctrl+C also cleans up. Service logs are in-memory,
250 lines per service, no persistent recording. A service LISTENING message is the
original startup log, not proof that a given client can connect.

B searches first catalog page (up to 8 records with IDs printed in log).
R prompts for sink IP and station ID; 0 queues stop. I requests sink title/capture
status. These use existing authorized route RPC; queue acceptance is not playback
confirmation. Card telnet v/w/V still controls source selection/publication; there is
no new remote hardware control protocol in this build. For detailed independent
protocol diagnostics, retain CLI resource and publish scripts.

## Windows

    py -3 -m pip install sounddevice numpy soxr pyaudiowpatch
    py -3 a2radio_desktop.py --host 192.168.7.74

Existing Radio / Publisher tab retains discovery, search, sort, favorites/history,
local or remote radio playback, Windows audio capture, gain and queue servo. The new
Receivers tab lists authorized active publications, lets you specify gateway/port and
source, scans and chooses stereo output (including your USB analog output), listens
with bounded reconnect delays and reports received/played blocks, output underflows
and reconnect counts. A2FPGA source remains v=core/DOC, w=MOD, V=stop from card
telnet. One source per IP; no audio format or sample-rate change. Receiver and
radio/capture are mutually exclusive in this first GUI to avoid feedback and output
conflicts; the gateway can still manage independent clients.

The native Apple IIgs Ensoniq receiver is a separate program. Its existing source,
protocol and executable name were not available. Browse to the original .py or .exe,
enter its original arguments as a JSON string array (example ["--port","1234"] is
only a syntax example, not a real port assignment), and Start GS receiver. A
Python script uses the current Python interpreter, is launched without a shell,
and console output is displayed if the child writes it. It must work noninteractively;
GUI receivers may show their own window. This is process integration, not a native
protocol rewrite. Stop terminates that child, not arbitrary unrelated programs.
Save receiver settings stores these local fields separately from existing radio
profiles in the A2RADIO config directory. Settings are not synced to the gateway.

CI checks existing radio/capture/publish protocol tests, host command validation,
supervisor lifecycle, mocked receiver PCM and reconnect behavior, native command
construction and desktop startup/close. Real audio devices, live native GS receiver,
SSH terminal rendering and physical card coexistence need lab validation.

## Routed discovery / persistent live directories (R2)

Discover checks the configured gateway over TCP as well as local UDP broadcast.
If Windows uses its second NIC, explicitly authorize it in any previously saved config:

    python3 -u a2xbus_host_console.py --add-controller 192.168.7.61 --start

After verifying that directory/decoder network egress is isolated from private/internal networks, enable and permanently save both providers:

    python3 -u a2xbus_host_console.py --add-controller 192.168.7.61 --enable-live-directories --confirm-isolated-egress --start

This confirmation is not a firewall command. Do not use it without actual isolation.
The next ordinary --start retains both directories and controller addresses.
