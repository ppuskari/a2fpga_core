#!/usr/bin/env python3
"""A2RADIO A5: full directory results, local filter, local profiles, independent audio."""
import argparse, queue, threading, tkinter as tk
from collections import deque
from tkinter import ttk
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from a2xbus_radio import REPLAY_PORT
from a2xbus_resource import ResourceClient, discover
from a2xbus_capture import devices, upload, QueueRate
from a2xbus_receiver import ReceiverPanel
VIEWS=("catalog","radio-browser","internet-radio","favorites","history")

def discover_known_gateway(hint="",port=48723):
    """TCP describe reaches a configured host even when UDP broadcast does not."""
    found={}
    error=""
    if hint:
        try:
            item=dict(ResourceClient(hint,port,timeout=2).describe())
            item["host"]=hint
            found[(hint,item["control_port"])]=item
        except (OSError,ValueError,EOFError) as exc:
            error=f"{hint}:{port}: {exc}. Check gateway allowlist and TCP port. "
    try:
        for item in discover():
            found.setdefault((item["host"],item["control_port"]),item)
    except OSError as exc:
        error+=f"UDP discovery: {exc}. "
    return list(found.values()),error+"No gateways found; enter the gateway IP and Connect."

class RadioBuffer:
    """Per-playback bounded FIFO. Separate network reception from the audio-device writer. Backpressure rather than discard audio."""
    def __init__(self,source,stop,prefill=256,capacity=1024):
        if not 0<prefill<=capacity:raise ValueError("invalid radio buffer size")
        self.source,self.stop=source,stop
        self.prefill,self.capacity=prefill,capacity
        self.cancel=threading.Event()
        self.changed=threading.Condition()
        self.blocks=deque()
        self.done=False;self.error=None
        self.received=0;self.delivered=0;self.high=0
        self.worker=threading.Thread(target=self._receive,daemon=True)

    def __enter__(self):
        self.worker.start()
        return self

    def __exit__(self,*exc):
        self.cancel.set()
        with self.changed:self.changed.notify_all()
        self.worker.join(timeout=4)

    def _receive(self):
        try:
            with closing(self.source(self.cancel)) as source:
                for block in source:
                    with self.changed:
                        while len(self.blocks)>=self.capacity and not self.cancel.is_set():
                            self.changed.wait(0.1)
                        if self.cancel.is_set():break
                        self.blocks.append(block);self.received+=1
                        self.high=max(self.high,len(self.blocks))
                        self.changed.notify_all()
        except Exception as exc:
            if not self.cancel.is_set():self.error=exc
        finally:
            with self.changed:
                self.done=True;self.changed.notify_all()

    def ready(self):
        """Wait for pre-roll/refill; drain any final complete blocks first."""
        with self.changed:
            while len(self.blocks)<self.prefill and not self.done and not self.stop.is_set():
                self.changed.wait(0.1)
            if self.stop.is_set():return False
            if self.blocks:return True
            if self.error:raise self.error
            return False

    def take(self):
        """Nonblocking FIFO pop; None means underrun or end."""
        with self.changed:
            if self.stop.is_set():return None
            if self.blocks:
                block=self.blocks.popleft();self.delivered+=1
                self.changed.notify_all()
                return block
            if self.done and self.error:raise self.error
            return None

