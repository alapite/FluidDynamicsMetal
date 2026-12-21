"""Read native MAC fields saved by cavity_grids.py on Apple Silicon."""
from array import array
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / ".build/vision/V7/grids"


class Grid:
    def __init__(self, n):
        self.n = n
        data = array("f", (ROOT / f"{n}.bin").read_bytes())
        assert len(data) == 2*n*(n+1) and all(map(math.isfinite, data))
        self.u, self.v = data[:n*(n+1)], data[n*(n+1):]
        # Orient both components with the tangential index running first.
        self.lines = [[self.u[i::n+1] for i in range(n+1)],
                      [self.v[i*n:(i+1)*n] for i in range(n+1)]]
        assert all(not any(line) for lines in self.lines for line in (lines[0], lines[n]))
        self.energy = math.fsum(x*x for x in data)/(2*n*n)
        # Integrate u vertically from the bottom and independently -v from the left.
        psi = [[0.]*(n+1) for _ in range(n+1)]
        mismatch = 0.
        for j in range(1,n+1):
            horizontal = 0.
            for i in range(1,n+1):
                psi[j][i] = psi[j-1][i]+self.u[(j-1)*(n+1)+i]/n
                horizontal -= self.v[j*n+i-1]/n
                mismatch = max(mismatch,abs(horizontal-psi[j][i]))
        self.mismatch = mismatch
        z,j,i = min((v,j,i) for j,row in enumerate(psi) for i,v in enumerate(row))
        assert 0<i<n and 0<j<n
        a,b = psi[j][i+1],psi[j][i-1]
        c,d = psi[j+1][i],psi[j-1][i]
        xx,yy = a+b-2*z,c+d-2*z
        xy = (psi[j+1][i+1]-psi[j+1][i-1]-psi[j-1][i+1]+psi[j-1][i-1])/4
        det = xx*yy-xy*xy
        assert xx>0 and det>0
        x,y = (a-b)/2,(c-d)/2
        dx,dy = (xy*y-yy*x)/det,(xy*x-xx*y)/det
        assert max(abs(dx),abs(dy))<1
        self.core = ((i+dx)/n,(j+dy)/n,z+(dx*x+dy*y)/2)

    def difference(self, fine):
        """Restrict by averaging the two fine normal velocities on each coarse face."""
        n = self.n
        assert fine.n == 2*n
        sums = {name:[] for name in ("all","interior","wall","corner","wall_ex_corner",
                                     "lid_corners","bottom_corners")}
        for axis,(coarse, refined) in enumerate(zip(self.lines, fine.lines)):
            for i,line in enumerate(coarse):
                for j,x in enumerate(line):
                    a,b = refined[2*i][2*j:2*j+2]
                    square = (x-(a+b)/2)**2
                    # Dual volume of a boundary face is half an interior volume.
                    weight = 0.5 if i in (0,n) else 1.
                    distances = [min(i,n-i), min(j+.5,n-j-.5)]
                    names = ["all"]
                    if min(distances)>=n/8:
                        names.append("interior")
                    else:
                        names.extend(["wall","corner" if max(distances)<n/8 else "wall_ex_corner"])
                        if max(distances)<n/8:
                            y = j+.5 if axis == 0 else i
                            names.append("lid_corners" if y>n/2 else "bottom_corners")
                    for name in names:
                        sums[name].append((square*weight,weight))
        return {k:math.sqrt(sum(a for a,b in v)/sum(b for a,b in v)) for k,v in sums.items()}


    def spectral_observables(self):
        n = self.n
        u,v = (lines[n//2] for lines in self.lines)

        def extremum(line, choose):
            k = choose(range(n),key=line.__getitem__)
            assert 0<k<n-1
            left,mid,right = line[k-1:k+2]
            delta = (left-right)/(2*(left+right-2*mid))
            return mid+delta*(right-left)/4, (k+.5+delta)/n

        k = n//2
        curl = n*((v[k]-v[k-1])-(u[k]-u[k-1]))
        # At the lid v is identically zero. Differentiate the quadratic
        # through the imposed speed and the first two interior u samples.
        lid = -n*(8-9*u[-1]+u[-2])/3
        return (*extremum(u,min),*extremum(v,max),*extremum(v,min),curl,lid)


def estimate(values):
    a,b,c = values[-3:]
    if not (0 < abs(c-b) < abs(b-a) and (c-b)*(b-a)>0):
        return "nonmonotone or unresolved"
    p = math.log2((b-a)/(c-b))
    correction = (c-b)/(2**p-1)
    return f"p={p:.4f} extrapolated={c+correction:.9g} GCI_abs={1.25*abs(correction):.4g}"


if __name__ == "__main__":
    grids = [Grid(n) for n in (32,64,128,256)]
    for g in grids:
        print(g.n, "energy", g.energy, "core", g.core, "path mismatch",g.mismatch)
    diffs = [a.difference(b) for a,b in zip(grids,grids[1:])]
    for region in diffs[0]:
        values = [v[region] for v in diffs]
        print(region,values,"orders",[math.log2(a/b) for a,b in zip(values,values[1:])])
    for label, values in zip(("energy","x","y","psi"),zip(*[(g.energy,*g.core) for g in grids])):
        print(label,estimate(values[:-1]),estimate(values))
    # Botella & Peyret (1998) Tables 2,3,5 at Re=100. Reflect x for
    # their left-moving lid: u and curl reverse sign, v is unchanged.
    reference = (-.2140424,.4581,.1795728,.2370,-.2538030,.8104,-1.174412,-6.564094)
    labels = ("umin","y","vmax","x","vmin","x","centre curl","lid curl")
    rows = [g.spectral_observables() for g in grids]
    for name,target,values in zip(labels,reference,zip(*rows)):
        print(name,target,values,"errors",[round(x-target,9) for x in values],estimate(values))
