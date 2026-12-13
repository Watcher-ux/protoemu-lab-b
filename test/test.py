# SPDX-FileCopyrightText: © 2026 Ansh Choubey
# SPDX-License-Identifier: Apache-2.0
"""Top-level tests for tt_um_watcher_protoemu_b. They use only the chip's pins
(host SPI, uio pads), so they run unchanged on the gate-level netlist.
Programs are assembled from asm/programs with the repo's own assembler and
loaded at run time: this is the post-fabrication programming path."""
import os
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path[:0] = [os.path.join(ROOT, "asm")]
import pasm  # noqa: E402

PROG = os.path.join(ROOT, "asm", "programs")
HALF = 8  # SCK half period in clk cycles (SCK = clk/16)


class Host:
    """Bit-banged SPI controller on ui_in[0]=SCK, ui_in[1]=CS_n, ui_in[2]=MOSI, MISO=uo_out[0]."""

    def __init__(self, dut):
        self.dut = dut
        self.ui = 0b010

    def _set(self, sck=None, cs=None, mosi=None):
        for bit, v in ((0, sck), (1, cs), (2, mosi)):
            if v is not None:
                self.ui = (self.ui & ~(1 << bit)) | (int(v) << bit)
        self.dut.ui_in.value = self.ui

    async def xfer(self, data):
        out = []
        self._set(cs=0, sck=0)
        await ClockCycles(self.dut.clk, HALF)
        for b in data:
            r = 0
            for i in range(7, -1, -1):
                self._set(mosi=(b >> i) & 1)
                await ClockCycles(self.dut.clk, HALF)
                self._set(sck=1)
                r = (r << 1) | (int(self.dut.uo_out.value) & 1)
                await ClockCycles(self.dut.clk, HALF)
                self._set(sck=0)
            out.append(r)
        await ClockCycles(self.dut.clk, HALF)
        self._set(cs=1)
        await ClockCycles(self.dut.clk, HALF)
        return out

    async def write_rows(self, start, rows):
        data = []
        for w in rows:
            data += [(w >> (8 * i)) & 0xFF for i in range(5)]
        await self.xfer([0x01, start] + data)

    async def write_regs(self, addr, vals):
        await self.xfer([0x02, addr] + list(vals))

    async def read_regs(self, addr, n):
        return (await self.xfer([0x03, addr] + [0] * n))[2:]

    async def push(self, eng, data):
        await self.xfer([0x04, eng] + list(data))

    async def pop(self, eng, n):
        return (await self.xfer([0x05, eng] + [0] * n))[2:]

    async def config(self, eng, role, p0, od=0, lsb=0, errvec=0, entry=0, wdt=0, pmode=0, p1=1, p2=1):
        regs = [role, p0 & 0xFF, p0 >> 8, p1 & 0xFF, p1 >> 8, p2 & 0xFF, p2 >> 8, od, lsb,
                errvec, entry, wdt & 0xFF, wdt >> 8, 0, pmode]
        await self.write_regs(0x20 * eng, regs)

    async def run(self, eng, on=1):
        await self.write_regs(0x20 * eng + 13, [on])

    async def status(self, eng):
        s = await self.read_regs(0x80 + 0x20 * eng, 8)
        return dict(pc=s[0], err_count=s[1], valid=s[2], err_latched=s[3] >> 7,
                    rx_empty=s[3] & 1, halted=(s[3] >> 1) & 1, tx_full=(s[7] >> 1) & 1)


async def setup(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = 0b010
    dut.uio_ext_low.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 5)
    return Host(dut)


def load(name, base):
    return pasm.assemble_file(os.path.join(PROG, name), base)


ROLE = {"A": 0, "B": 1, "MON": 2}


async def start_program(h, eng, prog, base, role, p0, pmode, p1=1):
    ev = prog.role_errvec.get(role, prog.errvec) + base
    od = sum(1 << i for i, x in enumerate(prog.opendrain) if x)
    await h.config(eng, ROLE[role], p0, od=od, lsb=int(prog.lsb_first), errvec=ev, entry=base,
                   pmode=pmode, p1=p1)
    await h.run(eng)


