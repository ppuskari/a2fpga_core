#!/usr/bin/env python3
"""A2XBus publication receiver and separately configured native GS receiver launcher."""
import collections
from contextlib import closing
import ipaddress
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import threading
import time
import tkinter as tk
from tkinter import ttk, filedialog

from a2radio_profiles import default_path
from a2xbus_publish import list_sources, subscribe_blocks, PORT


def receive(host, source, port, device, stop, report, subscribe=subscribe_blocks, output=None):
    """Never mix with return capture. Reconnect transport failures, not malformed frames."""
    if output is None:
        import sounddevice as sd
        output=sd.RawOutputStream
    delay=1.0; count=0; underflows=0; reconnects=0
    try:
        while not stop.is_set():
            report("status", "Connecting / waiting for "+source)
            try:
                with closing(subscribe(host, source, stop, port)) as blocks:
                    # Open device only once valid PCM is available.
                    first=next(blocks, None)
                    if first is None or stop.is_set():break
                    with output(samplerate=44100,channels=2,dtype="int16",latency="high",device=device) as out:
                        report("status", "Receiving "+source+" | 44.1 kHz stereo S16LE")
                        next_report=time.monotonic()
                        from itertools import chain
                        for block in chain((first,),blocks):
                            if stop.is_set():break
                            if out.write(block):underflows+=1
                            count+=1;delay=1.0
                            now=time.monotonic()
                            if now>=next_report:
                                report("stats",f"Blocks {count:,} | Audio underflows {underflows} | Reconnects {reconnects}")
                                next_report=now+1
                break
            except (OSError,EOFError) as exc:
                if stop.is_set():break
                reconnects+=1
                report("status",f"Waiting / retry in {delay:g}s: {exc}")
                if stop.wait(delay):break
                delay=min(5.0,delay*2)
        report("status","Stopped")
    except Exception as exc:
        report("status",f"Receiver stopped: {exc}")
    finally:
        report("stats",f"Blocks {count:,} | Audio underflows {underflows} | Reconnects {reconnects}")
        report("ended",None)


def gs_command(path,args):
    """Local operator-selected executable only; never invoke a shell."""
    p=Path(path).expanduser()
    if not p.is_file():
        raise ValueError("Select the existing native GS receiver script or executable")
    extra=json.loads(args)
    if not isinstance(extra,list) or not all(isinstance(a,str) and "\x00" not in a for a in extra):
        raise ValueError("Arguments must be a JSON array of strings")
    if p.suffix.lower()==".py":
        return [sys.executable,"-u",str(p.resolve()),*extra]
    if os.name=="nt" and p.suffix.lower()!=".exe":
        raise ValueError("Choose a .py or .exe receiver (no shell/batch scripts)")
    return [str(p.resolve()),*extra]


