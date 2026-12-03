# `__moddi3` on MicroBlaze: the assembly fix against the generic C

> **Status, 2026-11-14.** The numbers in the sections below, up to
> "Cycle estimates", are instruction counts from earlier drafts of
> `patches/gcc`, and those for `__umoddi3` and `__udivdi3` used the
> earlier, signed-only vectors (see the class table). The current
> figures are in "Cycle estimates" near the end of this report, and in full
> in [`results/tables.md`](results/tables.md), made by
> [`reproduce.sh`](reproduce.sh) from the saved
> [`results/series1.txt`](results/series1.txt) and
> [`results/carry.txt`](results/carry.txt). The findings below still hold
> in cycles: the remainder-only loop and the fused sign test win, and the
> sign test beats a plain compare and `__builtin_sub_overflow`.

The two alternative fixes for libgcc's broken 64-bit signed remainder were:

- **the assembly patch**: fix `libgcc/config/microblaze/moddi3.S`. This is
  what went upstream, as gcc `3a721dc02` (2026-11-04);
- **the other patch**: delete `moddi3.S` and let libgcc build the generic
  `__moddi3` from `libgcc2.c`.

This compares them instruction for instruction, together with C versions
that borrow the assembly's tricks one at a time, to see which of those
tricks are worth having in C, in libgcc's generic code, for every target.

Reproduce with `make bench-moddi3`. Every number below comes from the run
of 2026-11-07: gcc master `df809a029`, QEMU 10.2.4 with
`patches/qemu/0001`. Two complete runs gave byte-identical results.

## Method

`patches/qemu/0001` adds a test device to `petalogix-s3adsp1800` at
`0xff000000`. A write exits QEMU with that status. Reads return
`icount_get_raw()`, the exact count of guest instructions executed under
`-icount`. Its registers follow the CPU's byte order, so the big-endian
byte-swapping the earlier harness needed is gone.

[`bench.c`](bench.c) calls `__moddi3` through a volatile function pointer
for each of 4701 vectors. It reads the counter before and after each call
and subtracts the cost of two back-to-back reads. A call's count therefore
runs from the indirect branch into `__moddi3` to its return, delay slots
and any libgcc helpers included. The fixture checks every result, then
exits QEMU with the failure count as its status. [`gen.c`](gen.c) makes
the vectors with a fixed splitmix64, so they are the same on any host, in
five classes.  `gen` writes the vectors for the signed routines, in which
each random operand is negated half the time; `gen unsigned` writes those
for `__umoddi3` and `__udivdi3`, from the same random numbers but never
negated, so that the classes mean the same for them.  Until 2026-11-14 the
unsigned routines used the signed vectors read as unsigned: a negated
operand became a value of 2^63 or more, and two thirds of their quotients
were 0 or 1, which made their per-call figures 30% to 45% too low.

| class | n | operands |
|---|---|---|
| edge | 701 | every pair of 27 boundary values (0, ±1, ±2^31, ±2^32, `LLONG_MIN`, `LLONG_MAX`, ...), read as unsigned for the unsigned routines |
| small | 1000 | both of at most 31 significant bits |
| wide/narrow | 1000 | 63-bit dividend, divisor of at most 31 bits: a long quotient |
| wide/wide | 1000 | both 63-bit, so the quotient is small |
| mixed | 1000 | dividend 33 to 63 bits, divisor 1 to 63 bits |

Sizes are of the magnitude; for the signed routines either operand may
be negative.

A second pass runs each binary under [`mbcount.c`](mbcount.c), a TCG
plugin. It counts the instructions executed from `__moddi3` to the end of
`.text`, which is the routine and the helpers linked after it, by class:
divide, multiply, barrel shift, `clz`, `imm`, load, store, branch, and taken
branches. Its totals equal the fixture's less exactly 2 per call, the
caller's `brald` and delay slot, so the two methods agree.

Each C variant is built twice:

- **def**: no CPU options. This is what libgcc is built with:
  `-mcpu=v4.00.a`, soft multiply, soft divide, no barrel shifter. No
  shipped multilib (`gcc/config/microblaze/t-microblaze`) enables a
  hardware divide.
- **full**: everything QEMU's CPU implements:
  `-mcpu=v11.00.a -mxl-barrel-shift -mxl-pattern-compare -mno-xl-soft-mul
  -mxl-multiply-high -mno-xl-soft-div -mxl-reorder`, all at `-O2`.

The assembly is the same code either way.

| variant | what |
|---|---|
| `stock` | `moddi3.S` before `3a721dc02` |
| `asm` | `moddi3.S` now: **the assembly patch** |
| `generic` | `libgcc2.c` `__moddi3`: **the other patch** |
| `generic-nohw` | the same with `TARGET_HAS_NO_HW_DIVIDE`, libgcc2.c's shift-and-subtract `__udivmoddi4`, which MicroBlaze does not select |
| `rem` | [`moddi3-rem.c`](moddi3-rem.c): shift-and-subtract that keeps only the remainder, divisor aligned under the dividend with `__builtin_clzll` |
| `rem-fused` | the same, with `moddi3.S`'s subtract-and-test-the-sign in place of a compare |
| `rem-left` | the same, but moving the remainder left past a fixed divisor, as `moddi3.S` does |

## Results

Big-endian. Little-endian is the same for `asm` and within 1.2% for every
C variant (`results.txt` has both). All variants returned 4701 correct
results on both byte orders. `stock` did not terminate on either.

