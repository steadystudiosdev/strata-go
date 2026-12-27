#pragma once
// Threading on, so the DWA and B44 lookup tables are built once under pthread_once.
// Without it OpenEXRCore falls back to a plain flag, and decoders on other threads
// can read the tables half built (all zeros).
#define ILMTHREAD_THREADING_ENABLED 1
