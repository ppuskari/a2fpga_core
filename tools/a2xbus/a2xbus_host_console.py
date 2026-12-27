#!/usr/bin/env python3
"""A2XBus host console. Supervise the existing services; no changes to AXB1."""
import argparse
import collections
import ipaddress
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import threading
import time

HERE = Path(__file__).resolve().parent
DEFAULTS = dict(bind="192.168.7.74", allow=["192.168.7.72", "192.168.5.235", "192.168.7.61", "192.168.7.74"],
                route=["192.168.5.235:192.168.7.72", "192.168.7.61:192.168.7.72", "192.168.7.74:192.168.7.72"],
                publish=["192.168.7.72"], subscribe=["192.168.5.235:192.168.7.72", "192.168.7.61:192.168.7.72"],
                catalog="radio_catalog.json", default=1, gain=0.8, max_streams=2,
                port=48722, control_port=48723, capture_port=48724, publish_port=48725,
                name="A2XBUS-01", capture=True, metadata=True, timing=True,
                discovery_bind="0.0.0.0", live_directory=[], isolated_egress=False)


def validate(c):
    ip = lambda s: str(ipaddress.IPv4Address(s))
    ip(c["bind"]); ip(c["discovery_bind"])
    if c["bind"] == "0.0.0.0":
        raise ValueError("Use a specific trusted LAN bind address")
    for k in ("allow", "route", "publish", "subscribe", "live_directory"):
        if not isinstance(c[k], list) or not all(isinstance(x, str) for x in c[k]):
            raise ValueError(k + " must be a list of strings")
    allow = set(map(ip, c["allow"]))
    publishers = set(map(ip, c["publish"]))
    if not allow or not publishers:
        raise ValueError("Explicit allowed peers and publishers are required")
    for pair in c["route"]:
        controller, sink = map(ip, pair.split(":"))
        if controller not in allow or sink not in allow:
            raise ValueError("Route endpoints must be in allow")
    for pair in c["subscribe"]:
        listener, publisher = map(ip, pair.split(":"))
        if publisher not in publishers:
            raise ValueError("Subscriber source must be in publish")
    for k in ("capture", "metadata", "timing", "isolated_egress"):
        if type(c[k]) is not bool:
            raise ValueError(k + " must be true or false")
    if set(c["live_directory"]) - {"radio-browser", "internet-radio"}:
        raise ValueError("Unknown live directory")
    if c["live_directory"] and not c["isolated_egress"]:
        raise ValueError("Live directories require verified network egress isolation")
    ports = [c[k] for k in ("port", "control_port", "capture_port", "publish_port")]
    if len(set(ports)) != len(ports) or any(type(p) is not int or not 1 <= p <= 65535 for p in ports):
        raise ValueError("Four distinct valid ports required")
    if set(ports).intersection({48721, 48726, 48727}):
        raise ValueError("Ports 48721, 48726 and 48727 are reserved for echo, AudioFX and M11 replay")
    if type(c["gain"]) not in (int,float) or type(c["max_streams"]) is not int or not 0 <= c["gain"] <= 1 or not 1 <= c["max_streams"] <= 8:
        raise ValueError("Invalid gain or max_streams")
    if type(c["default"]) is not int or c["default"] <= 0:
        raise ValueError("Default must be a positive station ID")
    if not isinstance(c["name"],str) or not isinstance(c["catalog"],str) or not c["name"].strip() or not c["catalog"].strip():
        raise ValueError("Name and catalog required")
    return c


def commands(c):
    validate(c)
    radio = [sys.executable, "-u", str(HERE/"a2xbus_radio_gateway.py")]
    for k in ("bind", "catalog", "default", "gain", "max_streams", "port",
              "control_port", "capture_port", "name", "discovery_bind"):
        radio += ["--"+k.replace("_","-"), str(c[k])]
    for k in ("allow", "route", "live_directory"):
        for value in c[k]:
            radio += ["--"+k.replace("_","-"), value]
    for k in ("capture", "metadata", "timing", "isolated_egress"):
        if c[k]:
            radio += ["--"+k.replace("_","-")]
    publish = [sys.executable, "-u", str(HERE/"a2xbus_publish.py"), "serve",
               "--bind", c["bind"], "--port", str(c["publish_port"])]
    for k in ("publish", "subscribe"):
        for value in c[k]:
            publish += ["--"+k, value]
    return {"Radio/Capture":radio, "Publisher":publish}


