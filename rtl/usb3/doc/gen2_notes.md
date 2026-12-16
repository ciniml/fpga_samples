# USB 3.2 Gen2x1 (SuperSpeedPlus, 10 Gbps) additions — design notes

Companion to `spec_notes.md` (Gen1). Section numbers are USB 3.2 Rev 1.1; "PIPE" is the PIPE
5.1 text (`pipe31.txt`). Target: Tang Console 60K, Gowin USB 3.1 PHY IP (`ip_g2`): 64-bit PIPE at
156.25 MHz, 128b/132b block encoding in the PHY, `Rate` pin (0 = 5 G, 1 = 10 G).

## 1. What changes against Gen1

| Area | Gen1 (today) | Gen2 |
|------|--------------|------|
| Line code | 8b/10b in the PHY, K-codes on the PIPE | 128b/132b blocks: 4-bit header (0011 data, 1100 control) + 16 symbols. PIPE: `TxSyncHeader[3:0]`, `TxStartBlock` (first byte of a block is byte 0 of the data bus), `TxDataValid` (6.3.2, PIPE 8.27) |
| PIPE width | 32 bit @ 125 MHz (4 symbols/clock) | 64 bit @ 156.25 MHz (8 symbols = half a block per clock) |
| Data-rate mismatch | none | 132/128: `TxDataValid` deasserted for one clock every N blocks, N = 8 for 32-bit, so **16 blocks (32 clocks) for 64-bit**; the PHY does the same with `RxDataValid`. Buffers are empty after reset / electrical-idle exit; first deassert right after the Nth block (PIPE 8.27) |
| Scrambler | LFSR-16, reset by COM | LFSR-23 G(x)=x^23+x^21+x^16+x^8+x^5+x^2+1, seed 1DBFBCh, reset after a SYNC OS; LSB of each symbol first; block header never scrambled; per-OS rules in 6.3.2.3 |
| Framing symbols | K-codes | plain data bytes inside data blocks, scrambled: SHP 9Ah, DPHP 95h (non-deferred DPH), SDP 96h, END 65h, EDB 69h, SLC 4Bh, EPF 36h; SDS E1h (control block, unscrambled) (Table 6-2) |
| Logical Idle | 00h | **5Ah** (Table 7-6) |
| Packet placement | word aligned by our framer | any symbol position inside data blocks, may cross blocks (7.2.1.3, 7.2.2.2) |
| Header packet | 20 symbols | same, except a **non-deferred DPH is 24 symbols**: DPHSTART (DPHP DPHP DPHP EPF) + 12 header + LCW + length-field replica ×2 (7.2.1.1). Deferred DPH keeps HPSTART and no replica |
| Header seq. number | modulo 8 | **modulo 16**, LGOOD_0..15 (b3:0) (7.2.2.2, 7.3) |
| Credits | 4 Rx header buffers, LCRD_A..D | **Type 1** (TP/LMP/ITP: LCRD1_x) and **Type 2** (DP: LCRD2_x), 4 each, each advertised A..D (7.3) |
| SKP OS | SKP SKP every 354 symbols | control block: 4N × CCh (N = 0..9, 5 as sent) + 33h SKPEND + 3 LFSR bytes; one every 40 blocks on average (max 2 queued); receive 4..36 SKPs in steps of 4 (6.4.3.3) |
| Training sets | COM + 15 symbols | 16 symbols, no COM: TSEQ 87h, TS1 1Eh, TS2 2Dh (symbols 0..3, 6..13; 4 = 00, 5 = link functionality, 14..15 = identifier or DC-balance symbol 20h/08h or DFh/F7h); symbols 1..13 scrambled, 0 bypass+advance, 14..15 bypass+advance when DC balance (6.4.1.2.2). Receivers ignore 14..15 |
| SYNC OS | none | 00 FF ×8, unscrambled, resets the LFSR; every 16384 TSEQ, every 32 TS1/TS2 (6.4.1.2.1) |
| SDS OS | none | E1 ×4 + 55 ×12, sent once in Polling.Idle / Recovery.Idle / Hot Reset.Exit before the first data block (7.5.4.10) |
| Polling.RxEQ | 65 536 TSEQ | **524 288 TSEQ** (6.7 ms at 10 G) (7.5.4.7.2) |
| Polling.Active exit | 8 TS1/TS2 | same, symbols 14/15 excluded (7.5.4.8.2) |
| Rate negotiation | none | Polling.LFPS with **SCD1** (tRepeat coding 0010), Polling.LFPSPlus (**SCD2** 1101), Polling.PortMatch (PHY Capability LBPM), Polling.PortConfig (PHY Ready LBPM) (6.9.4, 6.9.5, 7.5.4.3–7.5.4.6) |
| Descriptors | bcdUSB 0x0310 | bcdUSB 0x0320, BOS adds SuperSpeedPlus Device Capability (9.6.2.5) |

