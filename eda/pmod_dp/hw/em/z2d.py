#!/usr/bin/env python3
# SPDX-License-Identifier: BSL-1.0
"""2D quasi-static FD solver: odd/even mode impedance of an edge-coupled microstrip (JLC04161H-7628 F.Cu over In1 GND)."""
import numpy as np, scipy.sparse as sp, scipy.sparse.linalg as sla
E0=8.854e-12;C0=299792458.
def grade(pts,fine,mx,r=1.25):
    out=[pts[0]]
    for a,b in zip(pts,pts[1:]):
        L=b-a; 
        # geometric from both ends
        l=[];s=fine;pos=0
        while pos<L/2: l.append(pos); pos+=s; s=min(s*r,mx)
        half=np.array(l); left=half*1.0; right=L-half[::-1]
        seg=np.unique(np.round(np.concatenate([left,[L/2] if L/2-left[-1]>fine/4 else [],right]),9))
        out+=list(a+seg[1:])
    return np.array(out)
def solve(w,s,h=0.2104,er=4.4,t=0.035,mask=0.015,erm=3.8,odd=True,diel=True,h2=None,er2=4.6,coplanar=None):
    f=0.004 if s<0.4 else 0.006
    xs=[0,s/2,s/2+w,6.0]
    if coplanar: xs=[0,s/2,s/2+w,s/2+w+coplanar,6.0]
    x=grade(xs,f,0.25)
    y=grade([0,h,h+t,h+t+mask,h+4.0],f,0.25) if mask else grade([0,h,h+t,h+4.0],f,0.25)
    nx,ny=len(x),len(y)
    xc=(x[1:]+x[:-1])/2;yc=(y[1:]+y[:-1])/2
    e=np.ones((nx-1,ny-1))
    if diel:
        e[:,yc<h]=er
        if mask:
            for i,xx in enumerate(xc):
                on=s/2-mask<xx<s/2+w+mask
                e[i,(yc>h)&(yc<h+mask)]=erm
                if on: e[i,(yc>h)&(yc<h+t+mask)]=erm
    V=np.full((nx,ny),np.nan)
    V[:,0]=0;V[:,-1]=0;V[-1,:]=0
    if odd: V[0,:]=0
    X,Y=np.meshgrid(x,y,indexing='ij'); eps=1e-7
    V[(X>=s/2-eps)&(X<=s/2+w+eps)&(Y>=h-eps)&(Y<=h+t+eps)]=1
    if coplanar: V[(X>=s/2+w+coplanar-eps)&(Y>=h-eps)&(Y<=h+t+eps)]=0
    dx=np.diff(x);dy=np.diff(y)
    ep=np.zeros((nx+1,ny+1));ep[1:-1,1:-1]=e
    ex=np.pad(e,((0,0),(1,1)));ey=np.pad(e,((1,1),(0,0)))
    dyp=np.pad(dy,1);dxp=np.pad(dx,1)
    Gx=(ex[:,:-1]*dyp[:-1]+ex[:,1:]*dyp[1:])/2/dx[:,None]   # nx-1,ny
    Gy=(ey[:-1,:]*dxp[:-1,None]+ey[1:,:]*dxp[1:,None])/2/dy[None,:]
    id=np.arange(nx*ny).reshape(nx,ny)
    r=np.concatenate([id[:-1].ravel(),id[:,:-1].ravel()]);c=np.concatenate([id[1:].ravel(),id[:,1:].ravel()]);g=np.concatenate([Gx.ravel(),Gy.ravel()])
    A=sp.coo_matrix((np.concatenate([-g,-g]),(np.concatenate([r,c]),np.concatenate([c,r]))),shape=(nx*ny,)*2).tocsr()
    A=A-sp.diags(np.asarray(A.sum(1)).ravel())
    v=V.ravel();k=~np.isnan(v);u=~k
    v[u]=sla.spsolve(A[u][:,u].tocsc(),-A[u][:,k]@v[k])
    return float(v@(A@v))*E0   # per half-structure: energy -> C of one line
def modes(w,s,**k):
    o={}
    for n,odd in(('odd',True),('even',False)):
        c=solve(w,s,odd=odd,**k);c0=solve(w,s,odd=odd,diel=False,**k);o[n]=(1/(C0*np.sqrt(c*c0)),c/c0)
    return 2*o['odd'][0],o['even'][0]/2,o['odd'][1]
if __name__=='__main__':
    print('validate single w=0.4 h=.2104 wide gap: Zse~',modes(0.36,4.0)[0]/2)
    for w in(.2,.22,.25,.28,.3):
        for s in(.15,.18,.2,.22,.25,.3):
            z=modes(w,s);print(f'w {w:.2f} s {s:.2f}  Zdiff {z[0]:.1f}  Zcm {z[1]:.1f}  eeff {z[2]:.2f}   nomask {modes(w,s,mask=0)[0]:.1f}')