| variant | opts | size (insns) | mean insns/call | min | max | taken branches/call | `idiv`/call |
|---|---|---:|---:|---:|---:|---:|---:|
| **asm** | | 44 | **522.5** | 18 | 728 | 99.7 | 0 |
| **generic** | def | 1047 | **1349.8** | 50 | 3129 | 280.4 | 0 |
| generic-nohw | def | 263 | 1330.6 | 41 | 5294 | 91.4 | 0 |
| rem | def | 155 | 495.8 | 29 | 1469 | 79.2 | 0 |
| rem-fused | def | 150 | 449.3 | 29 | 1214 | 74.2 | 0 |
| rem-left | def | 298 | 2214.9 | 41 | 7441 | 96.2 | 0 |
| **generic** | full | 422 | **91.7** | 35 | 153 | 8.9 | 2.15 |
| generic-nohw | full | 147 | 299.7 | 37 | 1131 | 33.6 | 0 |
| rem | full | 114 | 279.8 | 27 | 1053 | 35.6 | 0 |
| rem-fused | full | 112 | 235.2 | 28 | 801 | 30.6 | 0 |
| rem-left | full | 134 | 336.9 | 34 | 1151 | 32.2 | 0 |

Size is the routine's own object, not counting helpers. With default
options `generic` calls `__udivsi3`, `__umodsi3` and `__mulsi3` and reads
`__clz_tab`; the shift-and-subtract variants call `__clzdi2`. With full
options only `generic` still uses a helper, `__clz_tab`.

An earlier version of this table had a rough cycle column (1 cycle per
instruction, 2 extra per taken branch, 31 extra per `idiv`). It is
replaced by the UG984-based estimates in "Cycle estimates" below, in
which `generic full`'s lead also survives its `idivu` (171.8 cycles per
call against 700.2 for `moddi3.S` on the 5-stage pipeline).

Mean instructions per call, by vector class:

| variant | opts | edge | small | wide/narrow | wide/wide | mixed |
|---|---|---:|---:|---:|---:|---:|
| asm | | 416.2 | 373.6 | 647.7 | 599.9 | 543.2 |
| generic | def | 970.8 | 859.8 | 2646.0 | 729.9 | 1429.2 |
| generic-nohw | def | 1064.9 | 712.4 | 3168.8 | 196.9 | 1430.5 |
| rem | def | 386.5 | 288.3 | 1045.2 | 191.2 | 535.3 |
| rem-fused | def | 347.6 | 264.1 | 928.3 | 189.8 | 486.1 |
| rem-left | def | 1679.7 | 890.0 | 5677.4 | 298.3 | 2369.1 |
| generic | full | 79.5 | 84.9 | 115.1 | 83.2 | 92.4 |
| generic-nohw | full | 245.0 | 163.5 | 708.3 | 51.1 | 314.2 |
| rem | full | 223.6 | 132.4 | 686.5 | 43.1 | 296.6 |
| rem-fused | full | 186.6 | 109.9 | 571.8 | 43.6 | 249.6 |
| rem-left | full | 266.3 | 151.5 | 831.6 | 55.8 | 358.0 |

### The two patches

**As libgcc is actually built, the assembly patch is 2.6 times faster than
the other patch**: 522.5 against 1349.8 instructions per call, and 44
instructions of code against 1047 plus four helpers. The generic C pays for
`__udiv_qrnnd_c`, which calls the software `__udivsi3`, `__umodsi3` and
`__mulsi3` several times per call. The choice upstream made was right for
every MicroBlaze libgcc that ships.

**On a core with a hardware divider the generic C wins by a factor of
5.7** in instructions (91.7 against 522.5), and by about 4 in the cycle
model. `moddi3.S` cannot use `idiv`, and libgcc is never built to.

## What the assembly does by hand, and what carries over

Here is the assembly's inner loop against the compiler's for the same
algorithm (`rem-fused`, full options), from `work/bench/moddi3/dis/`:

```
moddi3.S, one iteration per dividend bit    gcc, rem-fused full, one per quotient bit
  add   OPX_L,OPX_L,OPX_L   # RES:OPX <<= 1  srl   r12,r4          # Y >>= 1, high
  addc  OPX_H,OPX_H,OPX_H   # through the    rsub  r9,r5,r11       # T = R - Y
  addc  RES_L,RES_L,RES_L   #  carry         rsubc r8,r4,r10
  addc  RES_H,RES_H,RES_H                    bslli r7,r4,31        # Y >>= 1, low (*)
  rsub  TRIAL_L,OPD_L,RES_L # T = R - D      srl   r3,r5
  rsubc TRIAL_H,OPD_H,RES_H                  addk  r4,r12,r0
  blti  TRIAL_H,skip        # sign of T      bltid r8,skip         # sign of T
  or    RES_H,r0,TRIAL_H    # keep T          addik r6,r6,-1       #  (delay slot)
  or    RES_L,r0,TRIAL_L                     addk  r10,r8,r0       # keep T
skip:                                        addk  r11,r9,r0
  addik COUNT,COUNT,-1                     skip:
  bnei  COUNT,loop                           bgeid r6,loop
                                             addk  r5,r7,r3        #  (delay slot)
  9 insns, 11 when kept                      10 insns, 12 when kept
```

(*) objdump prints this `bslli` (`0x64e4041f`) as `bsrli`. That is a
binutils bug, below.

Per iteration they are within one or two instructions of each other. The
difference is how many iterations each runs, and the fixed cost around the
loop. Taking the assembly's techniques one at a time:

**1. Keep only the remainder.** `moddi3.S` drops the quotient. libgcc2.c's
shift-and-subtract `__udivmoddi4` cannot: its loop shifts quotient bits
into the low end of the remainder, and separating them afterwards takes
two variable 64-bit shifts. `rem` against `generic-nohw` measures what a
remainder-only loop saves: **63% with default options** (495.8 against
1330.6), because without a barrel shifter those variable shifts are loops.
With full options it saves **7%** (279.8 against 299.7).
*Generic: not on every target (see the Cortex-M0 section).* A remainder-only path for `__umoddi3` and `__moddi3` under
`TARGET_HAS_NO_HW_DIVIDE` in libgcc2.c would help every target that sets
that macro: cris, pru, pdp11 and msp430, xtensa without `DIV32`, and arm
cores without the divide extension. It matters most where variable
shifts are expensive. Measured on MicroBlaze, and on a host CPU with the
macro forced on (below).

