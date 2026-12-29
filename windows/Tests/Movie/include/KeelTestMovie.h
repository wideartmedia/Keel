// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Koduje film H.264 z klatek NV12 podanych przez `draw`; zero oznacza sukces, inaczej kod HRESULT.
int32_t kt_movie(const char *path, int32_t width, int32_t height, double frameRate, int32_t count,
                 void (*draw)(int32_t frame, uint8_t *pixels, void *context), void *context);

#ifdef __cplusplus
}
#endif