## 2. LFPS-level negotiation (device = upstream port)

Binary Polling.LFPS: tRepeat 6–9 µs = '0', 11–14 µs = '1' (Table 6-32). SCD1 = 0010, SCD2 = 1101,
LSb first, back to back; "end of SCD" = one extra tBurst then EI ≥ 2 × max tRepeat (28 µs).

Polling.LFPS (7.5.4.3.2): an SSP port transmits SCD1 bursts. → Polling.LFPSPlus when two SCD1 are
sent after one SCD1/SCD2 received. → Polling.RxEQ as a Gen1 port when no SCD seen, ≥4 SCD1 sent, the
SS handshake is complete (2 bursts received, 1 SCD1 or 4 bursts sent after the first received) and
either 60 µs of no LFPS (tPollingSCDLFPSTimeout) or 16 more plain bursts sent.

Polling.LFPSPlus (7.5.4.4): transmit SCD2; → Polling.PortMatch when two SCD2 sent after one SCD2
received; fall back to Gen1 Polling.RxEQ after 60 µs of no LFPS or 20 plain bursts after no SCD2 in
64 received bursts. 360 ms tPollingLFPSTimeout keeps running.

LBPS / LBPM (6.9.5): tPWM 2.0–2.4 µs (receive 1.8–2.6 tolerated via tLFPS windows); '0' = LFPS
0.5–0.8 µs then EI; '1' = LFPS 1.33–1.8 µs then EI (receive 0.45–0.85 / 1.28–1.85). LBPM = delimiter
(one tPWM LFPS, one tPWM EI) + 8 bits LSb first + delimiter; consecutive LBPMs share delimiters.

PHY Capability LBPM (Table 7-13): b1:0 = 00, b3:2 = 01 (10 Gbps) / 00 (5 Gbps), b5:4 = 00, b6 = 0
(single lane), b7 = 0 → byte 0x04 for Gen2x1, 0x00 for Gen1x1. PHY Ready LBPM: b1:0 = 01, rest 0 for a
single-lane UFP → 0x01.

Polling.PortMatch (7.5.4.5): 12 ms tPollingLBPMLFPSTimeout; send our capability continuously;
the higher side lowers to match; → Polling.PortConfig after 4 matched sent following 2 matched received
(PHY Capability or PHY Ready). Polling.PortConfig (7.5.4.6): reconfigure the PHY (Rate), keep Rx
termination, then send PHY Ready LBPMs; → Polling.RxEQ after 4 sent following 2 received. Failing
Polling.Active (12 ms) in SSP operation → Polling.PortMatch with the next lower capability (Gen1x1).

## 3. Block layer on the PIPE (new modules)

Transmit: the link layer produces 8 symbols per clock plus a block type for the half-block
(data / TS / TSEQ / SYNC / SKP / SDS). `Usb3G2TxBlock` tracks the block phase (first/second half),
drives `TxSyncHeader` (0011 / 1100) and `TxStartBlock` on the first half, applies the scrambler
with the per-type bypass rules, counts blocks to deassert `TxDataValid` one clock per 16 blocks,
and inserts SYNC every 32 TS / 16384 TSEQ and SKP OS (24 symbols = 1.5 blocks: the SKP control
block occupies 3 half-block clocks; the following block header starts on a half boundary — handled
by the PHY, which takes the 192-bit payload from `TxData`).

Receive: `Usb3G2RxBlock` uses `RxStartBlock` + `RxSyncHeader` to classify blocks, drops
`RxDataValid`-low clocks, descrambles with rule 6 (symbol 0 SKP/SKPEND → no advance), resets the
LFSR after a SYNC block, strips SKP blocks (variable 4..36 SKPs: the end is SKPEND + 3 bytes), and
presents 8 symbols/clock with class bits to the parser, which gains symbol-position-independent
framing detection (already the case for the Gen1 parser at 4-symbol granularity; widened to 8).

## 4. Open points to settle against the Gowin reference design (`Gowin_USB3.1_BULK_Bandwidth_RefDesign`)

- Gen1 operation of the 3.1 PHY (Rate = 0): data width / pclk / PipeTxDataK usage on the 64-bit
  interface (only 4 K bits exist). Needed for the staged bring-up (new PHY at 5 G first).
- `TxDataValid` cadence actually expected (16 blocks assumed from PIPE 8.27).
- Does the PHY scramble? (PIPE: MAC scrambles, PHY only frames; assumed.)
- `LTSSM_is_Training` semantics (probably gates the PHY's block aligner / DC balance).
- `TxFifoWrNum[4:0]`: level of the PHY's TX gearbox FIFO (for backpressure instead of a fixed cadence?).
- Rate change sequencing: `Rate` toggled in Polling.PortConfig with the transmitter in EI, wait for
  `PhyStatus` pulse (PIPE rate-change handshake), then TSEQ.