**2. Fuse the compare into the subtraction.** `moddi3.S` subtracts into
scratch and branches on the sign of the result. In `moddi3.S` that is sound
because both operands are magnitudes of signed values, at most 2^63. A C
compiler cannot know such a bound, so `if (r >= y) r -= y` becomes a
64-bit unsigned compare (`cmpu`, `xor`, `cmpu` and three branches)
followed by a separate `rsub`/`rsubc`. The fused form is the `rsub`/`rsubc`
and one branch. Writing the fused form in C (`rem-fused` against `rem`)
saves **9% with default options and 16% with full**.
*Correct for both remainder routines, but only a win without flags (see the Cortex-M0 section).* An earlier version of this
report said the fused test was only valid for signed operands. That was
wrong once the divisor is aligned under the dividend, as libgcc2.c does.
The aligned divisor's top bit is where the dividend's is, so the first
difference is smaller than that bit. After that the remainder stays below
the divisor, which is at most 2^63, so every difference is in signed
range for any operands. An exhaustive check of every 8-, 10- and 12-bit
pair (about 17.9 million) found no wrong remainder. A replay of all
560,327 calls the torture tests make (below) found no step where the sign
test and the unsigned comparison disagree. It should help any target
without a flags register, where a double-word unsigned compare is several
instructions: MicroBlaze, RISC-V, MIPS, LoongArch, Nios II. On ARM or
x86, `subs`/`sbcs` already fuse the two, so expect nothing there.

**3. Shift the remainder left through the carry.** The assembly's
`add`/`addc` chain shifts the 128-bit RES:OPX pair left in four
instructions. C has no carry, and the closest C (`rem-left`) is the worst
variant measured: 2214.9 instructions per call with default options. The
cause is a MicroBlaze back-end weakness, not the algorithm. Without a
barrel shifter, gcc compiles `x >> 31` as 31 consecutive `srl`
instructions, and `(x >> 63)` the same way. The assembly's carry trick does
it in two: `add rT,rX,rX` moves bit 31 into the carry, and `addc rD,r0,r0`
reads it out. That sequence was checked on QEMU on both byte orders.
*Generic: no.* The idiom does not exist in C. It is a MicroBlaze back-end
fix: `lshrsi3` by 31 without a barrel shifter should use `add`/`addc`, and
`ashrsi3` by 31 the same plus a negation. That would speed up any code
that tests or extracts a sign bit, not just this routine.

**4. Skip the dividend's leading zeros.** The assembly normalizes the
dividend one bit at a time (4 instructions a bit), then runs one iteration
per remaining dividend bit, whatever the divisor. The C variants shift the
divisor up under the dividend with `clz` and run one iteration per
*quotient* bit. That is why the assembly costs ~600 instructions on
wide/wide, where the quotient is a bit or two, against 43 for `rem full`
and 190 for `rem-fused def`. Overall that is enough for `rem-fused def`,
compiled C with no special options, to beat the hand-written assembly:
449.3 against 522.5.
*Generic: libgcc2.c already does this.* It is the assembly that should
adopt it. A `moddi3.S` that aligned the divisor would keep the
assembly's per-iteration advantage and lose its worst cases. With
`-mxl-pattern-compare` on v8.10 and later it could use `clz`; without, a
bit loop like the current one.

**5. Early exit for a zero dividend.** That is the assembly's minimum of
18. Rare in real code. *Not worth carrying over.*

**6. Registers.** `moddi3.S` saves and restores four callee-saved
registers (`r25`–`r28`): 8 memory operations and 2 stack adjustments per
call, about 2% of its mean. The caller-saved `r10`, `r11`, `r12` and `r18`
are free in that function, so it needs no frame at all. The compiled C
also spills 3 or 4 callee-saved registers. *MicroBlaze only*: a cheap
follow-up to `moddi3.S`.

**7. Use the hardware divider when there is one.** Not something the
assembly does, but the largest single effect measured: `generic full`
runs at 91.7 instructions per call. gcc predefines `__HAVE_HW_DIV__` for
`-mno-xl-soft-div`, so `moddi3.S` could fall back to the generic C in
that case. In practice that needs a hardware-divide multilib, and
`t-microblaze` has none. That makes it a packaging decision for anyone
building a toolchain for a core with a divider (RTEMS, PetaLinux), more
than a libgcc patch. *MicroBlaze only.*

## Dropping `moddi3.S`: the generic fixes, measured

The question: with the generic changes above made in libgcc2.c, can
MicroBlaze drop `moddi3.S` and still get the assembly's speed without a
hardware divider, and the divider's speed with one?

`patches/gcc/` carries a three-patch series:

1. `libgcc: mask out the quotient bits in __udivmoddi4`. In libgcc2.c's
   shift-and-subtract `__udivmoddi4`, take the quotient's low bits with
   `r & (bit - 1)` rather than `q + r - ((r >> k) << k)`. That is one
   variable double-word shift fewer, and none when the remainder is not
   wanted.
2. `libgcc: remainder-only __umoddi3 and __moddi3`. Under
   `TARGET_HAS_NO_HW_DIVIDE`, one loop that keeps only the remainder
   (point 1 above) and uses the fused sign test (point 2) for both
   routines.
3. `microblaze: use the generic __moddi3, drop moddi3.S`. A new
   `libgcc/config/microblaze/microblaze-lib.h` defines
   `TARGET_HAS_NO_HW_DIVIDE` unless `__HAVE_HW_DIV__`, and `moddi3.S`
   goes.

For comparison, [`moddi3-new.S`](moddi3-new.S) is `moddi3.S` with what the
C does better. It aligns the divisor and runs once per quotient bit, a
word at a time and then a bit at a time, since the baseline CPU has no
`clz`. It returns early when |X| < |D|, has no stack frame, and shifts the
divisor right with `SRL`/`SRC`. It keeps the fused sign test and fills its
delay slots. It is not part of any patch.

