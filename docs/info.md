<!---
This file is used to generate your project datasheet.
-->

## How it works

protoemu runs protocol programs made of wide rows. Every lane action in a row
says which party drives it (A or B). Each engine has a role register: A, B or
MON. The owner of a lane drives it; everyone else checks it at a defined
instant, so one program is a talker, a listener or a passive checker without
changes.

This is lab-b, one of two variants. It has two engines that share **one**
program image (64 rows of 40 bits, flip-flops for now). The memory serves the
engines in fixed turns, so every row fetch takes exactly 3 cycles whatever the
other engine does. Listener rows can use `obs=track`: the engine re-centres its
bit timing on every edge of the watched lane, so it stays locked to a sender
whose clock differs from its own (strategy N14).

## How to test

Talk to the chip over SPI mode 0 on `ui_in[0..2]` (SCK, CS_n, MOSI) and
`uo_out[0]` (MISO), SCK at most clk/8. Write program rows with command 0x01,
registers with 0x02, push data with 0x04, read data with 0x05, read status with
0x03. `test/test.py` does all of this from the assembler's output: a UART round
trip between the two engines, SPI full duplex, and UART plus SPI at the same
time on the pins.

## External hardware

Logic analyser on the uio pads. For I2C, pull-ups on the uio pins used.
