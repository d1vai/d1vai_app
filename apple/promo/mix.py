"""Lays the narration over the music, which makes room for it. usage: mix.py tl_vo.json music.wav voicedir out.wav"""
import json,sys,numpy as np,soundfile as sf
from scipy.signal import butter,sosfilt,sosfiltfilt,fftconvolve
SR=48000; tl=json.load(open(sys.argv[1])); m,_=sf.read(sys.argv[2]); v=np.zeros(len(m))
bw=lambda w,t,o=2:butter(o,w,t,fs=SR,output='sos'); f=lambda x,w,t,o=2:sosfilt(bw(w,t,o),x)
for s in tl['sub']:
    if s['part']: continue
    x,_=sf.read(f"{sys.argv[3]}/{s['id']}t.wav"); x=f(x,75,'hp'); x=x+f(x,180,'lp')*.18+f(x,3800,'hp')*.22
    r=np.sqrt((x[abs(x)>.01]**2).mean()); x*=.125/r
    e=np.sqrt(sosfilt(bw(14,'lp',1),x**2).clip(1e-9)); x=np.tanh(x*np.minimum(1,(e/.11)**-.38)*1.5)*.8
    k=int(s['a']*SR); x=x[:len(v)-k]; v[k:k+len(x)]+=x
act=(np.abs(v)>.004).astype(float); act=np.convolve(act.reshape(-1,480).max(1),np.ones(45)/18,'same').clip(0,1); env=np.interp(np.arange(len(v)),np.arange(len(act))*480,act); env=sosfiltfilt(bw(2.2,'lp',1),env).clip(0,1)
mid=m-.45*sosfiltfilt(bw([900,3600],'bp',1),m,axis=0)
bed=(m*(1-env)[:,None]+mid*env[:,None])*(1-.6*env)[:,None]*.5   # .5: the score stays well under the voice
n=int(.5*SR); room=np.random.default_rng(3).normal(size=(n,2))*np.exp(-np.arange(n)/SR*13)[:,None]*.006
wet=np.stack([fftconvolve(v,f(room[:,c],[300,6000],'bp'))[:len(v)] for c in(0,1)],1)
out=bed+v[:,None]+wet*.8; sf.write(sys.argv[4],out/max(1,abs(out).max()/.97),SR,subtype='PCM_24')
db=lambda x:20*np.log10(np.sqrt((x**2).mean())+1e-9); print('voice %.1f dB, music under it %.1f dB'%(db(v[abs(v)>.01]),db(bed[env>.9])))