class App:
    def __init__(self,root,host,view=None,query=None,m11_port=REPLAY_PORT):
        self.m11_port=m11_port
        self.root=root;self.initial_view=view;self.initial_query=query
        root.title("A2XBus Control Center — Windows");root.geometry("1060x740")
        self.host=tk.StringVar(value=host);self.query=tk.StringVar();self.destination=tk.StringVar(value="local")
        self.view=tk.StringVar(value="catalog");self.filter=tk.StringVar()
        self.status=tk.StringVar(value="Discover or enter a gateway address");self.audio=tk.StringVar(value="Stopped")
        self.track=tk.StringVar(value="");self.rows=[];self.visible=[];self.endpoints={}
        self.client=None;self.pcm_port=48722;self.busy=False;self.searching=False
        self.sortkey="";self.reverse=False;self.generation=0;self.cancel_search=None
        self.pool=ThreadPoolExecutor(max_workers=1);self.search_pool=ThreadPoolExecutor(max_workers=1)
        self.events=queue.Queue();self.stop_event=None;self.player=None;self.playing_id=None;self.next_id=None
        self.active_destination=None;self.closing=False
        self.capture_thread=None;self.capture_stop=None;self.capture_devices={};self.capture_device=tk.StringVar()
        self.capture_servo=QueueRate();self.capture_gain=1.0;self.capture_volume=tk.StringVar(value='100%')
        tabs=ttk.Notebook(root);tabs.pack(fill="both",expand=True)
        radio=ttk.Frame(tabs);receivers=ttk.Frame(tabs)
        tabs.add(radio,text="Radio / Publisher");tabs.add(receivers,text="Receivers")
        self.receiver=ReceiverPanel(receivers,root,host,lambda:not (self.player or self.capture_thread or self.active_destination or self.busy))
        top=ttk.Frame(radio,padding=8);top.pack(fill="x")
        ttk.Label(top,text="Gateway").pack(side="left")
        self.address=ttk.Combobox(top,textvariable=self.host,width=40);self.address.pack(side="left",padx=5,fill="x",expand=True)
        ttk.Button(top,text="M11 Audio",command=self.start_m11).pack(side="left",padx=5)
        ttk.Button(top,text="Discover",command=self.find).pack(side="left");ttk.Button(top,text="Connect",command=self.connect).pack(side="left")
        bar=ttk.Frame(radio,padding=(8,0,8,8));bar.pack(fill="x")
        source=ttk.Combobox(bar,textvariable=self.view,values=VIEWS,state="readonly",width=17);source.pack(side="left")
        source.bind("<<ComboboxSelected>>",lambda _:self.source_changed())
        field=ttk.Entry(bar,textvariable=self.query);field.pack(side="left",fill="x",expand=True,padx=4);field.bind("<Return>",lambda _:self.search())
        ttk.Button(bar,text="Search / Browse",command=self.search).pack(side="left")
        ttk.Button(bar,text="Cancel",command=self.cancel).pack(side="left")
        filt=ttk.Frame(radio,padding=(8,0,8,8));filt.pack(fill="x")
        ttk.Label(filt,text="Filter loaded stations").pack(side="left")
        ttk.Entry(filt,textvariable=self.filter).pack(side="left",fill="x",expand=True,padx=5)
        ttk.Button(filt,text="Clear",command=lambda:self.filter.set("")).pack(side="left")
        self.filter.trace_add("write",lambda *_:self.render())
        dest=ttk.Frame(radio,padding=(8,0,8,8));dest.pack(fill="x")
        ttk.Label(dest,text="Destination (local or authorized sink IPv4)").pack(side="left")
        ttk.Entry(dest,textvariable=self.destination,width=24).pack(side="left",padx=5)
        capture=ttk.Frame(radio,padding=(8,0,8,8));capture.pack(fill="x")
        ttk.Label(capture,text="Live audio source").pack(side="left")
        self.capture_list=ttk.Combobox(capture,textvariable=self.capture_device,state="readonly",width=54)
        self.capture_list.pack(side="left",fill="x",expand=True,padx=5)
        ttk.Button(capture,text="Scan inputs",command=self.scan_inputs).pack(side="left")
        ttk.Button(capture,text="Stream to destination",command=self.start_capture).pack(side="left",padx=4)
        levels=ttk.Frame(radio,padding=(8,0,8,8));levels.pack(fill='x')
        ttk.Label(levels,text='Capture destination volume').pack(side='left')
        slider=ttk.Scale(levels,from_=0,to=100,command=self.set_capture_gain);slider.set(100);slider.pack(side='left',padx=5,fill='x',expand=True)
        ttk.Label(levels,textvariable=self.capture_volume,width=6).pack(side='left')
        body=ttk.Frame(radio);body.pack(fill="both",expand=True,padx=8)
        self.table=ttk.Treeview(body,columns=("name","genre","bitrate","view"),show="headings",selectmode="browse")
        for key,title,w in (("name","Station",400),("genre","Genre",280),("bitrate","kbps",75),("view","Directory",150)):
            self.table.heading(key,text=title,command=lambda k=key:self.sort(k));self.table.column(key,width=w)
        scroll=ttk.Scrollbar(body,orient="vertical",command=self.table.yview);self.table.configure(yscrollcommand=scroll.set)
        scroll.pack(side="right",fill="y");self.table.pack(side="left",fill="both",expand=True)
        self.table.bind("<Double-1>",lambda _:self.play())
        buttons=ttk.Frame(radio,padding=8);buttons.pack(fill="x")
        for title,fn in (("Previous station",lambda:self.step(-1)),("Next station",lambda:self.step(1)),("Add favorite",lambda:self.favorite(True)),("Remove favorite",lambda:self.favorite(False)),("Play",self.play),("Stop",self.stop),("Status",self.info)):
            ttk.Button(buttons,text=title,command=fn).pack(side="left",padx=2)
        ttk.Label(radio,textvariable=self.status,wraplength=1000,padding=(8,0)).pack(fill="x")
        ttk.Label(radio,textvariable=self.audio,wraplength=1000,padding=(8,4)).pack(fill="x")
        ttk.Label(radio,textvariable=self.track,wraplength=1000,padding=(8,0,8,8)).pack(fill="x")
        root.protocol("WM_DELETE_WINDOW",self.close);root.after(50,self.drain)
        root.after(3000,self.poll_track)
        if host:self.connect()
    def job(self,fn,done):
        if self.busy:return False
        self.busy=True
        f=self.pool.submit(fn);f.add_done_callback(lambda x:self.events.put(("job",x,done)))
        return True
    def drain(self):
        if self.closing:return
        try:
            while True:
                e=self.events.get_nowait()
                if e[0]=="job":
                    self.busy=False
                    try:e[2](e[1].result())
                    except Exception as exc:self.status.set(str(exc))
                elif e[0]=="progress" and e[1]==self.generation:self.status.set(e[2])
                elif e[0]=="search":
                    if e[1]!=self.generation:continue
                    self.searching=False
                    try:
                        result=e[2].result();self.rows=result["stations"];self.render()
                        self.status.set(f"{len(self.rows)} loaded / {result['total']} available; {len(self.visible)} visible")
                    except Exception as exc:self.status.set(str(exc))
                elif e[0]=="audio":self.audio.set(e[1])
                elif e[0]=="ended":
                    self.player=None;self.playing_id=None;self.active_destination=None;self.track.set("")
                    if self.next_id is not None:
                        sid=self.next_id;self.next_id=None;self.start_local(sid)
                elif e[0]=="capture-ended":
                    self.capture_thread=None;self.capture_stop=None;self.active_destination=None;self.track.set("")
                elif e[0]=="track":self.track.set(e[1])
        except queue.Empty:pass
        self.root.after(50,self.drain)
    def find(self):
        address=self.host.get().strip()
        endpoint=self.endpoints.get(address,{})
        hint=endpoint.get("host",address)
        port=endpoint.get("control_port",48723)
        def done(result):
            items,detail=result
            self.endpoints={f"{x['name']} ({x['host']}:{x['control_port']})":x for x in items}
            self.address["values"]=list(self.endpoints)
            if items:self.host.set(next(iter(self.endpoints)))
            self.status.set(f"{len(items)} gateways; select one and Connect" if items else detail)
        if self.job(lambda:discover_known_gateway(hint,port),done):
            self.status.set("Checking configured gateway and local discovery…")
    def save_settings(self):
        if self.client:
            try:self.client.profiles.save_settings(self.client.profile_key,view=self.view.get(),query=self.query.get(),destination=self.destination.get(),filter=self.filter.get(),sort=self.sortkey,reverse=self.reverse)
            except (OSError,ValueError) as exc:self.status.set(f"Local settings: {exc}")
    def connect(self):
        if self.player or self.active_destination:
            self.status.set("Stop playback before changing gateways");return
        self.save_settings();self.cancel()
        address=self.host.get().strip();e=self.endpoints.get(address)
        if not address:return
        c=ResourceClient(e["host"],e["control_port"]) if e else ResourceClient(address)
        def done(d):
            self.client=c;self.pcm_port=d["pcm_port"]
            settings=c.profiles.settings(c.profile_key)
            v=self.initial_view or settings.get("view","catalog");self.view.set(v if v in VIEWS else "catalog")
            self.query.set(self.initial_query if self.initial_query is not None else settings.get("query",""))
            self.initial_view=self.initial_query=None
            self.destination.set(settings.get("destination","local"));self.filter.set(settings.get("filter",""))
            self.sortkey=settings.get("sort","");self.reverse=bool(settings.get("reverse",False))
            self.search()
        self.job(c.describe,done)
    def cancel(self):
        if self.cancel_search:self.cancel_search.set()
        self.generation+=1;self.searching=False
    def source_changed(self):
        self.query.set("");self.filter.set("");self.search()
    def search(self):
        if not self.client:return
        self.cancel();self.save_settings();self.generation+=1;g=self.generation
        c=self.client;q=self.query.get();v=self.view.get();stop=threading.Event();self.cancel_search=stop
        self.searching=True;self.rows=[];self.render();self.status.set("Searching…")
        f=self.search_pool.submit(c.search_all,q,v,500,stop,lambda msg:self.events.put(("progress",g,msg)))
        f.add_done_callback(lambda x:self.events.put(("search",g,x)))
    def sort(self,key):
        self.reverse=not self.reverse if self.sortkey==key else False;self.sortkey=key;self.render();self.save_settings()
    def render(self):
        if not hasattr(self,"table"):return
        selected=self.sid()
        terms=self.filter.get().casefold().split()
        self.visible=[r for r in self.rows if all(t in (r["name"]+" "+r["genre"]+" "+str(r.get("bitrate",0))+" "+r.get("view","")).casefold() for t in terms)]
        if self.sortkey in ("name","genre","view","bitrate"):
            k=self.sortkey;self.visible.sort(key=lambda r:r.get(k,0) if k=="bitrate" else str(r.get(k,"")).casefold(),reverse=self.reverse)
        self.table.delete(*self.table.get_children())
        for r in self.visible:
            self.table.insert("","end",iid=str(r["id"]),values=(r["name"]+(" [offline]" if r.get("unavailable") else ""),r["genre"],r["bitrate"],r.get("view","")))
        if selected is not None and self.table.exists(str(selected)):self.table.selection_set(str(selected))
        if self.rows and not self.searching:self.status.set(f"{len(self.visible)} visible / {len(self.rows)} loaded")
    def sid(self):
        sel=self.table.selection();return int(sel[0]) if sel else None
    def row(self,sid):
        return next((dict(r) for r in self.rows if r["id"]==sid),None)
    def favorite(self,enabled):
        sid=self.sid();c=self.client
        if sid is None or not c:return
        row=self.row(sid)
        def done(_):
            self.status.set("Local favorites updated")
            if self.view.get()=="favorites":self.search()
        self.job(lambda:c.favorite(sid,enabled,row),done)
    def info(self):
        if self.client:self.job(self.client.status,lambda s:self.status.set(str(s)))
    def step(self,direction):
        ids=[r["id"] for r in self.visible]
        if not ids:return
        sid=self.playing_id if self.playing_id in ids else self.sid()
        i=ids.index(sid)+direction if sid in ids else (0 if direction>0 else len(ids)-1)
        if not 0<=i<len(ids):return
        self.table.selection_set(str(ids[i]));self.table.see(str(ids[i]));self.play()
    def play(self):
        if self.receiver.active():
            self.status.set("Stop the receiver before starting radio playback");return
        if self.capture_thread:
            self.status.set("Stop live audio capture before tuning radio");return
        sid=self.sid();c=self.client
        if sid is None or not c:return
        destination=self.destination.get().strip();self.save_settings()
        if self.active_destination and self.active_destination!=destination:
            self.status.set("Stop the previous destination before switching");return
        row=self.row(sid)
        if destination!="local":
            def route():
                c.restore(sid);ident=c.route(destination,sid);c.note_play(sid,row);return ident
            def done(ident):
                self.active_destination=destination;self.playing_id=sid;self.audio.set(f"Remote play queued for {destination}: {ident:08X}")
            self.job(route,done);return
        if self.player:
            self.next_id=sid;self.stop_event.set();self.audio.set("Switching station…");return
        self.start_local(sid)
    def start_m11(self):
        if self.player or self.capture_thread or self.active_destination or self.busy or self.receiver.active():
            self.audio.set("Stop current audio first");return
        host=self.host.get().strip()
        if not host:
            self.audio.set("Enter Debian audio host");return
        stop=threading.Event();self.stop_event=stop;self.next_id=None
        self.active_destination="local";self.playing_id=None
        self.audio.set(f"Connecting to M11 replay port {self.m11_port}…")
        def run():
            try:
                import sounddevice as sd
                c=ResourceClient(host)
                with closing(c.pcm_blocks(self.m11_port,stop)) as blocks:
                    with sd.RawOutputStream(samplerate=44100,channels=2,dtype="int16",latency="high") as out:
                        self.events.put(("audio","M11 register replay"))
                        for b in blocks:
                            if stop.is_set():break
                            out.write(b)
                self.events.put(("audio","Stopped"))
            except Exception as exc:
                self.events.put(("audio","M11: "+str(exc)))
            finally:self.events.put(("ended",))
        self.player=threading.Thread(target=run,daemon=True);self.player.start()

    def start_local(self,sid):
        c=self.client;port=self.pcm_port;row=self.row(sid);stop=threading.Event();self.stop_event=stop
        self.active_destination="local";self.playing_id=sid;self.track.set("");self.audio.set("Connecting…")
        def run():
            try:
                import sounddevice as sd
                c.restore(sid,stop)
                # One retry of the same station, never silently jump to another.
                for attempt in range(2):
                    if stop.is_set():break
                    try:
                        c.select(sid)
                        with RadioBuffer(lambda cancel:c.pcm_blocks(port,cancel,idle_timeout=20,paced=True),stop) as buffered:
                            name=(row or {}).get('name',sid)
                            self.events.put(("audio",f"Buffering: {name}"))
                            started=False;refills=0;device_underruns=0
                            try:
                                while buffered.ready() and not stop.is_set():
                                    # Open only after pre-roll; close/reopen after
                                    # a genuine underrun, rather than spin on
                                    # empty PCM or cause repeated device xruns.
                                    with sd.RawOutputStream(samplerate=44100,channels=2,dtype="int16",latency="high") as out:
                                        self.events.put(("audio",f"Playing: {name}"))
                                        while not stop.is_set():
                                            b=buffered.take()
                                            if b is None:break
                                            if out.write(b):device_underruns+=1
                                            if not started:
                                                started=True
                                                try:c.note_play(sid,row)
                                                except (OSError,ValueError) as exc:self.events.put(("audio",f"Playing; local history write failed: {exc}"))
                                    if stop.is_set():break
                                    with buffered.changed:
                                        if buffered.done and not buffered.blocks:break
                                    refills+=1
                                    self.events.put(("audio",f"Rebuffering: {name} (#{refills})"))
                                # Surface an error even when the final pop raced
                                # with the end of the producer.
                                if not stop.is_set() and buffered.done and buffered.error:raise buffered.error
                            finally:
                                print(f"AXLOCAL RADIO ID={sid} RX={buffered.received} PLAY={buffered.delivered} HIGH={buffered.high}/{buffered.capacity} REFILL={refills} DEVICE_UNDERRUN={device_underruns}",flush=True)
                        break
                    except (OSError,EOFError,ValueError) as exc:
                        if stop.is_set():break
                        if attempt:raise
                        self.events.put(("audio",f"Stream interrupted; retrying once: {exc}"))
                        if stop.wait(2):break
                self.events.put(("audio","Stopped"))
            except Exception as exc:self.events.put(("audio",f"Playback: {exc}"))
            finally:self.events.put(("ended",))
        self.player=threading.Thread(target=run,daemon=True);self.player.start()
    def scan_inputs(self):
        def done(rows):
            self.capture_devices={f"{name} [{kind}, {rate} Hz]":kind for kind,name,rate in rows}
            self.capture_list["values"]=list(self.capture_devices)
            if rows:self.capture_device.set(next(iter(self.capture_devices)))
            self.status.set(f"{len(rows)} capture inputs; select HDMI, S/PDIF or WASAPI loopback")
        self.job(devices,done)
    def set_capture_gain(self,value):
        self.capture_gain=float(value)/100
        self.capture_volume.set(f'{float(value):.0f}%')
    def start_capture(self):
        if self.receiver.active():
            self.status.set("Stop the receiver to avoid an audio feedback loop");return
        if self.capture_thread or self.player or self.active_destination:
            self.status.set("Stop the current playback before starting capture");return
        if not self.client:return
        device=self.capture_devices.get(self.capture_device.get())
        sink=self.destination.get().strip()
        if not device or not sink or sink=="local":
            self.status.set("Select a capture input and authorized A2FPGA destination IPv4");return
        c=self.client;stop=threading.Event();self.capture_stop=stop
        self.active_destination=sink;self.playing_id=None;self.track.set("");self.capture_servo=QueueRate()
        self.save_settings();self.audio.set("Connecting audio capture…")
        def run():
            try:
                upload(c.host,sink,device,stop,notify=lambda text:self.events.put(("audio",text)),gain=lambda:self.capture_gain,rate_ppm=lambda:self.capture_servo.ppm)
                self.events.put(("audio","Capture stopped"))
            except Exception as exc:self.events.put(("audio",f"Capture: {exc}"))
            finally:self.events.put(("capture-ended",))
        self.capture_thread=threading.Thread(target=run,daemon=True);self.capture_thread.start()
    def poll_track(self):
        if self.closing:return
        c=self.client;dest=self.active_destination;sid=self.playing_id
        if c and dest and self.capture_thread and not self.busy:
            capture_thread=self.capture_thread
            def fetch_capture():
                try:return c.capture_status(dest)
                except (OSError,ValueError,EOFError):return None
            def done_capture(data):
                if self.capture_thread is not capture_thread:return
                if data and data['id']:
                    correction=self.capture_servo.update(data['depth'],data['active_drops'],data['playing'])
                    phase='Streaming to sink' if data['playing'] else ('Sink disconnected / waiting' if data['delivered'] else 'Waiting for sink')
                    self.track.set(f"{phase} {dest} | Q={data['depth']}/48 HIGH={data['high']} RX={data['received']} TX={data['delivered']} STARTDROP={data['startup_drops']} ACTDROP={data['active_drops']} RATE={correction:+.0f}ppm")
                else:
                    self.capture_servo.update(0,0,False);self.track.set('Capture sink status unavailable')
            self.job(fetch_capture,done_capture)
        elif c and dest and sid and not self.busy:
            def fetch():
                try:return c.now_playing(None if dest=="local" else dest)
                except (OSError,ValueError,EOFError):return None
            def done(data):
                if self.client is c and self.active_destination==dest and self.playing_id==sid:
                    self.track.set("Now playing: "+data["title"] if data and data["id"]==sid and data["title"] else "")
            self.job(fetch,done)
        self.root.after(3000,self.poll_track)
    def stop(self):
        if self.capture_stop:
            self.capture_stop.set();self.audio.set("Stopping capture…");return
        destination=self.active_destination or self.destination.get().strip();self.next_id=None
        if destination!="local" and self.client:
            c=self.client
            def done(ident):
                self.active_destination=None;self.playing_id=None;self.track.set("");self.audio.set(f"Remote stop queued: {ident:08X}")
            self.job(lambda:c.route(destination,stop=True),done)
        elif self.stop_event:self.stop_event.set();self.audio.set("Stopping…")
    def close(self):
        self.receiver.close()
        self.save_settings();self.closing=True;self.cancel();self.next_id=None
        if self.stop_event:self.stop_event.set()
        if self.capture_stop:self.capture_stop.set()
        self.pool.shutdown(wait=False,cancel_futures=True);self.search_pool.shutdown(wait=False,cancel_futures=True);self.root.destroy()

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument("--host",default="");p.add_argument("--view",choices=VIEWS);p.add_argument("--query")
    p.add_argument("--m11-port",type=int,default=REPLAY_PORT)
    a=p.parse_args();root=tk.Tk();App(root,a.host,a.view,a.query,a.m11_port);root.mainloop()
if __name__=="__main__":main()
