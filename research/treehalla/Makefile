# Treehalla build and verification orchestration.
# Prerequisites on PATH: cargo/rustc (R0/R1 controls), odin (O0/engine
# services), ghc (H0), rustc (R2/R3) and perl with core modules. P0 needs
# swipl, T1/T2/R3 need Trealla (tpl/libtrealla.a), X1/X2 need XSB, D0 needs
# Souffle, as recorded in README.md and toolchains.lock.

PERL  ?= perl
ODIN  ?= odin
GHC   ?= ghc
CARGO ?= cargo
ROOT  := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../..)
TOOLING ?= $(ROOT)/.tooling

.PHONY: all controls odin haskell rust engines R2 R3 T1 T2 X1 X2 D0 test clean

all: controls odin haskell rust engines

odin:
	mkdir -p odin/bin
	cd odin && $(ODIN) build service -out:bin/latchguard-mcp -o:speed
	cd odin && $(ODIN) build hook -out:bin/latchguard-hook -o:speed

haskell:
	mkdir -p controls/haskell/bin controls/haskell/build/obj
	cd controls/haskell && $(GHC) -O2 -Wall -isrc -outputdir build/obj -o bin/latchguard-hook src/HookMain.hs
	cd controls/haskell && $(GHC) -O2 -Wall -isrc -outputdir build/obj -o bin/latchguard-mcp src/ServiceMain.hs

controls:
	cd $(ROOT)/latchguard && $(CARGO) build --locked --workspace
	cd $(ROOT)/latchguard && $(CARGO) build --locked --release --workspace

rust: R2 R3

R2:
	bash controls/rust-min/build.sh

R3:
	bash controls/rust-trealla/build.sh

engines: T1 T2 X1 X2 D0

T1:
	mkdir -p configs/T1/bin
	cd odin && $(ODIN) build hook -out:../configs/T1/bin/latchguard-hook -o:speed
	cd odin && $(ODIN) build engines/t1 -out:../configs/T1/bin/latchguard-mcp -o:speed

T2:
	mkdir -p configs/T2/bin
	cd odin && $(ODIN) build hook -out:../configs/T2/bin/latchguard-hook -o:speed
	cd odin && $(ODIN) build engines/t2 -out:../configs/T2/bin/latchguard-mcp -o:speed -extra-linker-flags:"-L$(TOOLING)/lib -l:libtrealla.a -lm"

X1:
	mkdir -p configs/X1/bin
	cd odin && $(ODIN) build hook -out:../configs/X1/bin/latchguard-hook -o:speed
	cd odin && $(ODIN) build engines/x1 -out:../configs/X1/bin/latchguard-mcp -o:speed

X2:
	bash configs/X2/build.sh

D0:
	mkdir -p configs/D0/bin
	cd odin && $(ODIN) build hook -out:../configs/D0/bin/latchguard-hook -o:speed
	cd odin && $(ODIN) build engines/d0 -out:../configs/D0/bin/latchguard-mcp -o:speed

test:
	cd $(ROOT) && $(PERL) research/treehalla/tests/hook.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/policy.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/protocol.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/differential.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/faults.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/lifecycle.t

clean:
	rm -rf odin/bin controls/haskell/bin controls/haskell/build
	rm -rf controls/rust-min/bin controls/rust-trealla/bin configs/*/bin
