#pragma once
#include <stdint.h>
#include <stddef.h>
int qx_webp(const uint8_t *rgba, int w, int h, float q, int alpha, const uint8_t **out, size_t *n);
void qx_webp_free(const uint8_t *p);
