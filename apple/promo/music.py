import json,sys,numpy as np,soundfile as sf
from scipy.signal import butter,sosfilt,fftconvolve
from numba import njit
"""The score, made from scratch: 96 bpm, cut to the scenes. usage: music.py timeline.json out.wav"""
tl=json.load(open(sys.argv[1])); mode=tl['mode']; MU=mode=='mu'; SC=tl['scenes']; SR=48000; B=2.5; bt=B/4; T=tl['total']+3
N=int(T*SR); rng=np.random.default_rng(7)
bus={k:np.zeros((N,2)) for k in('pad','keys','arp','bass','drum','fx')}; send=np.zeros((N,2))
def put(b,t,x,g=1,pan=0,rev=0.):
    if x.ndim==1: x=np.stack([x*np.cos((pan+1)*np.pi/4),x*np.sin((pan+1)*np.pi/4)],1)*1.2
    i=int(t*SR); 
    if i<0 or i>=N: return
    x=x[:N-i]*g; bus[b][i:i+len(x)]+=x
    if rev: send[i:i+len(x)]+=x*rev
def f(m): return 440*2**((m-69)/12)
def filt(x,lo=None,hi=None,o=2):
    if lo: x=sosfilt(butter(o,lo,'hp',fs=SR,output='sos'),x,axis=0)
    if hi: x=sosfilt(butter(o,hi,'lp',fs=SR,output='sos'),x,axis=0)
    return x
from functools import lru_cache
@lru_cache(None)
def piano(m,d,v):
    n=int((d+1.6)*SR); t=np.arange(n)/SR; fr=f(m); x=np.zeros(n)
    for k in range(1,12):
        fk=fr*k*np.sqrt(1+.0004*k*k)
        if fk>9000: break
        a=np.exp(-(k-1)*(1.05-.45*v))/(1+.1*k); 
        for det in(-.0006,.0007): x+=a*np.sin(2*np.pi*fk*(1+det)*t+k)*(.7*np.exp(-t*(1.3+.5*k)*(fr/300)**.4)+.3*np.exp(-t*.5*(1+k*.3)))
    x*=np.minimum(1,t/.006); x*=np.where(t>d,np.exp(-(t-d)*5),1)
    h=filt(rng.normal(size=n)*np.exp(-t*90),200,1800)*.25*v
    return (x*.32+h)*v
@lru_cache(None)
def pluck(m,d,br):
    n=int(d*SR); t=np.arange(n)/SR; fr=f(m)
    return np.sin(2*np.pi*fr*t+br*np.exp(-t*14)*np.sin(2*np.pi*fr*2*t))*np.exp(-t*6)*np.minimum(1,t/.003)*.5
@lru_cache(None)
def bell(m,d):
    n=int(d*SR); t=np.arange(n)/SR; fr=f(m); return sum(a*np.sin(2*np.pi*fr*r*t)*np.exp(-t*k) for r,a,k in((1,1,1.6),(2.76,.45,3),(5.4,.2,6),(8.9,.08,9)))*.3*np.minimum(1,t/.002)
def pad(ms,d,cut,att=.6,rel=1.6):
    n=int((d+rel)*SR); t=np.arange(n)/SR; out=np.zeros((n,2))
    for m in ms:
        for c,dets in enumerate(((-.0035,.0012,.004),(-.004,-.0008,.0031))):
            for q in dets:
                fr=f(m)*(1+q); ph=rng.random()*6.28
                for k in range(1,14):
                    if fr*k>7000: break
                    out[:,c]+=np.sin(2*np.pi*fr*k*t+ph*k)/k/(1+(fr*k/cut)**2)
    e=np.minimum(1,t/att)*np.where(t>d,np.maximum(0,1-(t-d)/rel)**2,1); return out*e[:,None]*.035
def bassn(m,d,drive=1.):
    n=int(d*SR); t=np.arange(n)/SR; x=np.sin(2*np.pi*f(m)*t)+.35*np.sin(4*np.pi*f(m)*t); e=np.minimum(1,t/.008)*np.minimum(1,(d-t)/.05).clip(0); return np.tanh(x*1.3*drive)*e*.5
def kick(v=1):
    t=np.arange(int(.4*SR))/SR; p=2*np.pi*np.cumsum(47+130*np.exp(-t*38))/SR; return (np.sin(p)*np.exp(-t*9)+filt(rng.normal(size=len(t))*np.exp(-t*300),1500)*.25)*v
