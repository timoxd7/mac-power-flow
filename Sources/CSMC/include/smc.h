#pragma once
#include <stdbool.h>

/// Opens a connection to the AppleSMC user client. Returns false if unavailable.
bool smc_open(void);
void smc_close(void);
/// Reads a numeric SMC key (flt, ui8/16/32, si8/16/32) as a double. Returns false if the key is missing.
bool smc_read(const char key[4], double *out);
