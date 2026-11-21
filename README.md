# Tu-154B2 CE (Community Edition)

[![Nightly Build](https://github.com/Unicode4all/Tu-154B2-CE/actions/workflows/nightly-build.yml/badge.svg)](https://github.com/Unicode4all/Tu-154B2-CE/actions/workflows/nightly-build.yml)

## Overview
This is a continuation of the Tu-154B2 project by Masterskaya which itself is based on the original Tu-154M by Felis.
The intention is to fully overhaul the aircraft visuals and systems to bring it up to date with X-Plane 12.
This fork merges the legacy `plugins/xtlua/` scripts directly into SASL's LuaJIT runtime and applies some performance optimizations.

## Changes

- **Merged XTLua into SASL:** Consolidated all legacy XTLua scripts directly into the SASL 3 LuaJIT runtime.
- **CPU & Draw Optimizations:** Culled off-screen 2D panel rendering, optimized TAWS and Groza radar drawing, and staggered background systems across frames (flight controls, ABSU, engines, and primary displays still run every frame).
- **Lower VRAM & Disk Usage:** Lazy-loaded PA-3 moving map textures (~480 MB VRAM saved when off) and buffered MSRP black-box disk writes.
---

## Adjusting the Throttle Rate

To tune CPU load, edit `local THROTTLE_DIVISOR = 3` near the top of `plugins/sasl/data/modules/Custom Module/perf_scheduler.lua`:

- `1` — Every frame (no throttling)
- `2` — 1/2 framerate
- `3` — 1/3 framerate *(default)*
- `4` — 1/4 framerate

## Installation
- Grab the repository into your X-Plane 12's Aircraft directory.

## What about the Tu-154M? Is it abandoned?

Essentially... yes. The B2 variant is now considered the primary variant. After overhaul it'll serve
as a base for M variant.
