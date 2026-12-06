import gzip,sys,bisect
blocks=[]  # (tStart,tEnd,qStart) for chrY->chrY forward
cur=None
for line in gzip.open(sys.argv[1],'rt'):
    f=line.split()
    if not f: continue
    if f[0]=='chain':
        cur = (f[2]=='chrY' and f[7]=='chrY' and f[9]=='+')
        t=int(f[5]); q=int(f[10]); continue
    if not cur: continue
    size=int(f[0]); blocks.append((t,t+size,q))
    if len(f)==3: t+=size+int(f[1]); q+=size+int(f[2])
blocks.sort(); starts=[b[0] for b in blocks]
out=open('markers_t2t.bed','w')
n=0
for line in open(sys.argv[2]):
    f=line.rstrip('\n').split('\t'); p=int(f[2])-1
    i=bisect.bisect_right(starts,p)-1
    if i>=0 and blocks[i][0]<=p<blocks[i][1]:
        q=blocks[i][2]+p-blocks[i][0]; out.write(f"chrY\t{q}\t{q+1}\t{f[1]}\n"); n+=1
print(n)
