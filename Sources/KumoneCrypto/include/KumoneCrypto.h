#ifndef KUMONE_CRYPTO_H
#define KUMONE_CRYPTO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void kumone_qq_des_decrypt(uint8_t *data, size_t length, const uint8_t key[24]);

int kumone_zlib_inflate(const uint8_t *input, size_t input_length,
                        uint8_t **out, size_t *out_length);

#ifdef __cplusplus
}
#endif

#endif
