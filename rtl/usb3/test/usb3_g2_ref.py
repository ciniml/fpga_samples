#!/usr/bin/env python3
"""Bit-serial reference model of the USB 3.2 Gen2 (128b/132b) scrambler, 6.3.2.3 / Figure 6-12.

Convention (see gen_g2_pkg.py): D0..D22 Galois register, D0 <= D22, Dk <= D(k-1) ^ D22 for
k in {2,5,8,16,21}; data bit i (LSB first) is XORed with D22 before the i-th shift; seed 1DBFBCh.
Prints the sequence 00h scrambles to from the seed (the first bytes a Data Block of Logical Idle
5Ah would show after XOR with 5Ah) for comparison with hardware captures / the Gowin design."""
TAPS = (2, 5, 8, 16, 21)
SEED = 0x1DBFBC

class G2Scrambler:
    def __init__(self):
        self.lfsr = SEED
    def shift(self):
        fb = (self.lfsr >> 22) & 1
        v = ((self.lfsr << 1) & 0x7FFFFF) | fb
        for t in TAPS:
            v ^= fb << t
        self.lfsr = v
    def mask(self):
        """The 8 bits XORed with the next symbol (bit i = D22 after i shifts); advances 8 shifts."""
        m = 0
        for i in range(8):
            m |= ((self.lfsr >> 22) & 1) << i
            self.shift()
        return m
    def symbol(self, byte, scramble=True, advance=True):
        if not advance:
            return byte
        m = self.mask()
        return byte ^ m if scramble else byte
    def skp_state_bytes(self):
        """The three bytes after SKPEND (Table 6-13)."""
        l = self.lfsr
        return [((~l >> 22) & 1) << 7 | ((l >> 16) & 0x7F), (l >> 8) & 0xFF, l & 0xFF]

if __name__ == "__main__":
    s = G2Scrambler()
    seq = [s.symbol(0) for _ in range(32)]
    print("00h scrambled from seed:", " ".join(f"{b:02X}" for b in seq))
    s = G2Scrambler()
    print("Idle 5Ah scrambled from seed:", " ".join(f"{s.symbol(0x5A):02X}" for _ in range(16)))
    s = G2Scrambler(); s.mask()
    print("state after 1 symbol: %06X" % s.lfsr, end=", ")
    for _ in range(7): s.mask()
    print("after 8 symbols: %06X" % s.lfsr)
