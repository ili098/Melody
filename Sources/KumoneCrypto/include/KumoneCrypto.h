#ifndef KUMONE_CRYPTO_H
#define KUMONE_CRYPTO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// QQ 音乐 QRC 歌词使用的 3DES-ECB 变体（位序与标准 DES 不同）。
/// `data` 长度必须是 8 的倍数，原地解密。
void kumone_qq_des_decrypt(uint8_t *data, size_t length, const uint8_t key[24]);

/// zlib 解压。成功返回 0，`*out` 由调用方 free。
int kumone_zlib_inflate(const uint8_t *input, size_t input_length,
                        uint8_t **out, size_t *out_length);

#ifdef __cplusplus
}
#endif

#endif
