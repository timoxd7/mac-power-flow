#pragma once
#include <stdbool.h>

/// Live SoC energy from the AppleCLPC driver's (ungated) energy reports.
/// On macOS 27 the IOReport "Energy Model" CPU/DRAM/ANE counters are only refreshed for
/// entitled samplers, so they appear frozen; CLPC publishes the same energies without that gate.
enum { CLPC_CPU, CLPC_GPU, CLPC_ANE, CLPC_DRAM, CLPC_DCS, CLPC_PACKAGE, CLPC_COUNT };

/// Subscribes to the reports for this SoC / macOS. Returns false when unsupported.
bool clpc_open(void);
/// Average power in watts per channel since the previous call. Returns false on failure
/// or on the very first call (no interval yet).
bool clpc_sample(double out[CLPC_COUNT]);