def clap(v=1):
    t=np.arange(int(.35*SR))/SR; e=sum(np.where(t>=o,np.exp(-(t-o)*k),0) for o,k in((0,180),(.011,180),(.022,17))); return filt(rng.normal(size=len(t))*e,900,7000)*.5*v
def hat(v=1,k=70):
    t=np.arange(int(.25*SR))/SR; return filt(rng.normal(size=len(t))*np.exp(-t*k),7000)*.35*v
def rim(v=1):
    t=np.arange(int(.09*SR))/SR; return (np.sin(2*np.pi*1750*t)+.6*np.sin(2*np.pi*2630*t))*np.exp(-t*75)*.3*v
def whoosh(d,up=True):
    n=int(d*SR); t=np.arange(n)/n; x=rng.normal(size=(n,2)); a=filt(x,300,900);b=filt(x,900,3500);c=filt(x,3000,9000); s=t if up else 1-t
    e=(s**2.2 if up else (1-t)**2*np.minimum(1,t*30)); return (a*(1-s)[:,None]+b*(np.sin(np.pi*s))[:,None]+c*(s**2)[:,None]*.6)*e[:,None]*.5
def click(v=1):
    t=np.arange(int(.05*SR))/SR; return (np.sin(2*np.pi*2100*t)*np.exp(-t*190)+filt(rng.normal(size=len(t))*np.exp(-t*420),1500)*.7)*.32*v
def tick(v=1):
    t=np.arange(int(.03*SR))/SR; return filt(rng.normal(size=len(t))*np.exp(-t*300),1200,6500)*.35*v
def boom(v=1):
    t=np.arange(int(2.6*SR))/SR; return np.sin(2*np.pi*np.cumsum(38+34*np.exp(-t*6))/SR)*np.exp(-t*1.7)*v
def heart(t,v=1):
    for o,g in((0,1),(.27,.65)):
        x=np.arange(int(.3*SR))/SR; put('drum',t+o,np.sin(2*np.pi*np.cumsum(46+22*np.exp(-x*30))/SR)*np.exp(-x*13)*np.minimum(1,x/.006),g*v)
P=[([59,66,69,74],35),([55,62,66,69],31),([57,62,66,76],38),([57,64,69,71],33)]   # Bm7 Gmaj9 D/F# A
P2=[([55,62,66,69],31),([57,64,69,73],33),([59,66,69,74],35),([57,62,66,74],38)]  # G A Bm D
S=lambda n:SC[n]['t']; E=lambda n:S(n)+SC[n]['d']
def prog(t,p=P): return p[int(round(t/B))%4]
lead=[78,76,74,69,71,74,73,69]
def arp(a,b,g,br=1.6,p=P,step=.5,oct=12,dens=None):
    t=a;i=0
    while t<b-.01:
        ch,_=prog(np.floor(t/B+1e-6)*B,p); seq=[0,2,1,3,2,1,3,0]; m=ch[seq[i%8]]+oct+(12 if i%8==6 else 0)
        if dens is None or dens[i%len(dens)]:
            v=g*(1 if i%4==0 else .7); x=pluck(m,.7,br); put('arp',t,x,v,.55*np.sin(i*1.7),.35); put('arp',t+bt*.75,x,v*.3,-.6*np.sin(i*1.7),.3)
        t+=bt*step;i+=1
def chords(a,b,g,cut,p=P,oct=0):
    t=a
    while t<b-.01: put('pad',t,pad([m+oct for m in prog(t,p)[0]],B,cut),g,rev=.35); t+=B
def bass(a,b,g,p=P,pat=((0,1.4),(1.5,.45),(2.5,1.2))):
    t=a
    while t<b-.01:
        for o,l in pat: put('bass',t+o*bt,bassn(prog(t,p)[1],l*bt),g)
        t+=B
kicks=[]
def drums(a,b,lv):  # lv 1 light, 2 groove, 3 full
    t=a;k=0
    while t<b-.01:
        for s in range(16):
            u=t+s*bt/4; sw=bt*.028 if s%2 else 0
            if s in((0,8) if lv==1 else (0,7,10) if lv==2 else (0,4,8,12)) : put('drum',u,kick(),.62 if lv>1 else .42); kicks.append(u)
            if lv>=2 and s in(4,12): put('drum',u,clap(),.34 if lv==2 else .42,.05,.22)
            if lv==1 and s in(4,12): put('drum',u,rim(),.35,.2,.3)
            if s%2==0 or lv==3: put('drum',u+sw,hat(1,38 if (s%4==2 and lv==3) else 85),(.13 if s%4==2 else .07)*(1 if lv>1 else .6),.3 if s%4 else -.25)
        if k%4==3 and lv>=2:
            for s,g in((13,.1),(14,.16),(15,.24)): put('drum',t+s*bt/4,clap(.8),g,.15,.2)
        t+=B;k+=1
