# Treehalla build and verification orchestration.
# Prerequisites on PATH: cargo/rustc (R0/R1 controls), odin (O0),
# ghc (H0) and perl with core modules. P0 needs swipl on PATH at runtime.
# On a standard toolchain installation GHC links against the system libgmp.
# In this container GHC linking needs LIBRARY_PATH pointing at libgmp.so; see
# README.md and toolchains.lock.

PERL  ?= perl
ODIN  ?= odin
GHC   ?= ghc
CARGO ?= cargo
ROOT  := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../..)

.PHONY: all odin haskell controls test clean

all: controls odin haskell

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

test:
	cd $(ROOT) && $(PERL) research/treehalla/tests/hook.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/policy.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/protocol.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/differential.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/faults.t
	cd $(ROOT) && $(PERL) research/treehalla/tests/lifecycle.t

clean:
	rm -rf odin/bin controls/haskell/bin controls/haskell/build