class ReceiverPanel:
    def __init__(self,parent,root,host,can_start):
        self.root=root;self.can_start=can_start
        self.events=queue.Queue(maxsize=200);self.critical=queue.SimpleQueue();self.closed=False
        self.worker=None;self.stop_event=None;self.native=None;self.native_worker=None
        self.native_logs=collections.deque(maxlen=100)
        self.settings_path=default_path().with_name("receiver-settings.json")
        self.host=tk.StringVar(value=host or "192.168.7.74")
        self.source=tk.StringVar(value="192.168.7.72")
        self.port=tk.StringVar(value=str(PORT));self.device=tk.StringVar(value="System default")
        self.status=tk.StringVar(value="Stopped");self.stats=tk.StringVar(value="")
        self.native_path=tk.StringVar();self.native_args=tk.StringVar(value="[]")
        self.native_status=tk.StringVar(value="Select your existing native IIgs receiver")
        self.ui_status=tk.StringVar();self.output_devices={"System default":None}
        self.scan_busy=False;self.sources_busy=False
        try:
            if self.settings_path.exists():
                saved=json.loads(self.settings_path.read_text(encoding="utf-8"))
                for key in ("host","source","port","device","native_path","native_args"):
                    if isinstance(saved.get(key),str):getattr(self,key).set(saved[key])
        except (OSError,ValueError,TypeError,AttributeError) as exc:self.ui_status.set("Settings: "+str(exc))
        frame=ttk.Frame(parent,padding=12);frame.pack(fill="both",expand=True)
        pub=ttk.LabelFrame(frame,text="A2FPGA DOC / Ensoniq and MOD audio",padding=10);pub.pack(fill="x")
        pub.columnconfigure(1,weight=1)
        ttk.Label(pub,text="Gateway").grid(row=0,column=0,sticky="w")
        ttk.Entry(pub,textvariable=self.host).grid(row=0,column=1,sticky="ew",padx=5)
        ttk.Label(pub,text="TCP port").grid(row=0,column=2,sticky="w")
        ttk.Entry(pub,textvariable=self.port,width=8).grid(row=0,column=3)
        ttk.Label(pub,text="Publisher IPv4").grid(row=1,column=0,sticky="w")
        self.source_box=ttk.Combobox(pub,textvariable=self.source);self.source_box.grid(row=1,column=1,sticky="ew",padx=5)
        ttk.Button(pub,text="List active sources",command=self.scan_sources).grid(row=1,column=2,columnspan=2,sticky="ew")
        ttk.Label(pub,text="Playback device").grid(row=2,column=0,sticky="w")
        self.device_box=ttk.Combobox(pub,textvariable=self.device,state="readonly",values=["System default"]);self.device_box.grid(row=2,column=1,sticky="ew",padx=5)
        ttk.Button(pub,text="Scan outputs",command=self.scan_outputs).grid(row=2,column=2,columnspan=2,sticky="ew")
        buttons=ttk.Frame(pub);buttons.grid(row=3,column=0,columnspan=4,sticky="w",pady=8)
        ttk.Button(buttons,text="Listen",command=self.start).pack(side="left")
        ttk.Button(buttons,text="Stop",command=self.stop).pack(side="left",padx=5)
        ttk.Label(pub,textvariable=self.status,wraplength=900).grid(row=4,column=0,columnspan=4,sticky="w")
        ttk.Label(pub,textvariable=self.stats).grid(row=5,column=0,columnspan=4,sticky="w")
        ttk.Label(pub,text="On card: telnet v = DOC/core, w = MOD, V = stop. One publisher per card IP.").grid(row=6,column=0,columnspan=4,sticky="w",pady=(6,0))
        native=ttk.LabelFrame(frame,text="Native Apple IIgs Ensoniq receiver (separate program)",padding=10);native.pack(fill="both",expand=True,pady=12)
        native.columnconfigure(1,weight=1);native.rowconfigure(4,weight=1)
        ttk.Label(native,text="Script / EXE").grid(row=0,column=0,sticky="w")
        ttk.Entry(native,textvariable=self.native_path).grid(row=0,column=1,sticky="ew",padx=5)
        ttk.Button(native,text="Browse",command=self.browse_native).grid(row=0,column=2)
        ttk.Label(native,text="Arguments (JSON list)").grid(row=1,column=0,sticky="w")
        ttk.Entry(native,textvariable=self.native_args).grid(row=1,column=1,columnspan=2,sticky="ew",padx=5)
        bar=ttk.Frame(native);bar.grid(row=2,column=0,columnspan=3,sticky="w",pady=5)
        ttk.Button(bar,text="Start GS receiver",command=self.start_native).pack(side="left")
        ttk.Button(bar,text="Stop GS receiver",command=self.stop_native).pack(side="left",padx=5)
        ttk.Label(native,textvariable=self.native_status,wraplength=900).grid(row=3,column=0,columnspan=3,sticky="w")
        self.log=tk.Text(native,height=7,wrap="word",state="disabled");self.log.grid(row=4,column=0,columnspan=3,sticky="nsew")
        ttk.Button(frame,text="Save receiver settings",command=self.save).pack(side="left")
        ttk.Label(frame,textvariable=self.ui_status,wraplength=800).pack(side="left",padx=8)
        root.after(150,self.drain)
        self.scan_outputs()

    def report(self,kind,value):
        # Terminal events must not be lost even if the native program logs rapidly.
        if self.closed:return
        if kind in ("ended","native-ended","sources","devices","error-sources","error-devices"):
            self.critical.put((kind,value));return
        try:self.events.put_nowait((kind,value))
        except queue.Full:pass

    def drain(self):
        if self.closed:return
        pending=[]
        for _ in range(200):
            try:pending.append(self.events.get_nowait())
            except queue.Empty:break
        while True:
            try:pending.append(self.critical.get_nowait())
            except queue.Empty:break
        for kind,value in pending:
            if kind=="status":self.status.set(value)
            elif kind=="stats":self.stats.set(value)
            elif kind=="ended":self.worker=None;self.stop_event=None
            elif kind=="sources":
                self.sources_busy=False;self.source_box["values"]=value
                self.ui_status.set(f"{len(value)} active authorized publishers")
                if value and self.source.get() not in value:self.source.set(value[0])
            elif kind=="devices":
                self.scan_busy=False;self.output_devices={"System default":None,**value}
                self.device_box["values"]=list(self.output_devices)
                if self.device.get() not in self.output_devices:self.device.set("System default")
                self.ui_status.set(f"{len(value)} audio outputs")
            elif kind=="error-sources":self.sources_busy=False;self.ui_status.set(value)
            elif kind=="error-devices":self.scan_busy=False;self.ui_status.set(value)
            elif kind=="native-log":
                self.native_logs.append(value)
                self.log.configure(state="normal");self.log.delete("1.0","end")
                self.log.insert("end","\n".join(self.native_logs)+"\n");self.log.see("end");self.log.configure(state="disabled")
            elif kind=="native-ended":
                self.native=None;self.native_worker=None;self.native_status.set("Exited "+str(value))
        self.root.after(150,self.drain)

    def active(self):
        return self.worker is not None or self.native is not None

    def endpoint(self):
        host=self.host.get().strip()
        if not host:raise ValueError("Enter gateway address")
        port=int(self.port.get())
        if not 1<=port<=65535:raise ValueError("Invalid port")
        return host,port

    def scan_sources(self):
        if self.sources_busy:return
        try:host,port=self.endpoint()
        except ValueError as exc:self.ui_status.set(str(exc));return
        self.sources_busy=True
        def run():
            try:self.report("sources",list_sources(host,port))
            except Exception as exc:self.report("error-sources",str(exc))
        threading.Thread(target=run,daemon=True).start()

    def scan_outputs(self):
        if self.scan_busy:return
        self.scan_busy=True
        def run():
            try:
                import sounddevice as sd
                self.report("devices",{f"{i}: {d['name']}":i for i,d in enumerate(sd.query_devices()) if d["max_output_channels"]>=2})
            except Exception as exc:self.report("error-devices",str(exc))
        threading.Thread(target=run,daemon=True).start()

    def start(self):
        if self.active() or not self.can_start():
            self.ui_status.set("Stop current audio playback or capture first");return
        try:
            host,port=self.endpoint();source=str(ipaddress.IPv4Address(self.source.get().strip()))
            device=self.output_devices[self.device.get()]
        except (ValueError,KeyError) as exc:self.ui_status.set(str(exc));return
        self.stop_event=threading.Event();self.stats.set("")
        self.worker=threading.Thread(target=receive,args=(host,source,port,device,self.stop_event,self.report),daemon=True)
        self.worker.start()

    def stop(self):
        if self.stop_event:self.stop_event.set();self.status.set("Stopping (up to 5 seconds for network timeout)…")

    def browse_native(self):
        filename=filedialog.askopenfilename(filetypes=[("Receiver","*.py *.exe"),("All files","*")])
        if filename:self.native_path.set(filename)

    def start_native(self):
        if self.active() or not self.can_start():
            self.ui_status.set("Stop current audio playback or capture first");return
        try:
            argv=gs_command(self.native_path.get(),self.native_args.get())
            p=subprocess.Popen(argv,cwd=str(Path(self.native_path.get()).expanduser().resolve().parent),
                               stdout=subprocess.PIPE,stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,
                               text=True,encoding="utf-8",errors="replace",
                               creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        except (OSError,ValueError) as exc:self.native_status.set(str(exc));return
        self.native=p;self.native_status.set("Running PID "+str(p.pid))
        def run():
            with p.stdout:
                for line in p.stdout:self.report("native-log",line.rstrip()[:1000])
            self.report("native-ended",p.wait())
        self.native_worker=threading.Thread(target=run,daemon=True);self.native_worker.start()

    def stop_native(self):
        p=self.native
        if p and p.poll() is None:
            self.native_status.set("Stopping…")
            try:p.terminate()
            except OSError as exc:self.native_status.set(str(exc))

    def save(self):
        try:
            self.settings_path.parent.mkdir(parents=True,exist_ok=True)
            tmp=self.settings_path.with_suffix(".tmp")
            tmp.write_text(json.dumps({k:getattr(self,k).get() for k in ("host","source","port","device","native_path","native_args")},indent=2),encoding="utf-8")
            tmp.replace(self.settings_path);self.ui_status.set("Saved local receiver settings")
        except OSError as exc:self.ui_status.set(str(exc))

    def close(self):
        self.stop();self.stop_native();self.closed=True


if __name__ == "__main__":
    root=tk.Tk()
    root.title("A2XBus Audio Receiver")
    root.geometry("1000x650")
    panel=ReceiverPanel(root,root,"192.168.7.74",lambda:True)
    def close_window():
        panel.close()
        root.destroy()
    root.protocol("WM_DELETE_WINDOW",close_window)
    root.mainloop()
