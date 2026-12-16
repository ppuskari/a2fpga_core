"""Client-owned A2RADIO profiles. No gateway persistence or profile RPC."""
import json, os, tempfile, threading
_LOCK=threading.RLock()
from pathlib import Path

def default_path():
    if os.name=="nt":
        root=Path(os.environ.get("LOCALAPPDATA",str(Path.home())))
    elif __import__("sys").platform=="darwin":
        root=Path.home()/"Library"/"Application Support"
    else:
        root=Path(os.environ.get("XDG_CONFIG_HOME",str(Path.home()/".config")))
    return root/"A2RADIO"/"profiles.json"

class Profiles:
    def __init__(self,path=None):
        self.path=Path(path) if path else default_path()
    def load(self):
        if not self.path.exists():return {"version":1,"gateways":{}}
        data=json.loads(self.path.read_text(encoding="utf-8"))
        if data.get("version")!=1 or not isinstance(data.get("gateways"),dict):raise ValueError("invalid local profile file")
        return data
    def get(self,key,view):
        return list(self.load()["gateways"].get(key,{}).get(view,[]))
    def change(self,key,sid,view,enabled=True):
        with _LOCK:
            self._change(key,sid,view,enabled)
    def _change(self,key,sid,view,enabled):
        if not 1<=sid<=0xffffffff or view not in ("favorites","history"):raise ValueError("invalid local profile change")
        data=self.load()
        profile=data["gateways"].setdefault(key,{"favorites":[],"history":[]})
        ids=profile[view]
        if view=="history":ids[:]=[sid]+[i for i in ids if i!=sid];del ids[32:]
        elif enabled and sid not in ids:
            if len(ids)>=128:raise ValueError("favorites full")
            ids.append(sid)
        elif not enabled and sid in ids:ids.remove(sid)
        self._write(data)
    def _write(self,data):
        self.path.parent.mkdir(parents=True,exist_ok=True)
        fd,tmp=tempfile.mkstemp(prefix="profiles.",dir=self.path.parent)
        try:
            with os.fdopen(fd,"w",encoding="utf-8") as f:
                json.dump(data,f,indent=2);f.flush();os.fsync(f.fileno())
            os.replace(tmp,self.path)
        finally:
            if os.path.exists(tmp):os.unlink(tmp)

    def settings(self,key):
        with _LOCK:
            return dict(self.load()["gateways"].get(key,{}).get("settings",{}))
    def save_settings(self,key,**settings):
        allowed={"view","query","destination","filter","sort","reverse"}
        with _LOCK:
            data=self.load()
            p=data["gateways"].setdefault(key,{"favorites":[],"history":[]})
            p.setdefault("settings",{}).update({k:v for k,v in settings.items() if k in allowed})
            self._write(data)
    def locator(self,key,sid):
        with _LOCK:
            return self.load()["gateways"].get(key,{}).get("locators",{}).get(str(sid))
    def remember(self,key,row,view,query):
        sid=int(row["id"])
        if not 1<=sid<=0xffffffff or view not in ("catalog","radio-browser","internet-radio"):return
        with _LOCK:
            data=self.load()
            p=data["gateways"].setdefault(key,{"favorites":[],"history":[]})
            # Persist only entries actually in a client-owned list.
            if sid not in p["favorites"] and sid not in p["history"]:return
            loc=p.setdefault("locators",{})
            loc[str(sid)]={"id":sid,"name":str(row["name"])[:128],"genre":str(row.get("genre",""))[:80],"bitrate":int(row.get("bitrate",0)),"view":view,"query":str(query)[:61]}
            keep={str(i) for i in p["favorites"]+p["history"]}
            p["locators"]={k:v for k,v in loc.items() if k in keep}
            self._write(data)
