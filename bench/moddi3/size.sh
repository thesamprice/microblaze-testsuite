#!/bin/sh
# Static size of __moddi3 for each set of CPU options: the assembly
# routines against libgcc2.c's generic C, before and after the libgcc
# series.  No QEMU needed.  "make size-moddi3" runs this with:
#
#   TOOLBIN    the directory holding microblaze-elf-gcc
#   GCC_SRC    the gcc tree.  Its HEAD gives upstream libgcc2.c and
#              moddi3.S; the series, patches/gcc/0001-0003, is applied to
#              copies of them here, whatever GCC_SRC's working tree holds.
#   GCC_BUILD  the gcc build tree, for the headers libgcc2.c needs
#   OUT        where to write the objects and size.txt
#   OPT        the optimization flags, default -O2 as libgcc is built
#
# The variants:
#
#   asm        moddi3.S as upstream has it
#   asm-new    moddi3-new.S here
#   generic    upstream libgcc2.c's __moddi3
#   patched    libgcc2.c and microblaze-lib.h with the series applied
#
# Each line of size.txt is "OPTS VARIANT OWN LINKED [HELPERS]": OWN is
# the .text and .rodata of the routine's object, LINKED the same for a
# --gc-sections link with __moddi3 as the entry point and libgcc's
# upstream helpers (32-bit divide and multiply, the leading-zero count and its
# table, the double-word shifts) available, so it adds the helpers the
# routine pulls in.  HELPERS lists its undefined symbols.
set -e
: "${TOOLBIN:?}" "${GCC_SRC:?}" "${GCC_BUILD:?}" "${OUT:?}"
OPT=${OPT:--O2}
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
CC=$TOOLBIN/microblaze-elf-gcc
AR=$TOOLBIN/microblaze-elf-ar
NM=$TOOLBIN/microblaze-elf-nm
SIZE=$TOOLBIN/microblaze-elf-size
LIBGCC_SRC=$GCC_SRC/libgcc

rm -rf "$OUT/size"
mkdir -p "$OUT/size/up/libgcc/config/microblaze" "$OUT/size/tm/up" \
  "$OUT/size/tm/pa"
S=$OUT/size
for f in libgcc/libgcc2.c libgcc/config/microblaze/moddi3.S \
	 libgcc/config/microblaze/t-microblaze \
	 libgcc/config/microblaze/udivsi3.S \
	 libgcc/config/microblaze/umodsi3.S libgcc/config/microblaze/mulsi3.S; do
  git -C "$GCC_SRC" show HEAD:$f > "$S/up/$f"
done
cp -R "$S/up" "$S/pa"
(cd "$S/pa" && GIT_CEILING_DIRECTORIES=$S git apply \
  --include='libgcc/libgcc2.c' --include='libgcc/config/microblaze/*' \
  "$REPO"/patches/gcc/0001-*.patch "$REPO"/patches/gcc/0002-*.patch \
  "$REPO"/patches/gcc/0003-*.patch)
printf '#ifndef LIBGCC_TM_H\n#define LIBGCC_TM_H\n#endif\n' \
  > "$S/tm/up/libgcc_tm.h"
printf '#ifndef LIBGCC_TM_H\n#define LIBGCC_TM_H\n#include "%s"\n#endif\n' \
  "$S/pa/libgcc/config/microblaze/microblaze-lib.h" > "$S/tm/pa/libgcc_tm.h"
# As in run.sh: what libgcc's Makefile passes to libgcc2.c.
L2="-DIN_GCC -DIN_LIBGCC2 -DCROSS_DIRECTORY_STRUCTURE -fbuilding-libgcc
    -Dinhibit_libc -fvisibility=hidden -DHIDE_EXPORTS
    -I$GCC_BUILD/microblaze-elf/libgcc -I$GCC_BUILD/gcc
    -I$LIBGCC_SRC -I$GCC_SRC/gcc -I$GCC_SRC/include"
L2=$(echo $L2)

MLIB="-mxl-barrel-shift -mno-xl-soft-mul -mxl-multiply-high"
NODIV="-mcpu=v11.00.a $MLIB -mxl-pattern-compare -mxl-reorder"
RESULTS=$OUT/size.txt
: > "$RESULTS"
for f in def bs mul mulh pcmp div mlib nodiv full; do
  case $f in
    def)   F= ;;
    bs)    F=-mxl-barrel-shift ;;
    mul)   F=-mno-xl-soft-mul ;;
    mulh)  F="-mno-xl-soft-mul -mxl-multiply-high" ;;
    pcmp)  F="-mcpu=v11.00.a -mxl-pattern-compare" ;;
    div)   F=-mno-xl-soft-div ;;
    mlib)  F=$MLIB ;;
    nodiv) F=$NODIV ;;
    full)  F="$NODIV -mno-xl-soft-div" ;;
  esac
  o=$S/$f
  mkdir -p $o
  for h in udivsi3 umodsi3 mulsi3; do
    $CC $OPT $F -c "$S/up/libgcc/config/microblaze/$h.S" -o $o/h-$h.o
  done
  for h in clz clzdi2 ashldi3 lshrdi3 ashrdi3; do
    $CC $OPT $F -I"$S/tm/up" $L2 -DL_$h -c "$S/up/libgcc/libgcc2.c" \
      -o $o/h-$h.o
  done
  $AR rc $o/help.a $o/h-*.o
  for v in asm asm-new generic patched; do
    case $v in
      asm)     $CC $OPT $F -c "$S/up/libgcc/config/microblaze/moddi3.S" \
		 -o $o/$v.o ;;
      asm-new) $CC $OPT $F -c "$HERE/moddi3-new.S" -o $o/$v.o ;;
      generic) $CC $OPT $F -I"$S/tm/up" $L2 -DL_moddi3 \
		 -c "$S/up/libgcc/libgcc2.c" -o $o/$v.o ;;
      patched) $CC $OPT $F -I"$S/tm/pa" $L2 -DL_moddi3 \
		 -c "$S/pa/libgcc/libgcc2.c" -o $o/$v.o ;;
    esac
    $CC $F -nostdlib -Wl,-e,__moddi3 -Wl,--gc-sections $o/$v.o $o/help.a \
      -o $o/$v.elf
    own=$($SIZE -A $o/$v.o | awk '$1 ~ /^\.(text|rodata)/ {s += $2} END {print s + 0}')
    linked=$($SIZE -A $o/$v.elf | awk '$1 ~ /^\.(text|rodata)/ {s += $2} END {print s + 0}')
    helpers=$($NM -u $o/$v.o | awk '{print $2}' | tr '\n' ' ' | sed 's/ $//')
    echo "$f $v $own $linked [$helpers]" | tee -a "$RESULTS"
  done
done
