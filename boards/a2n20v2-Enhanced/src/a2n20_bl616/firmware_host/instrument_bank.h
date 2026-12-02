#ifndef A2FPGA_INSTRUMENT_BANK_H
#define A2FPGA_INSTRUMENT_BANK_H
#include <stdbool.h>
bool instrument_bank_supported(void);
bool instrument_bank_load(const char *path);
bool instrument_bank_builtin(void);
#endif
