# lab-b notes: walkthrough

Plan steps are the ones in protoemu's `plan.mmd` (same as the 3D model); see the README for the full mapping.

1. **Write a program (B4, B6).** `asm/programs/uart.pasm` is four rows. Each lane action names its owner: `line=0@A` means party A drives the line low here and anyone else checks it. `python3 asm/gen_mem.py` turns it into `test/programs/uart.mem`.
2. **Load it (B5).** On silicon the host writes rows over SPI (command 0x01) into the one shared program memory. In `test/tb_selfcheck.v` the testbench writes them through the same write port.
3. **Give each engine a role (B2).** Engine 0 is A (talker), engine 1 is B (listener), engine 2 is MON (checker). Same rows, same memory.
4. **Fetch in turns (B5).** `src/protoemu_cluster.v` serves one engine per cycle; every row fetch takes NENG + 1 cycles, whatever the others do.
5. **Run a row (B2).** The owner drives at cycle 0; everyone else samples at P/2. `obs=track` rows re-centre on every data edge, so a listener follows a sender whose clock is off (N14).
6. **Check (B7, B8).** `make selfcheck` runs the round trips, broken waveforms, the detector, the single-row lemma and the N14 test, and stops at the first wrong byte. `make` runs the template's cocotb tests through the pins; CI runs the same tests on the gate-level netlist.
7. **Measure (D1).** `sh synth/synth.sh` gives the yosys area; the gds workflow hardens it at 8x4.
