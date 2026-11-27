# SPDX-License-Identifier: BSL-1.0
"""Refill every zone of a board and save it, so that the fills stored in the .kicad_pcb (which the
Gerber export plots) match the current copper. usage: refill_zones.py board.kicad_pcb"""
import sys
import pcbnew
b = pcbnew.LoadBoard(sys.argv[1])
pcbnew.ZONE_FILLER(b).Fill(b.Zones())
pcbnew.SaveBoard(sys.argv[1], b)
print(f'refill_zones: {len(b.Zones())} zones refilled in {sys.argv[1]}')