def mel(a,notes,g=.5,rev=.5):
    for o,m,d in notes: put('keys',a+o*bt,piano(m,d*bt,.6),g,.12*np.sin(m),rev)
def riser(t,d,g=.3): put('fx',t-d,whoosh(d),g,rev=.3)
def hit(t,g=.5): put('fx',t,boom(),g,rev=.15); put('fx',t,whoosh(1.4,False),g*.45,rev=.4)
full=1.25 if MU else .8
# --- noise: a crowd of notification sounds
t0=S('noise'); put('pad',t0,pad([35,47,54],14.4,500,3,.5),1.3,rev=.4); put('pad',t0+7.5,pad([48,53,59],6.9,900,4,.3),.8,rev=.4)
for i in range(24): put('drum',t0+i*bt,rim(),.10+.006*i,.4*(-1)**i,.4)
ap=[.625,1.875,3.125,4.375,5.625,6.875,8.125,9.375,10.625]
for i,a in enumerate(ap): put('fx',t0+a,bell([74,81,77,86,75,82,78,89,80][i],1.2),.2,(-1)**i*.6,.5)
for i in range(30):
    a=5+9.3*np.sqrt(rng.random()); put('fx',t0+a,bell(int(rng.choice([72,75,78,81,84,87,90])),.6),.045+.007*(a-5),rng.uniform(-.9,.9),.4)
for i in range(6): heart(t0+9.4+i*bt*1.5,.4)
riser(S('title'),3.2,.42)
# --- title
a=S('title'); hit(a,.75); mel(a,[(0,47,6),(0,59,6),(0,66,6),(0,69,5),(2,74,4),(4,78,4),(6,76,4),(8,55,6),(8,62,6),(8,66,5),(8,74,5),(11,73,2),(12,69,4),(14,71,3)],.62)
chords(a,E('title'),.8,1100); arp(a+5,E('title'),.10,1); riser(E('title'),2.2,.2)
# --- size
a=S('size'); e=E('size'); chords(a,e,.65,1500); arp(a,e,.17,1.4); drums(a+B,a+2*B,1); drums(a+2*B,e,1 if not MU else 2); bass(a+2*B,e,.34)
mel(a,[(0,78,3),(3,76,1),(4,74,3),(8,69,4)],.42)
for i in range(4): put('fx',a+7.5+i*bt,boom(),.16+.05*i); put('keys',a+7.5+i*bt,piano([62,57,54,47][i],2,.8),.42,0,.4)
put('fx',a+12.5,bell(86,2.5),.16,0,.6)
# --- import: conversations pour in
a=S('import'); e=E('import'); chords(a,e,.6,1700); arp(a,e,.16,1.7); drums(a,e,1 if not MU else 2); bass(a,e,.38)
for i in range(19): put('fx',a+5.35+i*.125,bell([74,76,78,81,83,86][i%6]+(12 if i>11 else 0),.7),.05+.003*i,-.7+.07*i,.5)
put('fx',a+8.42,bell(90,2),.16,0,.6)
for x in(1.93,5.3): put('fx',a+x,click(),.5,0,.12)
if MU: mel(a,[(0,74,2),(2,76,2),(4,78,3),(8,81,2),(10,78,2),(12,76,3)],.36)
# --- ask
a=S('ask'); e=E('ask'); chords(a,e,.6,1800); arp(a,e,.16,1.9); drums(a,e,2); bass(a,e,.42)
if MU: mel(a+5,[(0,78,1.5),(1.5,76,.5),(2,74,2),(4,71,1.5),(5.5,73,.5),(6,69,2),(8,78,1.5),(9.5,81,.5),(10,76,2)],.42)
# --- access: the groove opens up; each permission rings
a=S('access'); e=E('access'); chords(a,e,.66,2000,P2); arp(a,e,.16,2,P2); drums(a,e,2); bass(a,e,.42,P2); put('fx',a+2.9,bell(81,1.4),.12,0,.5)
for x,n in((8.55,81),(10.1,86)): put('fx',a+x,bell(n,2.4),.2,.1,.6)
if MU: mel(a,[(0,71,3),(4,74,2),(6,76,2),(8,78,3),(12,74,2),(14,73,2),(16,74,4)],.36)
# --- voice: everything thins out around one key
a=S('voice'); e=E('voice'); hit(a+2.45,.4); put('fx',a+1.0,whoosh(1.4,False),.25,rev=.4); chords(a,e,.62,1300)
arp(a+2*B,e,.12,1.2); drums(a+4*B,e,2 if MU else 1); bass(a+4*B,e,.36)
def keydown(t,v=1):
    x=np.arange(int(.16*SR))/SR; put('fx',t,(np.sin(2*np.pi*(150-60*x/.16)*x)*np.exp(-x*38)+filt(rng.normal(size=len(x))*np.exp(-x*260),900,6000)*.8)*.75*v,1,-.25,.16)
