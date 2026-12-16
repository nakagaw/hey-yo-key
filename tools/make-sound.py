"""「ヘイヨー」の音を計算だけで作る (録音や素材は使っていない)。
使い方: python3 tools/make-sound.py Resources/sounds/heyyo.wav
"""
import math,random,struct,wave,sys
SR=44100
def interp(pts,t):
    if t<=pts[0][0]: return pts[0][1]
    for (a,x),(b,y) in zip(pts,pts[1:]):
        if t<=b:
            u=(t-a)/(b-a); u=u*u*(3-2*u); return x+(y-x)*u
    return pts[-1][1]
class Res:
    def __init__(s): s.a=s.b=0.0
    def run(s,x,f,bw):
        r=math.exp(-math.pi*bw/SR); c=2*r*math.cos(2*math.pi*f/SR); y=(1-c+r*r)*x+c*s.a-r*r*s.b; s.b=s.a; s.a=y; return y
def voice(path,pitch,scale,stretch=1.0,vib=0.0):
    random.seed(1)
    # 時刻は秒。h - e - i - y - o - u
    T=lambda p:[(t*stretch,v) for t,v in p]
    F1=T([(0,560),(.10,560),(.24,340),(.30,290),(.40,470),(.56,450),(.72,350)])
    F2=T([(0,1800),(.10,1850),(.24,2200),(.30,2250),(.41,900),(.56,820),(.72,760)])
    F3=T([(0,2550),(.24,2850),(.30,2950),(.42,2400),(.72,2350)])
    P=T([(0,pitch),(.10,pitch*1.22),(.24,pitch*1.05),(.30,pitch*1.0),(.42,pitch*1.42),(.56,pitch*1.25),(.76,pitch*.85)])
    V=T([(0,0),(.045,0),(.08,1),(.22,.9),(.285,.5),(.36,1),(.56,.85),(.78,0)])
    A=T([(0,0),(.015,.5),(.05,.5),(.09,.03),(.78,0)])
    n=int(.80*stretch*SR); rs=[Res() for _ in range(5)]; ph=0; lp=0; out=[]; prev=0
    for i in range(n):
        t=i/SR; f0=interp(P,t)*(1+vib*math.sin(2*math.pi*6*t)); ph+=f0/SR; ph-=int(ph)
        g=(3*(ph/.6)**2-2*(ph/.6)**3) if ph<.6 else max(0,1-((ph-.6)/.16)**2) if ph<.76 else 0
        lp+=.6*(g-lp); src=lp*interp(V,t)+random.uniform(-1,1)*.22*interp(A,t)
        x=src
        for r,f,b in zip(rs,(interp(F1,t)*scale,interp(F2,t)*scale,interp(F3,t)*scale,3600*scale,4600*scale),(80,100,140,220,300)): x=r.run(x,f,b)
        out.append(x-prev); prev=x
    save(path,out)
def save(path,x):
    m=sum(x)/len(x); x=[v-m for v in x]; pk=max(map(abs,x)); k=int(.01*SR)
    for i in range(k): x[i]*=i/k; x[-1-i]*=i/k
    w=wave.open(path,'wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
    w.writeframes(b''.join(struct.pack('<h',int(v/pk*.6*32767)) for v in x)); w.close()
    print(path.split('/')[-1],round(len(x)/SR,2),'s rms',round(math.sqrt(sum((v/pk)**2 for v in x)/len(x)),2))
voice(sys.argv[1],235,1.22,.85,.01)
