"""Validate the CPU solution before loading the separate Metal snapshots."""
import numpy as np
from scipy.interpolate import CubicSpline, RectBivariateSpline
from scipy.optimize import minimize
from cavity_reference import OUTPUT


def profiles(n):
    with np.load(OUTPUT/f"{n}.npz") as data:
        psi, curl = data["psi"], data["curl"]
    u = np.gradient(psi[:,n//2], 1/n)
    v = -np.gradient(psi[n//2,:], 1/n)
    u[0],u[-1],v[0],v[-1] = 0,1,0,0
    axis = np.linspace(0,1,n+1)
    return CubicSpline(axis,u), CubicSpline(axis,v), psi, curl


def validate():
    # Botella & Peyret, Re=100, Tables 2,3,5 reflected for rightward lid.
    target = np.array([-.2140424,.1795728,-.2538030,-1.174412,-6.564094])
    errors = []
    for n in (32,64,128,256,512):
        u,v,_,curl = profiles(n)
        a,b = (f(f.derivative().roots(extrapolate=False)) for f in (u,v))
        values = np.array([min(a),max(b),min(b),curl[n//2,n//2],curl[-1,n//2]])
        print("spectral",n,values,"signed errors",values-target)
        errors.append(abs(values-target))
    if not (np.all(np.diff(errors,axis=0)<0) and
            np.all(errors[-1] < [1e-4,1e-4,1e-4,1e-3,1e-2])):
        raise ArithmeticError("inspect reference convergence before comparison")


def vortices(psi):
    """Fit local extrema only where a sign-consistent interior node exists."""
    axis = np.linspace(0,1,len(psi))
    x,y = np.meshgrid(axis,axis)
    spline = RectBivariateSpline(axis,axis,psi)
    results = []
    for sign,region in [(1,psi<0),(-1,(y<.2)&(x<.2)),(-1,(y<.2)&(x>.8))]:
        j,i = np.unravel_index(np.argmin(np.where(region,sign*psi,np.inf)),psi.shape)
        if sign*psi[j,i]>=0 or min(i,j,len(axis)-1-i,len(axis)-1-j)<1:
            results.append(None)
            continue
        bounds = [(axis[k-1],axis[k+1]) for k in (i,j)]
        scale = psi[j,i]
        fit = minimize(lambda xy: -spline.ev(xy[1],xy[0])/scale, [axis[i],axis[j]],
                       bounds=bounds,method="Nelder-Mead",options={"xatol":1e-10})
        if not fit.success or not all(a<z<b for z,(a,b) in zip(fit.x,bounds)):
            results.append(None)
        else:
            results.append(tuple(round(float(v),11) for v in (*fit.x,-fit.fun*scale)))
    return results


def rms(values):
    return float(np.sqrt(np.mean(np.square(values))))


def compare(qualify=False):
    from cavity_analysis import Grid
    stations = ([.0625,.1719,.2813,.4531,.5,.6172,.7344,.8516,.9766],
                [.0625,.1563,.2266,.5,.8047,.8594,.9063,.9531])
    ghia = ([-.04192,-.10150,-.15662,-.21090,-.20581,-.13641,.00332,.23151,.84123],
            [.09233,.16077,.17507,.05454,-.24533,-.22445,-.16914,-.08864])
    # Fixed second-order extrapolation evaluated at common physical coordinates.
    coarse = profiles(256)
    fine = profiles(512)
    cpu_core = vortices(fine[2])[0]
    differences = []
    last = None
    previous = np.full((2,4),np.inf)
    for n in (128,256,512):
        print("CPU cores",n,vortices(profiles(n)[2]))
    for n in (32,64,128,256):
        g = Grid(n)
        if last is not None:
            differences.append(last.difference(g))
            print("regional differences",last.n,n,differences[-1])
        last = g
        u = np.array(g.u).reshape(n,n+1).astype(float)
        psi = np.vstack((np.zeros(n+1),u.cumsum(axis=0)/n))
        psi[-1,:] = 0
        cores = vortices(psi)
        print("GPU cores",n,cores)
        if qualify and n == 128:
            if cores[0] is None or cpu_core is None:
                raise ArithmeticError("unresolved primary vortex")
            position = np.linalg.norm(np.subtract(cores[0][:2],cpu_core[:2]))
            strength = abs(cores[0][2]/cpu_core[2]-1)
            extrema = np.array(g.spectral_observables()[:6:2])
            spectral = abs(extrema-[-.2140424,.1795728,-.2538030])
            print("primary position, strength, spectral errors",position,strength,spectral)
            if not (position<.002 and strength<.005 and np.all(spectral<.001)):
                raise ArithmeticError("primary or spectral gate")
        for k,component in enumerate("uv"):
            q = stations[k]
            ref = fine[k](q)
            correction = (ref-coarse[k](q))/3
            extrap = ref+correction
            native = (np.arange(n)+.5)/n
            line = np.array(g.lines[k][n//2])
            gpu = np.interp(q,native,line)
            profile = fine[k](native)
            profile_ext = profile+(profile-coarse[k](native))/3
            errors = np.array([rms(gpu-ref),rms(gpu-extrap),rms(line-profile),rms(line-profile_ext)])
            print("RMS",n,component,"stations: Ghia, CPU512, extrap; full: CPU512, extrap",
                  *(f"{e:.9g}" for e in (rms(gpu-ghia[k]),*errors)))
            if not np.all(errors < previous[k]):
                raise ArithmeticError(f"nondecreasing profile error {n} {component}")
            previous[k] = errors
            if qualify:
                for x,target,value in zip(q,ghia[k],gpu,strict=True):
                    print("Ghia",n,component,x,target,value,value-target,abs(value-target))
                print("maximum",max(abs(gpu-ghia[k])))
                if n == 128 and not (np.all(errors<.001) and rms(gpu-ghia[k])<.03):
                    raise ArithmeticError(f"128 profile limits {component}")
            if n == 256:
                print("CPU vs Ghia, correction RMS",rms(ref-ghia[k]),rms(correction))
                for row in zip(q,ghia[k],gpu,ref,extrap,gpu-extrap,ghia[k]-extrap):
                    print(component,*(f"{value:.9f}" for value in row))
                # Reproduce the investigation, not a replacement qualification rule.
                if not qualify and not (np.all(abs(gpu-ref)<abs(gpu-ghia[k])) and
                        np.all((gpu-ghia[k])*(ref-ghia[k])>0)):
                    raise ArithmeticError(f"station comparison changed for {component}")
        # Wall curl from one-sided quadratic derivative through imposed speed.
        v = np.array(g.v).reshape(n+1,n).astype(float)
        walls = [n*(8-9*u[-1]+u[-2])/-3, n*(u[1]-9*u[0])/3,
                 n*(9*v[:,0]-v[:,1])/3, n*(v[:,-2]-9*v[:,-1])/3]
        curl = fine[3]
        targets = [curl[-1],curl[0],curl[:,0],curl[:,-1]]
        indices = np.arange(n//8,7*n//8+1)
        print("wall curl RMS central 75% top bottom left right",n,
              *(rms(w[indices]-target[indices*(512//n)]) for w,target in zip(walls,targets)))
        print("mid-lid",n,walls[0][n//2],curl[-1,256])
    orders = {name:np.log2(differences[-2][name]/value)
              for name,value in differences[-1].items()}
    print("finest orders",orders)
    if qualify and not orders["interior"]>=1.8:
        raise ArithmeticError("interior order")


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument("--qualify",action="store_true")
    validate()
    compare(parser.parse_args().qualify)