def keyup(t): put('fx',t,tick(.8),.5,-.25,.12)
for d,u in((3,6.55),(9.75,9.9),(10.3,12.5),(16,16.13),(16.33,16.46),(16.66,16.79)): keydown(a+d); keyup(a+u)
for d,u in((3.02,6.55),(10.32,12.5)): put('pad',a+d,pad([66,73],u-d,1500,.25,.4),.55,.1,.4)
for x,n in((6.8,86),(12.75,86),(18.0,83),(19.55,86),(20.95,90)): put('fx',a+x,bell(n,1.3),.13,.35,.5)
for i in range(12): put('drum',a+.98+i*.055+rng.uniform(0,.03),tick(rng.uniform(.5,1)),.35,rng.uniform(-.6,.6),.2)
if MU: mel(a,[(4,74,3),(8,78,3),(12,76,3),(16,74,2),(18,71,2),(20,69,4),(26,78,2),(28,81,3),(32,78,2)],.34,.6)
# --- agents, switch, usage
a=S('agents'); chords(a,E('usage'),.6,2000); arp(a,E('usage'),.16,2.1); bass(a,E('agents'),.42); drums(a+0,a+B*2,1); drums(a+B*2,E('switch'),3 if MU else 2); drums(S('usage'),E('usage'),1); bass(S('switch'),E('usage'),.42)
nm=([.625,1.25*1.5,3.125,4.375] if MU else [.6,2.0,3.2,4.4])
for i,x in enumerate(nm): put('fx',a+x,bell([74,78,81,86][i],1.6),.2,[-.4,.4,-.2,.2][i],.5); put('drum',a+x,clap(),.18,0,.3)
for i in range(5): put('fx',a+6.25+i*bt/2,bell([78,81,83,85,90][i],1),.12,-.6+.3*i,.5)
mel(S('switch'),[(0,74,2),(2,76,1),(3,78,3),(8,81,2),(10,78,2),(12,76,3),(16,74,2),(18,71,2),(20,69,3)],.4 if MU else .22)
# --- operate: two things at once, two rhythms
a=S('operate'); e=E('operate'); chords(a,e,.62,1900); arp(a,e,.15,1.8); bass(a,e,.38); drums(a,e,2 if MU else 1)
for i in range(9):
    for k in range(5): put('fx',a+1.62+i*.78+k*.07,tick(.8),.3,-.5,.08)
    put('fx',a+1.6+i*.78+.55,bell(78+[0,3,5,8,12,8,5,3,0][i],.9),.055,-.4,.5)
if MU: mel(a,[(0,74,3),(4,76,3),(8,78,3),(12,73,3)],.34)
# --- sim: bright, a little higher
a=S('sim'); e=E('sim'); chords(a,e,.62,2400,P2); arp(a,e,.17,2.3,P2); bass(a,e,.42,P2); drums(a,e,2)
if MU: mel(a,[(0,78,1.5),(1.5,81,.5),(2,83,2),(4,81,2),(8,78,1.5),(9.5,81,.5),(10,86,2),(12,83,3),(16,81,3)],.36)
# --- three, relay, panel, tabs: the busiest part of the day
a=S('three'); riser(a,1.8,.28); hit(a,.4); e=E('tabs'); chords(a,e,.72,2600,P2); arp(a,e,.17,2.4,P2,.25 if MU else .5); drums(a,e,3 if MU else 2); bass(a,e,.46,P2,((0,.9),(1,.45),(1.75,.7),(2.5,.45),(3,.9)))
mel(a,[(o+k*16,m,d) for k in range(4 if MU else 1) for o,m,d in((0,78,1.5),(1.5,78,.5),(2,76,1),(3,74,1),(4,81,3),(8,78,1.5),(9.5,76,.5),(10,74,1),(11,76,1),(12,69,3))],.42 if MU else .2)
r=S('relay')
for x,up in((4.85,1),(9.75,0)):
    put('fx',r+x,whoosh(.9,False),.2,-.5 if up else .5,.4)
    for i,n in enumerate((78,81,85) if up else (85,81,78)): put('fx',r+x+.55+i*.12,bell(n,1.6),.15,(-.5+.5*i)*(1 if up else -1),.6)