Mean instructions per call, big-endian; little-endian is within 1%. All
variants were correct on all 4701 vectors, on both byte orders. `mlib` is
`-mxl-barrel-shift -mno-xl-soft-mul -mxl-multiply-high`, the most capable
multilib gcc ships. `nodiv` is every option except the divider.

| routine | variant | def | mlib | nodiv | full |
|---|---|---:|---:|---:|---:|
| `__moddi3` | upstream `moddi3.S` | 522.5 | 522.5 | 522.5 | 522.5 |
| | `moddi3-new.S` | **220.0** | **220.0** | **220.0** | 220.0 |
| | upstream libgcc2.c | 1349.8 | 902.2 | 901.9 | **91.7** |
| | patched | 457.0 | 275.3 | 238.9 | **91.7** |
| `__umoddi3` | upstream | 921.1 | 625.6 | 625.3 | 54.3 |
| | patched | **338.0** | **197.2** | **170.7** | 54.3 |
| `__divdi3` | upstream | **1303.3** | 903.7 | 903.5 | 88.4 |
| | patched | 1312.7 | **338.4** | **307.5** | 88.4 |
| `__udivdi3` | upstream | **891.1** | 626.7 | 626.6 | 44.2 |
| | patched | 951.0 | **245.4** | **218.4** | 44.2 |

Upstream libgcc links `moddi3.S` whatever the CPU options;
`t-microblaze` adds it unconditionally. So the upstream `__moddi3` a user
actually gets is 522.5 in every column, **including on a core with a
divider and a libgcc built for it**. With the series that core gets the
generic C's 91.7.

- **With the divider** the patched library is identical to upstream's
  generic code for all four routines, and `__moddi3` is 5.7 times faster
  than today's `moddi3.S`.
- **Without the divider**, the generic `__moddi3` beats today's `moddi3.S`
  in every configuration: by 13% with no options, and by 47% and 54% with
  a barrel shifter. `__umoddi3` gets 2.7 to 3.7 times faster.
- **Division with a barrel shifter** gets 2.6 to 2.9 times faster, as a
  side effect of selecting the shift-and-subtract path.
- **Division with no options is the one regression**: `__divdi3` +0.7% and
  `__udivdi3` +6.7% in mean instructions (+2.1% with the corrected
  unsigned vectors), and the worst case rises by about 75% (5302 against
  3072). The shift-and-subtract loop costs more per quotient bit than
  upstream's long division when the quotient is long, and less when it
  is short. With no branch target cache the cycle estimate puts patched
  division 18% to 19% *faster* there, because upstream's long division
  calls the software `__udivsi3`, whose loop takes about 150 taken
  branches per call without a delay slot, 3 cycles each. With a perfect
  branch target cache those cost 1 cycle and the estimate equals the
  instruction count, so the regression stands. A real cache lies
  between; see "Cycle estimates".
- **`moddi3-new.S` is the fastest `__moddi3` without a divider**: 2.1 times
  the patched generic code with no options, and 8% to 25% faster with the
  other options. With a divider the generic code wins by 2.4 times, and an
  assembly routine cannot use the divider unless it is written twice.

What each generic patch buys on its own, from upstream libgcc2.c with
`TARGET_HAS_NO_HW_DIVIDE` forced (`generic-nohw` in `results.txt`) to
patched:

| routine | def | mlib | nodiv |
|---|---|---|---|
| `__divdi3` (patch 1) | 1405.5 → 1312.7 | 376.0 → 338.4 | 311.5 → 307.5 |
| `__udivdi3` (patch 1) | 1007.6 → 951.0 | 242.6 → 245.4 | 222.9 → 218.4 |
| `__moddi3` (patch 2) | 1330.6 → 457.0 | 332.4 → 275.3 | 299.7 → 238.9 |
| `__umoddi3` (patch 2) | 959.3 → 338.0 | 238.5 → 197.2 | 203.9 → 170.7 |

Little-endian matches to within 1%, except `__divdi3` with `mlib` before
patch 1: 343.8 there against 376.0 big-endian.

**To get the divider's numbers in practice**, libgcc must be built with
`-mno-xl-soft-div`: a multilib, or the target flags of the build. That
works today for every routine except `__moddi3`, which stays at 522.5
until `moddi3.S` goes.

With the series applied to gcc master `df809a029`, the full
`gcc.c-torture/execute` run gave 24536 passes, 14 failures and 176
unsupported. The failures are `fprintf-2.c` (no filesystem) and
`pr117432.c` (a variadic-argument bug), 7 each; none is in division.

## On a host machine

What reviewers will ask first: does this change anything off MicroBlaze?
[`host/host.sh`](host/host.sh) answers it with a real host gcc (Debian's
gcc 14.2 in Docker), run natively on an Apple M1 Pro (Linux/AArch64) and
as `linux/amd64`. `make bench-moddi3-host` runs both.

**A normal host libgcc does not change.** Every change in the series is
inside `#ifdef TARGET_HAS_NO_HW_DIVIDE`, which no x86 or AArch64
configuration defines. `__moddi3`, `__umoddi3`, `__divdi3`, `__udivdi3`,
`__divmoddi4` and `__udivmoddi4` were compiled from libgcc2.c before and
after, both with 32-bit words and with the host's 64-bit words (where they
are `__modti3`, `__divti3` and so on, which is what a host libgcc has). All
24 disassemblies are identical before and after, on both AArch64 and
x86_64.

**With `TARGET_HAS_NO_HW_DIVIDE` forced on**, as on the targets that do
define it, the new code runs on a host CPU. All variants were correct on
all 4701 vectors, on both architectures. Best of 9 trials, nanoseconds per
call, native AArch64, from two runs:

| routine | host's divide instruction | upstream default (long division) | NO_HW before | NO_HW after |
|---|---:|---:|---:|---:|
| `__moddi3` | 2.6, 2.3 | 9.7, 9.1 | 20.4, 20.5 | **16.7, 16.6** |
| `__umoddi3` | 2.2, 2.2 | 5.1, 5.0 | 13.7, 13.6 | **12.1, 11.3** |
| `__divdi3` | 2.2, 2.1 | 9.0, 9.3 | 22.1, 22.0 | 21.5, 20.9 |
| `__udivdi3` | 2.3, 2.1 | 4.1, 4.2 | 14.7, 14.1 | 14.9, 14.3 |

These are from the final series, after the `__umoddi3` correction. The
remainder routines get 11% to 19% faster, as on MicroBlaze. The division
differences are within run-to-run noise. AArch64 has condition flags, so
its compiler already fuses compare and subtract, and the fused test gains
less there than on MicroBlaze. The x86_64 timings come from emulation, so
they are not quoted. With a hardware divider the shift-and-subtract path
is far slower than long division, which is why it is only for targets
without one.

This is timing, not instruction counting, so read it as about ±5%. In the
"all" column the classes are interleaved, which defeats the branch
predictor more than any one class does alone, so it is not their
average.

## On a real no-divider target: Cortex-M0

ARM Cortex-M0 (armv6-m) defines `TARGET_HAS_NO_HW_DIVIDE`, so the generic
gcc patches 1 and 2 apply to it. Patch 2's remainder-only loop is opt-in
(`LIBGCC2_MOD_WITHOUT_QUOTIENT`), and ARM does not opt in, so only patch
1 changes ARM code; "forced" below defines the macro, as an earlier
version of patch 2 did for every no-divider target.

[`arm/run.sh`](arm/run.sh) measures it:

- **Compiler:** Debian's `arm-none-eabi-gcc` 14.2, from the image
  [`arm/Dockerfile`](arm/Dockerfile) builds.
- **Objects:** each routine is built from the file libgcc builds it from,
  with libgcc's own flags. [`arm/mkcmd.py`](arm/mkcmd.py) takes them from
  an `arm-none-eabi` libgcc build of gcc `df809a029` (`--with-cpu=cortex-m0
  --with-mode=thumb --disable-multilib`) and adds `-mcpu=cortex-m0 -mthumb`.
  - From `lib1funcs.S`: `__aeabi_ldivmod`, `__aeabi_uldivmod`, `__clzsi2`,
    `__clzdi2`.
  - From `bpabi.c`: the AEABI helpers.
  - From `libgcc2.c`: the rest. `__aeabi_lmul` is its `__muldi3`.

  Only the `libgcc2.c` objects differ between the variants.
- **Machine:** QEMU's `microbit`, a Cortex-M0 model.
- **Counting:** [`arm/armcount.c`](arm/armcount.c), a TCG plugin, counts
  each call's instructions in the libgcc objects' address range.
  [`arm/checkcalls.py`](arm/checkcalls.py) refuses a link in which code in
  that range branches out of it.
- **Checks:** [`arm/summary.py`](arm/summary.py) checks that every result
  was right, that there is one count per vector, and that the counts add
  up to the plugin's total.
- **Operands:** the same 4701 vectors as above, the unsigned routines' never
  negative, plus the signed set for the unsigned routines too, as the
  earlier figures had it.

Saved results: [`results/arm-m0.txt`](results/arm-m0.txt). To reproduce
(about 40 minutes, most of it the arm-none-eabi gcc build):

```sh
docker build -t mb-armgcc142 bench/moddi3/arm
git -C work/src/gcc worktree add --detach work/arm-bench/gcc df809a029
mkdir -p work/arm-bench/build && cd work/arm-bench/build
../gcc/configure --target=arm-none-eabi --enable-languages=c \
  --without-headers --with-newlib --disable-multilib \
  --with-cpu=cortex-m0 --with-mode=thumb --with-float=soft \
  --disable-libssp --disable-shared --disable-threads --disable-nls
# on macOS add --with-gmp=/opt/homebrew --with-mpfr=/opt/homebrew --with-mpc=/opt/homebrew
make -j8 all-gcc all-target-libgcc
cd ../../..
ARM_BUILD=work/arm-bench/build QEMU=qemu-system-arm OUT=work/arm-bench/out \
  sh bench/moddi3/arm/run.sh
```

`run.sh` needs `qemu-system-arm` with plugin support and its
`qemu-plugin.h`, `pkg-config` with glib, and Docker (or `ARM_CC` set to
another `arm-none-eabi-gcc`, whose counts will differ).

| routine | before | after | forced |
|---|---:|---:|---:|
| `__aeabi_ldivmod`, what C's signed `/` and `%` call | 484.6 | 480.2 (-0.9%) | |
| `__aeabi_uldivmod`, what C's unsigned `/` and `%` call | 319.1 | 319.1 | |
| `__udivdi3` | 298.8 | 270.8 (-9.4%) | |
| `__divdi3` | 403.4 | 399.0 (-1.1%) | |
| `__moddi3` | 278.4 | 278.4 | 353.4 (**+26.9%**) |
| `__umoddi3` | 254.1 | 254.1 | 368.3 (**+44.9%**) |

**Mean instructions per call.**
- **Same code where the count holds.** `__moddi3`, `__umoddi3`,
  `__udivmoddi4` and `__muldi3` compile to the same code before and after.
- **Smaller where it changes.** `__divdi3` shrinks from 516 to 452 bytes
  and `__udivdi3` from 392 to 316.
- **On the signed operands**, as the earlier figures used: `__umoddi3`
  189.9, `__udivdi3` 225.5 to 203.4, `__aeabi_uldivmod` 244.7, and
  `__umoddi3` forced 276.8 (+45.8%).

**Earlier figures.** The first measurement, made 2026-11-07 with scripts
that were not kept, gave 3 to 4 instructions per call more in every cell;
its before-to-after changes agree with these to 0.1 points. This
measurement replaces it.

