"""Where the analysis scripts find things: the generator, the golden GX results, scratch output."""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
FPGA = os.path.normpath(os.path.join(HERE, '../../..'))
SIM = FPGA + '/sim'
GOLDEN = SIM + '/cg6/golden'
VEC = SIM + '/vec'               # scratch: simulation output (not kept in git)
CG6VEC = VEC + '/cg6vec'         # built by `make vec/cg6vec` in fpga/sim
for p in (HERE, os.path.dirname(HERE)):
    if p not in sys.path: sys.path.insert(0, p)
