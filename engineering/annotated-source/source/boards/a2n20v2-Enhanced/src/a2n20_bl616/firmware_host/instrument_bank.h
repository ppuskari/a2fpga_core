#ifndef A2FPGA_INSTRUMENT_BANK_H
#define A2FPGA_INSTRUMENT_BANK_H
#include <stdbool.h>
bool instrument_bank_supported(void);
/* Queue request; completion is reported by status, not return value. */
bool instrument_bank_load(const char *path);
void instrument_bank_poll(void);
bool instrument_bank_busy(void);
const char *instrument_bank_status(void);
bool instrument_bank_builtin(void);
int instrument_bank_profile(void);
bool instrument_bank_profile_allowed(unsigned profile);
bool instrument_bank_set_profile(unsigned profile);
const char *instrument_bank_name(void);
const char *instrument_bank_type(void);
unsigned instrument_bank_size(void);
#endif
