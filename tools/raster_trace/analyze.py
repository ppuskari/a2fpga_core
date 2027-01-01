import csv, collections, sys
counts=collections.Counter()
modes=collections.Counter()
frames=collections.Counter()
rows=collections.Counter()
with open(sys.argv[1]) as f:
    for r in csv.DictReader(f):
        a=int(r["address"],16)&0xfff
        v=int(r["value"],16)
        t,b=int(r["tick"]),int(r["vbl_tick"])
        y,x=divmod((t>>16)-(b>>16),65)
        counts[r["op"],hex(a)]+=1
        if r["op"]=="W" and a==0x29: modes[v,y,x]+=1
        if r["op"]=="W" and a==0x34 and b:
            frames[b]+=1
            rows[b,y]+=1
print("Access counts:",counts)
print("Mode transitions (value,line,slow-cycle):",modes.most_common(30))
print("Peak frame border writes:",frames.most_common(10))
print("Peak line border writes:",rows.most_common(10))
