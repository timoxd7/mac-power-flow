#pragma once
#include <stdint.h>

/// Shared between the app and the privileged helper.
#define POWERFLOW_HELPER_LABEL "local.powerflow.helper"
/// Bump when the reply format changes; the app then offers to update the helper.
#define POWERFLOW_HELPER_VERSION 1

/// One process's cumulative counters, as returned by the helper (packed array in "data").
typedef struct {
    int32_t pid;
    int32_t reserved;
    uint64_t energy_nj;   // rusage ri_energy_nj
    uint64_t cpu_time;    // ri_user_time + ri_system_time, mach absolute time units
} powerflow_proc_counters;