An earlier version of patch 1 also slowed the exported `__udivmoddi4`
behind `__aeabi_uldivmod`, by 1.2%; the version in the series selects
the change with the preprocessor, so that routine is unchanged.

**Forced, patch 2 loses on ARM.** On ARM EABI ordinary C never calls `__moddi3`
or `__umoddi3`: `%` goes through `__aeabi_ldivmod` (via `__divdi3`) and
`__aeabi_uldivmod` (via `__udivmoddi4`). So only code that names them is
slowed. The reason is the two machines' strengths:

- `__udivmoddi4`'s loop shifts the remainder left, which on Thumb-1 is
  `adds`/`adcs`. The remainder-only loop shifts the divisor right, about
  5 instructions, and runs one more iteration.
- ARM compares with flags, so the fused sign test saves nothing.
- MicroBlaze has neither a barrel shifter nor flags, so there the final
  variable shift `__udivmoddi4` needs is a loop and the fused test saves
  a compare. That is why the same change wins on MicroBlaze.

**Patch 1 wins on ARM where the remainder is dead** (`__udivdi3`,
`__divdi3`). The earlier version that kept the 64-bit `bit` live across
the exported `__udivmoddi4`'s loop spilled on Thumb-1's eight low
registers; the series' version leaves that routine alone.

So the two "generic" patches are MicroBlaze wins, not general ones. See
"Suggested follow-ups" for the options.

## Coverage: do the torture tests reach every case?