for i,x in enumerate((1.5,2.32,3.08,4,5.88)):
    keydown(S('tabs')+x,.8); put('fx',S('tabs')+x+.06,bell([90,86,83,81,74][i],.8),.12,.3,.4)
put('fx',S('tabs')+8.7,bell(86,2),.18,-.4,.6)
# --- bg: things pile up, the music drags and stops; then the whole band, on the beat
a=S('bg'); snap=a+5*B
put('pad',a,pad([35,47],11,420,1.2,.2),1.1,rev=.4); put('pad',a+2*B,pad([48,53,59],6.0,700,2.6,.15),.75,rev=.35); put('pad',a+3*B,pad([60,65,66],3.6,1100,2.4,.1),.45,rev=.35)
for x in(2.57,3.47,4.37): put('drum',a+x,rim(),.55,0,.4)
at=4.6+6.3*(np.arange(110)/110)**.62
for i,x in enumerate(at): put('drum',a+x+.42,rim(rng.uniform(.5,1)),.16+.0012*i,rng.uniform(-.9,.9),.3); (i%4==0) and put('fx',a+x,bell(int(rng.choice([71,72,77,78,83,84])),.4),.035+.0004*i,rng.uniform(-.8,.8),.3)
for i in range(7): heart(a+5+i*.9,.35+.05*i)
riser(snap,1.1,.5); hit(snap,.95); put('fx',snap,bell(86,3.5),.24,0,.7)
e=E('bg'); chords(snap,e,.75,2500,P2); arp(snap,e,.17,2.3,P2); bass(snap,e,.44,P2); drums(snap,e,3 if MU else 2)
if MU: mel(snap,[(0,78,1.5),(1.5,78,.5),(2,76,1),(3,74,1),(4,81,3),(8,78,1.5),(9.5,76,.5),(10,74,1),(11,76,1),(12,81,3),(16,86,3)],.42)
# --- close: the window shuts, a pulse remains
a=S('close'); chords(a,a+2.5,.5,900); mel(a,[(0,71,3),(2,66,3)],.4,.7)
c=a+3.75; put('fx',c,boom(),.6); put('fx',c,click(),.5,0,.6); put('fx',c-.6,whoosh(.6,False),.22)
put('pad',c+1.2,pad([47,54,62],7,520,2.5,1.5),.95,rev=.5)
for i in range(6): heart(c+1.25+i*1.25,.6); 
for i in range(12): put('arp',c+1.25+i*bt,pluck([71,74,78,81][i%4]+(12 if i>7 else 0),.6,.8),.03+.012*i,.6*(-1)**i,.6)
o=a+12.5; riser(o,2,.28); hit(o,.45); chords(o,E('close'),.75,2000,P2); arp(o,E('close'),.17,1.8,P2); bass(o,E('close'),.36,P2); drums(o,E('close'),2 if MU else 1)
# --- night, local
a=S('night'); e=E('local'); chords(a,e,.55,800); 
for i in range(int((e-a)/bt)):
    if [1,0,1,1,0,1,0,0][i%8]: put('arp',a+i*bt,bell([78,83,86,81,85,90,81,78][i%8],1.8),.075,.6*np.sin(i),.7)
