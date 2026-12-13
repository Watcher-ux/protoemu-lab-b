![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg)

# protoemu lab-b: shared image, edge tracking

Variant **B** of Ansh Choubey's entry for the Jane Street Protocol Emulator ASIC
competition (Tiny Tapeout, IHP, 8x4 tiles). The plans live in `protoemu-lab-a`;
lab-b and lab-c build two different versions of the same idea so they can be
compared on area, timing and what they can express.

## The idea (shared by both variants)

A program describes a protocol between two parties, **A** and **B**. Every lane
action in every row says which party drives it. An engine's role register (A, B
or MON) decides what it does with each row: the owner drives, the other side
checks constants and captures data at a defined instant, MON never drives. So
the same rows are a transmitter, a receiver and a protocol checker. See
`ISA.md` for the row format and timing rules.

## What lab-b chooses

| | lab-b (this repo) | lab-c |
|---|---|---|
| Row width | 40 bits, 4 lanes | 48 bits, 6 lanes + readback bit |
| Program memory | **one shared image**, 64 x 40 | one private image per engine, 32 x 48 each |
| Fetch | fixed turns, always 3 cycles | private port, always 2 cycles |
| Listener timing | **`obs=track`: re-centre on every edge (N14)** | fixed timing from the sync edge |
| Pins | fixed nibbles + modes (own, shared, sniff, loopback) | per-lane pin map to any pad or internal net |
| Best at | one program serving talker and listener; long or drifting streams | wide buses, I2C arbitration and clock stretching, unrelated programs per engine |

Why share: in a round trip, a self-test or a sniffer, both engines run the
same rows. One copy halves the program memory, which is the biggest block on
the die. Fixed turns keep every fetch at exactly NENG + 1 cycles, so timing is
deterministic.

Why track: a listener that only aligns on the frame start drifts by the clock
mismatch on every bit. Re-centring on each data edge removes the drift
whenever the data has edges. On a continuous 64-bit stream
(`asm/programs/stream.pasm`) the listener survives **±5.0%** clock mismatch with
`obs=track` against **±0.5%** with fixed timing (`test/tb_selfcheck.v`, ±4% check). UART is
no worse (start-bit alignment already limits a frame to 10 bits).

## Plan mapping (protoemu plan.mmd and CHECKLIST.md)

Every piece of this repo maps to a step of the protoemu plan (the same plan as the 3D model).

| Plan step | Here | Checklist |
|---|---|---|
| B1 ISA spec | `ISA.md` (40-bit rows, role tags, `obs=track`) | 2, 7 |
| B2 Listen semantics | engine roles; `obs=track` re-centres listeners on every edge (N14) | 2 |
| B3 Reference model | replaced by the Verilog testbench (`test/tb_selfcheck.v`) | 8 |
| B4 Assembler / toolchain | `asm/pasm.py`, `asm/isa.py`, `asm/gen_mem.py` | 7 |
| B5 Engine RTL | `src/protoemu_engine.v`, `src/protoemu_cluster.v` (shared program memory, flops for now), `src/protoemu_spi.v` loader, pin modes in `src/project.v` | 2, 6 |
| D1 Fits 8x4, 60 MHz? | `synth/` (~300k µm²), gds workflow; still at 50 MHz | 6 |
| B6 Programs | UART, SPI mode 0, I2C write, NRZ stream in `asm/programs/`; SPI modes 1-3 and 400 kHz not yet | 1, 7 |
| B7 Round-trip tests | `test/tb_selfcheck.v` (`make selfcheck`), `test/test.py` | 8 |
| B8 Formal + gate-level | gate-level: gds workflow `gl_test`; single-row lemma checked exhaustively in the testbench; SymbiYosys not yet | 8 |
| C1 Engines share the pins | 2 engines, pin modes, UART and SPI at once in `test/test.py` | 5 |
| C2 Identify unknown signals | groundwork: one shared image, three MON engines at three baud guesses (testbench "detector") | 4 |
| C3 USB helpers | groundwork: N14 clock tracking; NRZI, stuffing, CRC not yet | 3 |
| C4 A protocol never designed for | `stream.pasm` (continuous NRZ stream) | 2 |
| E1/E3 Docs, GDS, precheck, GL | `ISA.md`, `docs/info.md`, gds workflow | 6, 9 |

## What's in the repo

The layout is protoemu's, from the TT IHP template: `src/project.v` is the top, modules in `src/*.v`, `test/` with cocotb and the Makefile, `info.yaml` at 8x4, `docs/info.md`.

| Path | What |
|---|---|
| `src/project.v` | top `tt_um_watcher_protoemu_b`: registers, program loader, pin modes |
| `src/protoemu_engine.v` | one engine (role-tagged rows, `obs=track`, async `rst_n`) |
| `src/protoemu_cluster.v` | NENG engines + one shared program memory, fixed turns |
| `src/protoemu_spi.v` | host SPI target (mode 0) |
| `test/tb_selfcheck.v` | **pure-Verilog self-checking testbench** (`make selfcheck`): round trips, broken waveforms, watchdog, detector, single-row lemma, N14 |
| `test/test.py`, `test/tb.v`, `test/Makefile` | template cocotb tests through the pins only (also run on the gate-level netlist) |
| `asm/pasm.py`, `asm/isa.py`, `asm/programs/` | assembler and row encoding; UART, SPI mode 0, I2C write, NRZ stream |
| `asm/gen_mem.py` → `test/programs/` | assembled programs as `.mem` files for the Verilog testbench |
| `synth/` | yosys area estimate against the IHP SG13G2 liberty |
| `ISA.md`, `NOTES.md`, `docs/info.md` | row format and timing; walkthrough and plan mapping; datasheet |

## Numbers (Dec 13 2026, yosys + abc, typical corner, before placement)

* One engine: 1,675 cells, about 27,300 µm².
* Whole top (2 engines, 64 x 40 flop image, SPI host, registers): 12,794 cells, about 300,300 µm².
* 8x4 tiles are about 1,000,000 µm², so this is about 30% before placement and routing.

## Status and open decisions

* **Program memory is flip-flops (64 rows) for now.** The IHP SRAM macro choice
  is still open; with a macro the image grows to 256 rows and FL may change.
* Clock: `src/config.json` still has the template's 20 ns (50 MHz). The board runs
  at 60 MHz; tighten to 16.6 ns once a hardened run shows the slack.
* Not yet here: formal proofs, USB helpers, the multi-engine identifier.

## Run it

```
cd test && make selfcheck            # pure Verilog, self-checking (Icarus)
cd test && make                      # template cocotb tests, through the pins
python3 asm/gen_mem.py               # after editing a program
sh synth/synth.sh                    # area
```

## AI use

Drafted with Claude (Anthropic) from Ansh's design notes and strategy log: RTL,
assembler, programs, testbenches and this README. Ansh reviews and decides.