Measured with [tcgcov](https://github.com/thesamprice/tcgcov) on the
patched libgcc, and checked a second way by capturing the operands of
every call. `make coverage-moddi3` runs it (about an hour); the scripts
are in [`coverage/`](coverage/).

**Lines and branches.** All of `gcc.c-torture/execute` ran through the
DejaGnu board with [`coverage/qemu-cov`](coverage/qemu-cov) standing in
for QEMU. It records every run that links one of the four routines: 385
runs from 61 test sources, many of them the `printf` family, since newlib's
`vfprintf` uses `__udivdi3` and `__umoddi3`. The 4701 bench vectors were
recorded the same way against the installed libgcc. Every coverable line
and every branch outcome of the new and changed code was reached by both:

| libgcc2.c function | lines (torture / vectors) | branch outcomes (torture / vectors) |
|---|---|---|
| `__udivmoddi4` (no-divider path) | 18/18, 18/18 | 36/36, 40/40 |
| `__umoddi_no_hw_divide` | 8/8, 8/8 | 16/16, 22/22 |
| `__divdi3` | 12/12, 12/12 | 6/6, 12/12 |
| `__moddi3` | 11/11, 10/10 | 6/6, 6/6 |
| `__umoddi3` | 3/3, 3/3 | none |
| `__udivdi3` | 3/3, 3/3 | 0/0, 6/6 |

The two sources compile to different binaries, so their branch counts
differ. `work/coverage/annotated.txt` has the line-by-line listing. This
is the default multilib only: big-endian, no CPU options.

**Value corners.** Branch coverage cannot say which inputs reached a
branch. [`coverage/argcap.c`](coverage/argcap.c), a second QEMU plugin,
logged the operands of all 586,641 calls the 61 tests make.
[`coverage/analyse-args.py`](coverage/analyse-args.py) classifies them
and replays the patched algorithms on each. Its call counts match
tcgcov's entry counts exactly. The torture tests reach:

- every sign combination, a zero dividend, divisor ±1, |n| = |d|, and
  exact division, for all four routines;
- `LLONG_MIN` as dividend and as divisor, and a partial remainder of
  2^63 in `__moddi3`, but **only through `divmod-2.c`** (gcc `9bc2d240b`,
  added from this work in October). Without it the suite would miss those
  states;
- the longest loop, 64 steps, in `__moddi3` (only `pr50865.c`),
  `__umoddi3` and `__udivdi3` (only `arith-rand-ll.c`);
- operands with the top bit set in the unsigned routines (only
  `arith-rand-ll.c`, `pr69447.c`, `pr99079.c` and `pr42721.c`).

**One gap**: no test runs `__divdi3` with a 64-step loop. For signed
division that needs `LLONG_MIN / 1`: `LLONG_MIN / -1` is undefined, and
`pr50865.c` only tests `%`. A line in `divmod-2.c` would close it. The
bench vectors do cover it.

Across all 586,641 calls and all 4701 vectors, the sign test agreed with
the unsigned comparison at every step (point 2).

## Found on the way: objdump mislabels immediate barrel shifts

binutils' MicroBlaze disassembler prints `bslli`, `bsrai` and `bsrli` all
as `bsrli`. gas encodes them correctly (`0x400`, `0x200` and `0` in bits
10 and 9). The entries in `opcodes/microblaze-opc.h` use
`OPCODE_MASK_H3B`, `0xFC00F9E0`, which leaves out exactly those two bits.
The decoder takes the first entry with `bit_sequence == (inst & mask)`,
and the `bslli` and `bsrai` patterns have bits outside the mask, so they
can never match and everything decodes as `bsrli`. Filed as
[issue #40](https://github.com/thesamprice/rtems-microblaze-linker-relaxation-bug/issues/40).

It is worse than a wrong listing. The gdb simulator decodes through the
same table, so it *executes* `bslli` and `bsrai` as `bsrli`: `bslli r3,
r4, 4` with r4 = 1 gives 0, not 16. GDB disassembles through it as well.
The mask came in with binutils commit `2d1777b530d` (2023-10-19), so
binutils 2.42 was the first affected release.

A check of the whole opcode table against QEMU's decoder, with UG984 as
the referee, then found three more disassembler bugs of the same family:
`wdc.ext.clear` prints as `wdc.clear`, `mbar 9`, `17` and `31` print as
`hibernate`, `sleep` and `suspend`, and objdump stops at a zero word. It
also found one QEMU bug: `mbar 8` (Hibernate) does not halt. A five-patch
binutils series fixes the four bugs, then adds a test of 277 of the 278
instructions, plus the `sleep`, `hibernate` and `suspend`
pseudo-instructions. Its expected encodings come from QEMU and UG984, not
from the table. Each stage was built and tested (gas 331 → 333 passes,
binutils and ld unchanged). It has not been sent.

## Cycle estimates

[`mbcount.c`](mbcount.c) costs every instruction it counts with the
latencies in Xilinx UG984 (v2026.2): "MicroBlaze Instruction Set
Architecture" for each instruction, "Pipeline Architecture", "Branches"
and "Branch Target Cache" for the rest.  Per call it gives:

- `cyc5`, the five-stage pipeline (C_AREA_OPTIMIZED=0) with no branch
  target cache: a taken branch costs 2 cycles with a delay slot and 3
  without, `idiv` 34, everything else 1.
- `cyc5btc`, the same with a perfect branch target cache: an immediate
  branch or a return costs 1 cycle whether taken or not.  The cache is
  optional, exists only with C_AREA_OPTIMIZED=0 or 2, and mispredicts in
  practice, so the truth lies between `cyc5btc` and `cyc5`.  With no
  multi-cycle instructions (`def` and `mlib`), `cyc5btc` is the
  instruction count.
- `haz5lo` and `haz5hi`, the range of data-hazard stalls to add to either:
  an instruction that needs the result of a load, multiply, divide or
  barrel shift from the instruction before stalls 1-2 cycles ("Five
  Stage Pipeline"), and one that needs a load or multiply result from two
  back stalls 1.
- `cyc3`, the three-stage pipeline (C_AREA_OPTIMIZED=1): multiply 3
  cycles, barrel shifts, loads and stores 2, `idiv` 35, branches as for
  `cyc5`.  It has no branch target cache and no data hazards.

All assume single-cycle local memory.  In QEMU the fixture runs from
DDR at 0x90000000, which changes nothing there, but a check on hardware
must run it from LMB.  They are estimates, not measurements; nothing
here has been measured on hardware.

Whether a branch was taken is decided from its condition and target, not
only from where execution went next, so a taken branch to the next
instruction is costed as taken (a branch to the instruction after it,
taken, cost 1 cycle in versions before 2026-11-14; no benchmarked routine
has one, so no published figure moved).  A hand-costed test program with
every instruction class, nested calls and such a branch gives the
expected 69 and 75 cycles per call, 60 with a perfect cache and a 2-3
cycle stall range.  `summary.py` and `table.py` fail if the plugin's
instruction total is not the test device's minus exactly 2 per call, or
if any branch outcome could not be decoded.

Mean estimated cycles per call, big-endian, from
[`results/series1.txt`](results/series1.txt) ("before" is upstream: for
`__moddi3` `moddi3.S`, for the others libgcc2.c; "after" is the libgcc
series):

| routine | pipeline | def before | def after | mlib before | mlib after | full before | full after |
|---|---|---:|---:|---:|---:|---:|---:|
| `__moddi3` | 5-stage | 700.2 | 530.4 | 700.2 | 310.0 | 700.2 | 171.8 |
| | 5-stage, perfect BTC | 520.5 | 455.0 | 520.5 | 273.3 | 520.5 | 160.7 |
| | 3-stage | 708.2 | 547.1 | 708.2 | 347.4 | 708.2 | 204.2 |
| `__umoddi3` | 5-stage | 1735.6 | 513.3 | 1189.4 | 290.9 | 145.5 | 145.5 |
| | 5-stage, perfect BTC | 1307.6 | 439.9 | 873.2 | 256.9 | 136.4 | 136.4 |
| | 3-stage | 1791.9 | 525.2 | 1258.7 | 323.5 | 175.2 | 175.2 |
| `__divdi3` | 5-stage | 1717.2 | 1397.7 | 1222.9 | 377.2 | 168.0 | 168.0 |
| | 5-stage, perfect BTC | 1301.3 | 1310.7 | 901.7 | 336.4 | 157.3 | 157.3 |
| | 3-stage | 1779.8 | 1425.6 | 1295.0 | 436.4 | 197.9 | 197.9 |
| `__udivdi3` | 5-stage | 1671.1 | 1374.1 | 1191.1 | 360.8 | 134.4 | 134.4 |
| | 5-stage, perfect BTC | 1263.2 | 1289.9 | 875.5 | 323.5 | 126.4 | 126.4 |
| | 3-stage | 1730.3 | 1398.8 | 1261.1 | 416.0 | 158.3 | 158.3 |

- With no branch target cache, and on the three-stage pipeline, nothing
  is slower on average.  With a perfect cache, division with no options
  is: `__divdi3` by 0.7% and `__udivdi3` by 2.1%.  Upstream's long
  division calls the software `__udivsi3`, about 150 taken branches per
  call without a delay slot, which is where the cache helps it.
- The signed figures are the same as before 2026-11-14.  The unsigned
  ones rose 30% to 45% with the corrected vectors; the comparisons hold.
- Data hazards add 3.8% to 5.5% to the `full` figures above, at most
  6.2% for any variant with `full`, and under 1% for every variant with
  the other options; they change no comparison.  [`results/tables.md`](results/tables.md)
  has them for every variant.
- Little-endian, in [`results/tables-le.md`](results/tables-le.md), is
  within 1.2% of big-endian for every variant above.

The figures were made with `patches/gcc` as it was at microblaze-testsuite
`548ad83`, the libgcc series only.  `reproduce.sh` applies whatever
`patches/gcc` holds, which now includes later series; to reproduce the
saved files exactly, run it from a checkout of `548ad83` with this
directory's `mbcount.c`, `gen.c` and `run.sh`.

## Code size

Bytes of `.text` and `.rodata` for `__moddi3`, from
[`size.sh`](size.sh) (`make size-moddi3`), saved in
[`results/size.txt`](results/size.txt): `-O2`, as libgcc is built,
big-endian, gcc `df809a029`. "Own" is the routine's object alone;
"linked" is a `--gc-sections` link with `__moddi3` as the entry point,
which adds every libgcc helper it pulls in. "Patched" is libgcc2.c with
`patches/gcc` 0001-0003, the libgcc series.

| CPU options | `moddi3.S` | `moddi3-new.S` | generic, own | generic, linked | patched, own | patched, linked |
|---|---:|---:|---:|---:|---:|---:|
| none (`-mcpu=v4.00.a`, what libgcc ships) | **176** | 192 | 4188 | 4776 | 604 | 1012 |
| `-mxl-barrel-shift` | **176** | 192 | 2120 | 2704 | 496 | 904 |
| `-mno-xl-soft-mul` | **176** | 192 | 3264 | 3816 | 596 | 996 |
| `-mno-xl-soft-mul -mxl-multiply-high` | **176** | 192 | 3248 | 3800 | 596 | 996 |
| `-mcpu=v11.00.a -mxl-pattern-compare` | **176** | 192 | 4180 | 4768 | 584 | 584 |
| `-mno-xl-soft-div` | **176** | 192 | 4276 | 4528 | 4276 | 4528 |
| `mlib` | **176** | 192 | 1904 | 2444 | 496 | 904 |
| `nodiv` | **176** | 192 | 1896 | 2436 | 476 | 476 |
| `full` | **176** | 192 | 1688 | 1932 | 1688 | 1932 |

- The assembly is the smallest everywhere, needs no helper, and has no
  option-dependent code, so its size never changes.
- The generic C is 9.6 to 27 times its size, linked. It calls
  `__udivsi3`, `__umodsi3` and `__mulsi3` and reads the 256-byte
  `__clz_tab`; a hardware multiplier drops `__mulsi3`, a divider the
  32-bit divide helpers, but `__clz_tab` stays.
- Without a divider the series makes it 2.7 to 5.8 times the assembly,
  linked (476 to 1012 bytes). Its loop calls only `__clzdi2`, which
  pattern-compare's `clz` replaces. With a divider `microblaze-lib.h`
  selects upstream's code, so the columns match; that 1.7 KB is what
  buys the 5.7-fold speed-up over `moddi3.S` (see "Dropping
  `moddi3.S`").
- The linked figures are an upper bound: a program that already divides
  32-bit numbers in software pays for those helpers anyway, and the
  "own" column is its real cost.
- At `-Os`, which libgcc is not built with, the patched C is 288 to 336
  bytes own and 356 to 892 linked (it then also calls `__ashldi3`), and
  the generic C with the divider is 1440 own, 1688 linked.

## Suggested follow-ups

In order of benefit for the effort:

1. **MicroBlaze back end**: shift right by 31 without a barrel shifter as
   `add`/`addc`, not 31 `srl`. It is general-purpose, small, and verified
   on QEMU.
2. **`moddi3.S` or the generic code, decide which.** The series in
   `patches/gcc/` drops `moddi3.S` for libgcc2.c (see "Dropping
   `moddi3.S`"). Keeping assembly instead, `moddi3-new.S` with the
   divisor aligned and no stack frame is 2.4 times faster than today's
   `moddi3.S`: 220.0 against 522.5. It cannot use a divider, though, and
   with one the generic code is 2.4 times faster than it.
3. **libgcc2.c, generic**: patches 1 and 2 of the gcc series help
   MicroBlaze but not Cortex-M0, where patch 2 slows `__moddi3` and
   `__umoddi3` by 27% and 46% (see "On a real no-divider target").
   Options: make them opt-in for targets that want them, through a macro
   only MicroBlaze defines; or keep libgcc2.c as it is and put the
   remainder loop in a MicroBlaze C file that replaces `moddi3.S`.
4. **Testsuite**: add `LLONG_MIN / 1` to `divmod-2.c`, the one corner no
   torture test reaches (see "Coverage").
5. **binutils**: send the five-patch series that fixes issue #40 and the
   three bugs the UG984 cross-check found, and adds a test of every
   instruction.
6. **QEMU**: report that `mbar 8` (Hibernate) does not halt; UG984 p. 285
   says `IMM & 24` enters sleep, QEMU tests `IMM & 16`.
7. **Packaging**: a `-mno-xl-soft-div` multilib, or the generic C when
   `__HAVE_HW_DIV__`, for cores with a divider (point 7).

## Files

| | |
|---|---|
| [`run.sh`](run.sh) | builds and runs everything; `make bench-moddi3` calls it |
| [`size.sh`](size.sh) | the code-size table; `make size-moddi3` calls it |
| [`bench.c`](bench.c), [`start.S`](start.S), [`link.ld`](link.ld) | the fixture |
| [`gen.c`](gen.c) | the vectors |
| [`mbcount.c`](mbcount.c) | the instruction-class plugin and the cycle estimates |
| [`summary.py`](summary.py), [`table.py`](table.py) | per-call figures and the side-by-side tables, with consistency checks |
| [`reproduce.sh`](reproduce.sh) | both toolchains from scratch, then `results/tables.md` |
| [`results/`](results/) | the saved results the published figures come from |
| [`moddi3-rem.c`](moddi3-rem.c) | the `rem`, `rem-fused` and `rem-left` variants |
| [`moddi3-new.S`](moddi3-new.S) | `moddi3.S` with the C's improvements, for comparison only |
| [`moddi3-stock.S`](moddi3-stock.S) | `moddi3.S` as it was before `3a721dc02`, byte for byte |

The upstream `moddi3.S` and `libgcc2.c` are read from the gcc tree's
`HEAD`, and the patched ones from its working tree, where `patches/gcc` has
been applied. Results,
logs and disassembly land in `work/bench/moddi3/`.