for i in range(9): heart(a+i*2.5,.3)
if MU: drums(a+2*B,e,1); bass(a+2*B,e,.3)
for x in(1.25,): put('fx',a+x,bell(66,3),.12,0,.8)
mel(S('local'),[(0,74,3),(4,73,3),(8,69,3),(12,71,3)],.3,.8); riser(e,2.5,.25)
# --- dawn
a=S('dawn'); hit(a,.5); chords(a,a+5,.75,2200,P2); arp(a,a+5,.18,2,P2,.25 if MU else .5); drums(a,a+5,3 if MU else 2); bass(a,a+5,.44,P2); riser(a+5,2,.45)
b=a+5; hit(b,.9); put('fx',b,bell(74,4),.25,0,.7)
for k,(ch,r) in enumerate([([62,66,69,74],38),([59,66,69,74],35),([55,62,66,71],31),([57,62,64,69],33),([62,66,69,74,78],38)]):
    u=b+k*B; d=B if k<4 else 3.4; put('pad',u,pad(ch,d,2600,.25 if k==0 else .5,2.2),1.05,rev=.45); put('bass',u,bassn(r,d*.98),.4)
    if k<4: arp(u,u+B,.13,1.5,[(ch,r)]*4)
if MU: drums(b,b+7.5,3)
else: drums(b,b+5,1)
mel(b,[(0,78,3),(3,76,1),(4,74,4),(8,81,3),(11,78,1),(12,76,4),(16,74,3),(18,86,5),(19,81,5),(20,74,5)],.5,.6)
# --- interface sounds, at the recorded clicks
for s,xs in dict(ask=[1.2,6.1],access=[2.9,4.88,6,7.85,9.4,11.55],sim=[2.22,6.98,8.17,9.3],tabs=[7.66,8.64],bg=[21.93,23.98],switch=[2.0,3.8,5.2,8.8],usage=[1.2],three=[3.2,5.4,7.6],panel=[6.8,8.9],night=[2.75],local=[1.8,3.6,5.2]).items():
    for x in xs: put('fx',S(s)+x,click(),.5,0,.12)
def typing(t,n,d=.045):
    for i in range(n): put('fx',t+i*d+rng.uniform(0,.01),tick(rng.uniform(.6,1)),.32,rng.uniform(-.15,.15),.05)
typing(S('ask')+3.9,25); typing(S('switch')+6.6,33); typing(S('panel')+10.4,13); typing(S('sim')+9.5,40); typing(S('local')+6.8,26)
# --- mix
t=np.arange(N)/SR; duck=np.ones(N)
for k in kicks:
    i=int(k*SR); n=int(.32*SR); s=1-.42*np.exp(-np.arange(n)/SR*11); duck[i:i+n]=np.minimum(duck[i:i+n],s[:max(0,N-i)])
ir=rng.normal(size=(int(3.2*SR),2))*np.exp(-np.arange(int(3.2*SR))/SR*2.1)[:,None]; ir=filt(ir,250,5200); ir[:int(.02*SR)]*=.2; ir/=np.sqrt((ir**2).sum(0))
wet=np.stack([fftconvolve(send[:,c],ir[:,c])[:N] for c in(0,1)],1)
g=dict(pad=1.,keys=.95,arp=1.,bass=.9,drum=full,fx=.9)
mx=sum(bus[k]*g[k]*(duck[:,None] if k in('pad','arp','bass') else 1) for k in bus)+wet*.8*(.5+.5*duck)[:,None]
mx=filt(mx,28); 
# the band leaves room when the window has closed
end=int((tl['total']-2.2)*SR); fo=np.ones(N); fo[end:]=np.linspace(1,0,N-end)**2*1; fo[int(tl['total']*SR):]=0; fo[int((tl['total']-.35)*SR):int(tl['total']*SR)]*=np.linspace(1,0,int(tl['total']*SR)-int((tl['total']-.35)*SR)); mx*=fo[:,None]
ga,gb,gs=[int((S('bg')+q)*SR) for q in(8.6,11.2,12.44)]; L=gb-ga; u=np.arange(L)/L; src=ga+np.cumsum(1-.86*u**1.6)
drag=np.stack([np.interp(src,np.arange(N),mx[:,c]) for c in(0,1)],1)*(1-u**5*.75)[:,None]; keep=mx[gb:gs].copy(); mx[ga:gb]=drag; mx[gb:gs]=keep*np.linspace(0,1,gs-gb)[:,None]**3*.5
mx=np.tanh(mx*1.15)*.85; mx=mx[:int(tl['total']*SR)]; print(mode,'peak',abs(mx).max()); 
for n in SC: a,b=int(S(n)*SR),int(E(n)*SR); print(n,'%.1f dB'%(20*np.log10(np.sqrt((mx[a:b]**2).mean())+1e-9)))
sf.write(sys.argv[2],mx,SR,subtype='PCM_24')