def load_config(path):
    c = {k:(list(v) if isinstance(v,list) else v) for k,v in DEFAULTS.items()}
    if path.exists():
        changes = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(changes, dict) or set(changes) - set(DEFAULTS):
            raise ValueError("Invalid or unknown host settings")
        c.update(changes)
    return validate(c)


def add_controller(c, address):
    """Enroll an explicitly named LAN controller for configured card sources."""
    address=str(ipaddress.IPv4Address(address))
    if address not in c["allow"]:c["allow"].append(address)
    for publisher in c["publish"]:
        pair=address+":"+publisher
        if pair not in c["subscribe"]:c["subscribe"].append(pair)
        if publisher in c["allow"] and pair not in c["route"]:c["route"].append(pair)
    return validate(c)


def enable_live_directories(c, confirm=False):
    """Persistent operator confirmation, not a network isolation mechanism."""
    if not (c["isolated_egress"] or confirm):
        raise ValueError("Verify network egress isolation before --confirm-isolated-egress")
    c["isolated_egress"]=True
    c["live_directory"]=["radio-browser","internet-radio"]
    return validate(c)


def save_config(path, c):
    validate(c)
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(c, indent=2)+"\n", encoding="utf-8")
    temp.replace(path)


class Service:
    def __init__(self, name):
        self.name = name
        self.lock = threading.Lock()
        self.log = collections.deque(maxlen=250)
        self.latest = {}
        self.proc = None
        self.reader = None
        self.ready = False
        self.stopping = None

    def record(self, line):
        line = "".join(ch if ch.isprintable() else " " for ch in line.strip())[:1200]
        with self.lock:
            self.log.append(time.strftime("%H:%M:%S")+" "+line)
            for prefix in ("AXR A5", "AXCAP LISTEN", "AXR SELECT", "AXR END", "AXGW ",
                           "AXCAP STAT", "AXCAP CLOSE", "AXPUB ", "AXSUB ", "AXA6 LISTEN"):
                if line.startswith(prefix):
                    self.latest[prefix] = line
            if line.startswith(("AXR A5", "AXA6 LISTEN")):
                self.ready = True

    def start(self, argv):
        if self.proc is not None and (self.proc.poll() is None or self.stopping is not None):
            return
        if self.reader and self.reader.is_alive():
            self.record("Waiting for previous log reader"); return
        with self.lock:
            self.ready = False; self.latest.clear()
        try:
            p = subprocess.Popen(argv, cwd=HERE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 stdin=subprocess.DEVNULL, text=True, encoding="utf-8", errors="replace",
                                 start_new_session=True, bufsize=1)
        except OSError as exc:
            self.record("Start failed: "+str(exc)); return
        self.proc = p
        self.record("Started pid "+str(p.pid))
        def drain():
            with p.stdout:
                for line in p.stdout:
                    self.record(line)
            p.wait()
            self.record("Process exited "+str(p.returncode))
        self.reader = threading.Thread(target=drain, daemon=True)
        self.reader.start()

    def stop(self):
        if self.proc is None or self.stopping is not None:
            return
        if self.proc.poll() is not None and not (self.reader and self.reader.is_alive()):
            return
        try:
            os.killpg(self.proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        self.stopping = time.monotonic()+2

    def tick(self):
        if self.stopping is not None:
            if time.monotonic() >= self.stopping:
                try:
                    os.killpg(self.proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                self.stopping = None
        return self.state()

    def state(self):
        if self.stopping is not None:
            return "STOPPING"
        if self.proc is None:
            return "STOPPED"
        rc = self.proc.poll()
        if rc is not None:
            return "EXIT "+str(rc)
        with self.lock:
            return "LISTENING" if self.ready else "STARTING"

    def snapshot(self):
        with self.lock:
            return list(self.log), dict(self.latest)


def screen(win, c, config_path, autostart):
    services = [Service("Radio/Capture"), Service("Publisher")]
    active = 0; offset = 0; notice = "Enter starts/stops selected service"
    dirty = False
    control_thread = None
    win.keypad(True); win.timeout(200)
    try:
        curses.curs_set(0)
    except curses.error:
        pass
    def put(y,x,s,attr=0):
        h,w=win.getmaxyx()
        if 0<=y<h and x<w-1:
            try:win.addnstr(y,x,str(s),max(0,w-x-1),attr)
            except curses.error:pass
    def all_stopped():
        return all(s.state() in ("STOPPED", "EXIT 0") or s.state().startswith("EXIT ") for s in services)
    def prompt(label, value):
        h,w=win.getmaxyx()
        win.move(h-2,0);win.clrtoeol();put(h-2,0,label+": "+str(value))
        win.move(h-1,0);win.clrtoeol();put(h-1,0,"New value (blank keeps current): ")
        win.refresh();win.timeout(-1);curses.echo()
        try:
            return win.getstr(h-1,min(33,w-2),min(512,max(1,w-35))).decode("utf-8").strip()
        finally:
            curses.noecho();win.timeout(200)
    def start(s):
        s.start(commands(c)[s.name])
    def control(op, sink="", sid=0, query=""):
        nonlocal control_thread
        if control_thread and control_thread.is_alive():
            raise ValueError("Control request already in progress")
        from a2xbus_resource import ResourceClient
        client=ResourceClient(c["bind"],c["control_port"])
        def run():
            try:
                if op=="browse":
                    page=client.search(query)
                    services[0].record(f"Catalog {page['total']} matches (first {len(page['stations'])})")
                    for row in page["stations"]:
                        services[0].record(f"ID={row['id']} {row['name']} | {row['genre']}")
                elif op=="route":
                    ident=client.route(sink,sid,stop=(sid==0))
                    services[0].record(f"Route queued for {sink}: {ident:08X} (not playback confirmation)")
                else:
                    services[0].record(f"{sink} now playing: {client.now_playing(sink)}")
                    try:services[0].record(f"{sink} capture: {client.capture_status(sink)}")
                    except (OSError,ValueError,EOFError) as exc:services[0].record("Capture status: "+str(exc))
            except (OSError,ValueError,EOFError) as exc:services[0].record("Control error: "+str(exc))
        control_thread=threading.Thread(target=run,daemon=True);control_thread.start()
    try:
        if autostart:
            for s in services:start(s)
        while True:
            for s in services:s.tick()
            win.erase();h,w=win.getmaxyx()
            put(0,0," A2XBUS CONTROL CENTER   "+c["name"]+"   "+time.strftime("%H:%M:%S"),curses.A_REVERSE)
            if h<17 or w<60:
                put(2,0,"Resize terminal to at least 60x17. Q quits.")
            else:
                put(1,0,"Bind "+c["bind"]+" | Radio "+str(c["port"])+"/"+str(c["control_port"])+" | Capture "+str(c["capture_port"])+" | Publish "+str(c["publish_port"]))
                for i,s in enumerate(services):
                    put(3+i,0,("> " if i==active else "  ")+s.name.ljust(18)+s.state(),curses.A_BOLD if i==active else 0)
                put(6,0,"Capture: "+str(c["capture"])+"  Metadata: "+str(c["metadata"])+"  Timing: "+str(c["timing"])+"  Gain: "+str(c["gain"]))
                put(7,0,"Live: "+(", ".join(c["live_directory"]) or "OFF (requires egress isolation)")+" | Publishers: "+", ".join(c["publish"]))
                put(8,0,"-"*(w-1))
                logs, latest=services[active].snapshot()
                status=next((v for k,v in reversed(list(latest.items())) if k not in ("AXR A5","AXA6 LISTEN")), "")
                put(9,0,"Recent: "+status)
                n=max(0,h-15)
                offset=min(offset,max(0,len(logs)-n))
                end=len(logs)-offset
                for i,line in enumerate(logs[max(0,end-n):end]):put(10+i,0,line)
                put(h-5,0,"-"*(w-1))
                put(h-4,0,"B browse radio  R route/stop sink  I sink status")
                put(h-3,0,"Up/Down service  Enter toggle  A start all  X stop all  PgUp/PgDn log")
                put(h-2,0,"C capture  M metadata  T timing  E edit  S save  Q quit both")
                put(h-1,0,notice+(" [unsaved]" if dirty else ""),curses.A_REVERSE)
            win.refresh();key=win.getch()
            if key in (ord("q"),ord("Q")):break
            try:
                if key in (curses.KEY_UP,curses.KEY_DOWN,9):
                    active=1-active;offset=0
                elif key in (10,13,curses.KEY_ENTER):
                    s=services[active]
                    if s.state() in ("LISTENING","STARTING"):s.stop()
                    elif s.state()!="STOPPING":start(s)
                elif key in (ord("a"),ord("A")):
                    for s in services:start(s)
                elif key in (ord("x"),ord("X")):
                    for s in services:s.stop()
                elif key==curses.KEY_PPAGE:offset+=max(1,h-15)
                elif key==curses.KEY_NPAGE:offset=max(0,offset-max(1,h-15))
                elif key in (ord("b"),ord("B"),ord("r"),ord("R"),ord("i"),ord("I")):
                    if h<17 or w<60:continue
                    if services[0].state()!="LISTENING":raise ValueError("Start radio gateway first")
                    active=0;offset=0
                    if chr(key).lower()=="b":control("browse",query=prompt("Catalog search","blank = all"))
                    else:
                        sink=prompt("Sink IPv4","")
                        if not sink:continue
                        sink=str(ipaddress.IPv4Address(sink))
                        if chr(key).lower()=="i":control("info",sink)
                        else:
                            entry=prompt("Station ID (0 stops)", "")
                            if not entry:continue
                            sid=int(entry)
                            if not 0<=sid<=0xffffffff:raise ValueError("Invalid station ID")
                            control("route",sink,sid)
                elif key in (ord("c"),ord("C"),ord("m"),ord("M"),ord("t"),ord("T")):
                    if not all_stopped():notice="Stop both services before changing settings";continue
                    field={"c":"capture","m":"metadata","t":"timing"}[chr(key).lower()]
                    c[field]=not c[field];dirty=True;notice=field+" = "+str(c[field])
                elif key in (ord("s"),ord("S")):
                    save_config(config_path,c);dirty=False;notice="Saved "+str(config_path)
                elif key in (ord("e"),ord("E")):
                    if not all_stopped():notice="Stop both services before editing";continue
                    if h<17 or w<60:continue
                    # Edit one setting at a time; JSON for lists, numbers and booleans.
                    field=prompt("Field",", ".join(c))
                    if not field:continue
                    if field not in c:raise ValueError("Unknown setting")
                    entry=prompt(field,json.dumps(c[field]))
                    if not entry:continue
                    value=entry if isinstance(c[field],str) else json.loads(entry)
                    trial={**c,field:value};validate(trial);c.update(trial);dirty=True
                    notice="Updated "+field
            except (ValueError,OSError,TypeError) as exc:
                notice=str(exc)
    finally:
        for s in services:s.stop()
        until=time.monotonic()+2.2
        while any(s.stopping is not None for s in services) and time.monotonic()<until:
            for s in services:s.tick()
            time.sleep(.05)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--config",type=Path,default=Path.home()/".config/a2xbus/host.json")
    p.add_argument("--start",action="store_true",help="Start both services immediately")
    p.add_argument("--show-commands",action="store_true",help="Print configured commands without starting")
    p.add_argument("--add-controller",action="append",default=[],metavar="IP",
                   help="persist an explicit controller IP for discovery, route and subscriptions")
    p.add_argument("--enable-live-directories",action="store_true",
                   help="persist both live directory sources; requires verified isolated egress")
    p.add_argument("--confirm-isolated-egress",action="store_true",
                   help="affirm existing network-level egress isolation (does not configure it)")
    a=p.parse_args();c=load_config(a.config)
    if a.confirm_isolated_egress and not a.enable_live_directories:
        p.error("--confirm-isolated-egress requires --enable-live-directories")
    try:
        for address in a.add_controller:add_controller(c,address)
        if a.enable_live_directories:enable_live_directories(c,a.confirm_isolated_egress)
        if a.add_controller or a.enable_live_directories:save_config(a.config,c)
    except ValueError as exc:p.error(str(exc))
    if a.show_commands:
        import shlex
        for name,argv in commands(c).items():print(name+": "+shlex.join(argv))
    else:
        global curses
        import curses
        curses.wrapper(screen,c,a.config,a.start)


if __name__=="__main__":
    try:main()
    except KeyboardInterrupt:pass