@cocotb.test()
async def test_id_and_registers(dut):
    h = await setup(dut)
    assert (await h.read_regs(0xFF, 1)) == [0xB2]
    await h.write_regs(0x20, [2, 0x34, 0x12])
    assert await h.read_regs(0x20, 3) == [2, 0x34, 0x12]


@cocotb.test()
async def test_uart_loopback_round_trip(dut):
    """Engine 0 talks, engine 1 listens, both running the SAME rows of the shared
    image, over the internal loopback bus (pin mode 3)."""
    h = await setup(dut)
    prog = load("uart.pasm", 0)
    await h.write_rows(0, prog.rows)
    await start_program(h, 1, prog, 0, "B", 30, pmode=3)
    await start_program(h, 0, prog, 0, "A", 30, pmode=3)
    data = [0x55, 0xA3, 0x00]
    await h.push(0, data)
    await ClockCycles(dut.clk, 12 * 34 * len(data) + 300)
    st = await h.status(1)
    assert st["err_count"] == 0 and st["valid"] == len(data), st
    assert await h.pop(1, len(data)) == data


@cocotb.test()
async def test_spi_loopback_full_duplex(dut):
    """SPI mode 0 rows placed at row 8 of the image: engine 0 controller, engine 1
    peripheral, bytes cross in both directions at once."""
    h = await setup(dut)
    prog = load("spi_mode0.pasm", 8)
    await h.write_rows(8, prog.rows)
    await start_program(h, 1, prog, 8, "B", 6, pmode=3)
    await start_program(h, 0, prog, 8, "A", 6, pmode=3)
    await h.push(1, [0x11, 0xEE])
    await h.push(0, [0x5A, 0xC3])
    await ClockCycles(dut.clk, 900)
    a, b = await h.status(0), await h.status(1)
    assert a["err_count"] == 0 and b["err_count"] == 0, (a, b)
    assert await h.pop(1, 2) == [0x5A, 0xC3]
    assert await h.pop(0, 2) == [0x11, 0xEE]


@cocotb.test()
async def test_two_protocols_on_pins(dut):
    """Concurrency from one image: engine 0 sends UART on uio[0] while engine 1
    is an SPI controller on uio[7:4]. Both are decoded from the pads here."""
    h = await setup(dut)
    uart, spi = load("uart.pasm", 0), load("spi_mode0.pasm", 8)
    await h.write_rows(0, uart.rows)
    await h.write_rows(8, spi.rows)
    P_U = 30
    trace = []

    async def sample():
        while True:
            await RisingEdge(dut.clk)
            trace.append(int(dut.uio_in.value))
    cocotb.start_soon(sample())
    await start_program(h, 0, uart, 0, "A", P_U, pmode=0)
    await start_program(h, 1, spi, 8, "A", 6, pmode=0)
    await h.push(0, [0x4B])
    await h.push(1, [0x96])
    await ClockCycles(dut.clk, 700)
    # UART on uio[0]: find the start bit, sample mid-bit (bit = P0 + fetch latency 3)
    line = [(v >> 0) & 1 for v in trace]
    t0 = line.index(0)
    bitlen = P_U + 3
    bits = [line[t0 + bitlen // 2 + k * bitlen] for k in range(10)]
    assert bits[0] == 0 and bits[9] == 1, bits
    assert sum(b << i for i, b in enumerate(bits[1:9])) == 0x4B
    # SPI on uio[7:4] = cs, sck, mosi, miso: sample MOSI on SCK rising edges while CS low
    cs = [(v >> 4) & 1 for v in trace]
    sck = [(v >> 5) & 1 for v in trace]
    mosi = [(v >> 6) & 1 for v in trace]
    got = [mosi[t] for t in range(1, len(trace)) if cs[t] == 0 and sck[t] and not sck[t - 1]]
    assert got[:8] == [(0x96 >> (7 - i)) & 1 for i in range(8)], got
    st = await h.status(1)
    assert st["err_count"] == 0
    assert await h.pop(1, 1) == [0xFF]      # nobody drives MISO: pull-up reads 1s
