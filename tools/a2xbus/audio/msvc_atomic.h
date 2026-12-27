#pragma once
#include <intrin.h>
#include <stdint.h>
#define __atomic_load_n(p, order) ((uint32_t)_InterlockedCompareExchange((volatile long *)(p),0,0))
#define __atomic_store_n(p, value, order) ((void)_InterlockedExchange((volatile long *)(p),(long)(value)))
