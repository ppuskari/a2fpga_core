#!/usr/bin/env python3
"""A2RADIO desktop prototype. Tk + optional sounddevice for local PCM."""
import argparse, queue, threading, tkinter as tk
from tkinter import ttk
from concurrent.futures import ThreadPoolExecutor
from a2xbus_resource import ResourceClient, discover
class App:
    def __init__(self,root,host):
        self.root=root
        root.title("A2RADIO — A2XBus")
        root.geometry("820x510")
        self.host=tk.StringVar(value=host)
        self.query=tk.StringVar()
        self.destination=tk.StringVar(value='local')
        self.view=tk.StringVar(value="catalog")
        self.status=tk.StringVar(value="Discover or enter a gateway address")
        self.offset=0;self.total=0;self.rows=[];self.endpoints={};self.page_generation=0
        self.client=None;self.pcm_port=48722;self.busy=False
        self.pool=ThreadPoolExecutor(max_workers=1)
        self.events=queue.Queue();self.stop_event=None;self.player=None
        top=ttk.Frame(root,padding=8);top.pack(fill="x")
        ttk.Label(top,text="Gateway").pack(side="left")
        self.address=ttk.Combobox(top,textvariable=self.host,width=40)
        self.address.pack(side="left",padx=5,fill="x",expand=True)
        ttk.Button(top,text="Discover",command=self.find).pack(side="left")
        ttk.Button(top,text="Connect",command=self.connect).pack(side="left")
        bar=ttk.Frame(root,padding=(8,0,8,8));bar.pack(fill="x")
        ttk.Combobox(bar,textvariable=self.view,values=("catalog","radio-browser","internet-radio","favorites","history"),state="readonly",width=16).pack(side="left")
        field=ttk.Entry(bar,textvariable=self.query);field.pack(side="left",fill="x",expand=True,padx=4)
        field.bind("<Return>",lambda _:self.page(0))
        ttk.Button(bar,text="Search",command=lambda:self.page(0)).pack(side="left")
        dest=ttk.Frame(root,padding=(8,0,8,8));dest.pack(fill="x")
        ttk.Label(dest,text="Destination (local or authorized sink IPv4)").pack(side="left")
        ttk.Entry(dest,textvariable=self.destination,width=24).pack(side="left",padx=5)
        self.table=ttk.Treeview(root,columns=("name","genre","rate"),show="headings",selectmode="browse")
        for key,title,w in (("name","Station",370),("genre","Genre",250),("rate","kbps",70)):
            self.table.heading(key,text=title);self.table.column(key,width=w)
        self.table.pack(fill="both",expand=True,padx=8)
        self.table.bind("<Double-1>",lambda _:self.play())
        buttons=ttk.Frame(root,padding=8);buttons.pack(fill="x")
        for title,fn in (("Previous",lambda:self.page(max(0,self.offset-8))),("Next",lambda:self.page(self.offset+8) if self.offset+8<self.total else None),("Add favorite",lambda:self.favorite(True)),("Remove favorite",lambda:self.favorite(False)),("Play",self.play),("Stop",self.stop),("Status",self.info)):
            ttk.Button(buttons,text=title,command=fn).pack(side="left",padx=2)
        ttk.Label(root,textvariable=self.status,wraplength=780,padding=8).pack(fill="x")
        root.protocol("WM_DELETE_WINDOW",self.close);root.after(50,self.drain)
        if host:self.connect()
    def job(self,fn,done):
        if self.busy:return
        self.busy=True;self.status.set("Working…")
        future=self.pool.submit(fn)
        future.add_done_callback(lambda f:self.events.put(("job",f,done)))
    def drain(self):
        try:
            while True:
                event=self.events.get_nowait()
                if event[0]=="job":
                    self.busy=False
                    try:event[2](event[1].result())
                    except Exception as exc:self.status.set(str(exc))
                elif event[0]=="audio":self.status.set(event[1])
        except queue.Empty:pass
        self.root.after(50,self.drain)
    def find(self):
        def done(items):
            self.endpoints={f"{x['name']} ({x['host']}:{x['control_port']})":x for x in items}
            self.address["values"]=list(self.endpoints)
            if items:self.host.set(next(iter(self.endpoints)))
            self.status.set(f"{len(items)} gateways; select one and Connect")
        self.job(discover,done)
    def connect(self):
        text=self.host.get().strip();e=self.endpoints.get(text)
        c=ResourceClient(e["host"],e["control_port"]) if e else ResourceClient(text)
        if self.player and self.player.is_alive():
            self.status.set("Stop playback before changing gateways");return
        def done(d):
            self.client=c;self.pcm_port=d["pcm_port"]
            self.page(0)
        self.job(c.describe,done)
    def page(self,offset):
        if not self.client or self.busy:return
        c=self.client;q=self.query.get();v=self.view.get()
        self.page_generation+=1;generation=self.page_generation
        def done(p):
            self.offset=p["offset"];self.total=p["total"];self.rows=p["stations"]
            self.table.delete(*self.table.get_children())
            for s in self.rows:self.table.insert("", "end",iid=str(s["id"]),values=(s["name"],s["genre"],s["bitrate"]))
            if p.get("state")=="pending":
                self.status.set(f"{v}: fetching live stations…")
                def refresh():
                    if generation==self.page_generation and self.client is c and self.query.get()==q and self.view.get()==v:
                        if self.busy:self.root.after(1200,refresh)
                        else:self.page(offset)
                self.root.after(1200,refresh)
            elif p.get("state")=="failed":self.status.set(f"{v}: directory failed; check gateway AXDIR log, retry after cache expires")
            else:self.status.set(f"{v}: {len(self.rows)} stations at offset {self.offset}, {self.total} total")
        self.job(lambda:c.search(q,offset,v),done)
    def sid(self):
        sel=self.table.selection()
        return int(sel[0]) if sel else None
    def favorite(self,enabled):
        sid=self.sid();c=self.client
        if not sid or not c:return
        self.job(lambda:c.favorite(sid,enabled),lambda _:self.page(0))
    def info(self):
        if self.client:self.job(self.client.status,lambda s:self.status.set(str(s)))
    def play(self):
        sid=self.sid();c=self.client;port=self.pcm_port
        if not sid or not c:return
        destination=self.destination.get().strip()
        if destination!='local':
            self.job(lambda:c.route(destination,sid),lambda ident:self.status.set(f'Remote request {ident:08X} queued for {destination}; not playback confirmation'))
            return
        if self.player and self.player.is_alive():
            self.status.set("Stop current playback and wait for it to close");return
        stop=threading.Event();self.stop_event=stop
        def run():
            try:
                import sounddevice as sd
                c.select(sid)
                from contextlib import closing
                with closing(c.pcm_blocks(port,stop)) as blocks:
                    with sd.RawOutputStream(samplerate=44100,channels=2,dtype="int16",latency="high") as out:
                        self.events.put(("audio","Connecting local audio…"))
                        started=False
                        for b in blocks:
                            if stop.is_set():break
                            out.write(b)
                            if not started:
                                self.events.put(("audio",f"Playing station {sid} locally"));started=True
                                try:c.note_play(sid)
                                except (OSError,ValueError) as exc:self.events.put(("audio",f"Playing; local history write failed: {exc}"))
                self.events.put(("audio","Playback stopped"))
            except Exception as exc:self.events.put(("audio",f"Audio: {exc} (install sounddevice for local playback)"))
        self.player=threading.Thread(target=run,daemon=True);self.player.start()
    def stop(self):
        destination=self.destination.get().strip()
        if destination!="local" and self.client:
            c=self.client
            self.job(lambda:c.route(destination,stop=True),lambda ident:self.status.set(f"Remote stop queued: {ident:08X}"))
        elif self.stop_event:self.stop_event.set();self.status.set("Stopping…")
    def close(self):
        if self.stop_event:self.stop_event.set()
        self.pool.shutdown(wait=False,cancel_futures=True);self.root.destroy()
def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument("--host",default="")
    a=p.parse_args();root=tk.Tk();App(root,a.host);root.mainloop()
if __name__=="__main__":main()
