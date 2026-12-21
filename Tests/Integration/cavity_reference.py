"""Offline Re=100 steady reference. Requires NumPy and SciPy. No GPU inputs."""
from pathlib import Path
import sys
import time

import numpy as np
import scipy
from scipy import sparse as sp
from scipy.sparse.linalg import spsolve

OUTPUT = Path(__file__).resolve().parents[2] / ".build/vision/V7/reference"


def solve(n):
    """Newton solve on (n+1)^2 vertices with psi=0 on the square boundary.

    Eliminate w = -L psi algebraically. Difference matrices use grid units;
    W = h^2 w. Woods' wall formula uses the first interior W and psi.
    No corner vorticity is needed by the five-point interior equations.
    """
    start = time.monotonic()
    size = (n-1)**2
    ids = np.arange((n+1)**2).reshape(n+1, n+1)
    interior = ids[1:-1, 1:-1].ravel()
    select = sp.csr_matrix((np.ones(size), (np.arange(size), interior)),
                           shape=(size, ids.size))
    east, west, north, south = [
        sp.csr_matrix((np.ones(size), (np.arange(size), interior+offset)),
                      shape=select.shape) for offset in (1, -1, n+1, -n-1)]
    lap = east+west+north+south-4*select
    dx, dy = east-west, north-south
    extend = select.T.tocsr()
    omega = -lap @ extend
    wall = np.concatenate([ids[0,1:-1], ids[-1,1:-1], ids[1:-1,0], ids[1:-1,-1]])
    adjacent = np.concatenate([ids[1,1:-1], ids[-2,1:-1], ids[1:-1,1], ids[1:-1,-2]])
    copy = sp.csr_matrix((np.ones(wall.size), (wall, adjacent)), shape=(ids.size,)*2)
    W = extend @ omega - copy @ extend @ (3*sp.eye(size)+0.5*omega)
    lid = np.zeros(ids.size)
    lid[ids[-1,1:-1]] = -3/n
    px, py = dx @ extend, dy @ extend
    wx, wy = dx @ W, dy @ W
    linear = lap @ W
    p = np.zeros(size)
    for re in (0, 25, 100):
        for step in range(15):
            w = W @ p + lid
            a, b, c, d = py @ p, px @ p, dx @ w, dy @ w
            residual = lap @ w - (re/4)*(a*c-b*d)
            error = np.max(np.abs(residual))
            if step and error < 2e-14 and last_update < 1e-9:
                break
            jac = linear - (re/4)*(sp.diags(c)@py + sp.diags(a)@wx
                                   - sp.diags(d)@px - sp.diags(b)@wy)
            delta = spsolve(jac.tocsc(), -residual, permc_spec="MMD_AT_PLUS_A")
            last_update = np.max(abs(delta))
            p += delta
        else:
            raise ArithmeticError((n,re,error))
        print(n, "Re", re, "updates", step, "scaled residual", error,
              "last update", last_update, "elapsed", time.monotonic()-start, flush=True)
    psi = (extend @ p).reshape(ids.shape)
    curl = w.reshape(ids.shape)*n*n
    curl[::n,::n] = np.nan
    # Recompute both steady equations in physical units by array slices.
    def L(f):
        return n*n*(f[1:-1,2:]+f[1:-1,:-2]+f[2:,1:-1]+f[:-2,1:-1]-4*f[1:-1,1:-1])

    def X(f):
        return n/2*(f[1:-1,2:]-f[1:-1,:-2])

    def Y(f):
        return n/2*(f[2:,1:-1]-f[:-2,1:-1])

    poisson = np.max(abs(L(psi)+curl[1:-1,1:-1]))
    transport = np.max(abs(Y(psi)*X(curl)-X(psi)*Y(curl)-0.01*L(curl)))
    print(n, "Poisson max", poisson, "transport max", transport, flush=True)
    if not (poisson < 1e-9 and transport < 2e-5):
        raise ArithmeticError("physical residual")
    np.savez(OUTPUT/f"{n}.npz", psi=psi, curl=curl)


if __name__ == "__main__":
    OUTPUT.mkdir(parents=True, exist_ok=True)
    print(sys.version, np.__version__, scipy.__version__)
    for grid in map(int, sys.argv[1:] or [32,64,128,256,512]):
        solve(grid)
