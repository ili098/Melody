#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <stdlib.h>
#include <zlib.h>

/* QQ Music's DES variant (as used by QRC lyrics). Ported from LDDC's
 * tripledes.py, which mirrors the QQMusicDecoder DESHelper bit layout. It is
 * NOT standard DES: the bit numbering differs, so CommonCrypto cannot be used.
 */

static int bitnum(const uint8_t *a, int b, int c) {
    int idx = (b / 32) * 4 + 3 - (b % 32) / 8;
    return ((a[idx] >> (7 - b % 8)) & 1) << c;
}

static uint32_t bitnum_intr(uint32_t a, int b, int c) {
    return ((a >> (31 - b)) & 1u) << c;
}

static uint32_t bitnum_intl(uint32_t a, int b, int c) {
    return ((a << b) & 0x80000000u) >> c;
}

static int sbox_bit(int a) {
    return (a & 32) | ((a & 31) >> 1) | ((a & 1) << 4);
}

static const uint8_t sbox[8][64] = {
    {14,4,13,1,2,15,11,8,3,10,6,12,5,9,0,7,
     0,15,7,4,14,2,13,1,10,6,12,11,9,5,3,8,
     4,1,14,8,13,6,2,11,15,12,9,7,3,10,5,0,
     15,12,8,2,4,9,1,7,5,11,3,14,10,0,6,13},
    {15,1,8,14,6,11,3,4,9,7,2,13,12,0,5,10,
     3,13,4,7,15,2,8,15,12,0,1,10,6,9,11,5,
     0,14,7,11,10,4,13,1,5,8,12,6,9,3,2,15,
     13,8,10,1,3,15,4,2,11,6,7,12,0,5,14,9},
    {10,0,9,14,6,3,15,5,1,13,12,7,11,4,2,8,
     13,7,0,9,3,4,6,10,2,8,5,14,12,11,15,1,
     13,6,4,9,8,15,3,0,11,1,2,12,5,10,14,7,
     1,10,13,0,6,9,8,7,4,15,14,3,11,5,2,12},
    {7,13,14,3,0,6,9,10,1,2,8,5,11,12,4,15,
     13,8,11,5,6,15,0,3,4,7,2,12,1,10,14,9,
     10,6,9,0,12,11,7,13,15,1,3,14,5,2,8,4,
     3,15,0,6,10,10,13,8,9,4,5,11,12,7,2,14},
    {2,12,4,1,7,10,11,6,8,5,3,15,13,0,14,9,
     14,11,2,12,4,7,13,1,5,0,15,10,3,9,8,6,
     4,2,1,11,10,13,7,8,15,9,12,5,6,3,0,14,
     11,8,12,7,1,14,2,13,6,15,0,9,10,4,5,3},
    {12,1,10,15,9,2,6,8,0,13,3,4,14,7,5,11,
     10,15,4,2,7,12,9,5,6,1,13,14,0,11,3,8,
     9,14,15,5,2,8,12,3,7,0,4,10,1,13,11,6,
     4,3,2,12,9,5,15,10,11,14,1,7,6,0,8,13},
    {4,11,2,14,15,0,8,13,3,12,9,7,5,10,6,1,
     13,0,11,7,4,9,1,10,14,3,5,12,2,15,8,6,
     1,4,11,13,12,3,7,14,10,15,6,8,0,5,9,2,
     6,11,13,8,1,4,10,7,9,5,0,15,14,2,3,12},
    {13,2,8,4,6,15,11,1,10,9,3,14,5,0,12,7,
     1,15,13,8,10,3,7,4,12,5,6,11,0,14,9,2,
     7,11,4,1,9,12,14,2,0,6,10,13,15,3,5,8,
     2,1,14,7,4,10,8,13,15,12,9,0,3,5,6,11},
};

static void initial_permutation(const uint8_t *in, uint32_t *s0, uint32_t *s1) {
    *s0 = (uint32_t)(bitnum(in,57,31) | bitnum(in,49,30) | bitnum(in,41,29) | bitnum(in,33,28) |
                     bitnum(in,25,27) | bitnum(in,17,26) | bitnum(in,9,25)  | bitnum(in,1,24)  |
                     bitnum(in,59,23) | bitnum(in,51,22) | bitnum(in,43,21) | bitnum(in,35,20) |
                     bitnum(in,27,19) | bitnum(in,19,18) | bitnum(in,11,17) | bitnum(in,3,16)  |
                     bitnum(in,61,15) | bitnum(in,53,14) | bitnum(in,45,13) | bitnum(in,37,12) |
                     bitnum(in,29,11) | bitnum(in,21,10) | bitnum(in,13,9)  | bitnum(in,5,8)   |
                     bitnum(in,63,7)  | bitnum(in,55,6)  | bitnum(in,47,5)  | bitnum(in,39,4)  |
                     bitnum(in,31,3)  | bitnum(in,23,2)  | bitnum(in,15,1)  | bitnum(in,7,0));
    *s1 = (uint32_t)(bitnum(in,56,31) | bitnum(in,48,30) | bitnum(in,40,29) | bitnum(in,32,28) |
                     bitnum(in,24,27) | bitnum(in,16,26) | bitnum(in,8,25)  | bitnum(in,0,24)  |
                     bitnum(in,58,23) | bitnum(in,50,22) | bitnum(in,42,21) | bitnum(in,34,20) |
                     bitnum(in,26,19) | bitnum(in,18,18) | bitnum(in,10,17) | bitnum(in,2,16)  |
                     bitnum(in,60,15) | bitnum(in,52,14) | bitnum(in,44,13) | bitnum(in,36,12) |
                     bitnum(in,28,11) | bitnum(in,20,10) | bitnum(in,12,9)  | bitnum(in,4,8)   |
                     bitnum(in,62,7)  | bitnum(in,54,6)  | bitnum(in,46,5)  | bitnum(in,38,4)  |
                     bitnum(in,30,3)  | bitnum(in,22,2)  | bitnum(in,14,1)  | bitnum(in,6,0));
}

static void inverse_permutation(uint32_t s0, uint32_t s1, uint8_t *out) {
    out[3] = (uint8_t)(bitnum_intr(s1,7,7) | bitnum_intr(s0,7,6) | bitnum_intr(s1,15,5) |
                       bitnum_intr(s0,15,4) | bitnum_intr(s1,23,3) | bitnum_intr(s0,23,2) |
                       bitnum_intr(s1,31,1) | bitnum_intr(s0,31,0));
    out[2] = (uint8_t)(bitnum_intr(s1,6,7) | bitnum_intr(s0,6,6) | bitnum_intr(s1,14,5) |
                       bitnum_intr(s0,14,4) | bitnum_intr(s1,22,3) | bitnum_intr(s0,22,2) |
                       bitnum_intr(s1,30,1) | bitnum_intr(s0,30,0));
    out[1] = (uint8_t)(bitnum_intr(s1,5,7) | bitnum_intr(s0,5,6) | bitnum_intr(s1,13,5) |
                       bitnum_intr(s0,13,4) | bitnum_intr(s1,21,3) | bitnum_intr(s0,21,2) |
                       bitnum_intr(s1,29,1) | bitnum_intr(s0,29,0));
    out[0] = (uint8_t)(bitnum_intr(s1,4,7) | bitnum_intr(s0,4,6) | bitnum_intr(s1,12,5) |
                       bitnum_intr(s0,12,4) | bitnum_intr(s1,20,3) | bitnum_intr(s0,20,2) |
                       bitnum_intr(s1,28,1) | bitnum_intr(s0,28,0));
    out[7] = (uint8_t)(bitnum_intr(s1,3,7) | bitnum_intr(s0,3,6) | bitnum_intr(s1,11,5) |
                       bitnum_intr(s0,11,4) | bitnum_intr(s1,19,3) | bitnum_intr(s0,19,2) |
                       bitnum_intr(s1,27,1) | bitnum_intr(s0,27,0));
    out[6] = (uint8_t)(bitnum_intr(s1,2,7) | bitnum_intr(s0,2,6) | bitnum_intr(s1,10,5) |
                       bitnum_intr(s0,10,4) | bitnum_intr(s1,18,3) | bitnum_intr(s0,18,2) |
                       bitnum_intr(s1,26,1) | bitnum_intr(s0,26,0));
    out[5] = (uint8_t)(bitnum_intr(s1,1,7) | bitnum_intr(s0,1,6) | bitnum_intr(s1,9,5) |
                       bitnum_intr(s0,9,4) | bitnum_intr(s1,17,3) | bitnum_intr(s0,17,2) |
                       bitnum_intr(s1,25,1) | bitnum_intr(s0,25,0));
    out[4] = (uint8_t)(bitnum_intr(s1,0,7) | bitnum_intr(s0,0,6) | bitnum_intr(s1,8,5) |
                       bitnum_intr(s0,8,4) | bitnum_intr(s1,16,3) | bitnum_intr(s0,16,2) |
                       bitnum_intr(s1,24,1) | bitnum_intr(s0,24,0));
}

static uint32_t f(uint32_t state, const uint8_t *key) {
    uint32_t t1 = (bitnum_intl(state,31,0) | ((state & 0xf0000000u) >> 1) | bitnum_intl(state,4,5)  |
                   bitnum_intl(state,3,6)  | ((state & 0x0f000000u) >> 3) | bitnum_intl(state,8,11) |
                   bitnum_intl(state,7,12) | ((state & 0x00f00000u) >> 5) | bitnum_intl(state,12,17) |
                   bitnum_intl(state,11,18) | ((state & 0x000f0000u) >> 7) | bitnum_intl(state,16,23));
    uint32_t t2 = (bitnum_intl(state,15,0) | ((state & 0x0000f000u) << 15) | bitnum_intl(state,20,5)  |
                   bitnum_intl(state,19,6) | ((state & 0x00000f00u) << 13) | bitnum_intl(state,24,11) |
                   bitnum_intl(state,23,12) | ((state & 0x000000f0u) << 11) | bitnum_intl(state,28,17) |
                   bitnum_intl(state,27,18) | ((state & 0x0000000fu) << 9)  | bitnum_intl(state,0,23));

    uint8_t l[6];
    l[0] = (uint8_t)((t1 >> 24) & 0xff) ^ key[0];
    l[1] = (uint8_t)((t1 >> 16) & 0xff) ^ key[1];
    l[2] = (uint8_t)((t1 >> 8) & 0xff)  ^ key[2];
    l[3] = (uint8_t)((t2 >> 24) & 0xff) ^ key[3];
    l[4] = (uint8_t)((t2 >> 16) & 0xff) ^ key[4];
    l[5] = (uint8_t)((t2 >> 8) & 0xff)  ^ key[5];

    state = ((uint32_t)sbox[0][sbox_bit(l[0] >> 2)] << 28) |
            ((uint32_t)sbox[1][sbox_bit((uint8_t)(((l[0] & 0x03) << 4) | (l[1] >> 4)))] << 24) |
            ((uint32_t)sbox[2][sbox_bit((uint8_t)(((l[1] & 0x0f) << 2) | (l[2] >> 6)))] << 20) |
            ((uint32_t)sbox[3][sbox_bit(l[2] & 0x3f)] << 16) |
            ((uint32_t)sbox[4][sbox_bit(l[3] >> 2)] << 12) |
            ((uint32_t)sbox[5][sbox_bit((uint8_t)(((l[3] & 0x03) << 4) | (l[4] >> 4)))] << 8) |
            ((uint32_t)sbox[6][sbox_bit((uint8_t)(((l[4] & 0x0f) << 2) | (l[5] >> 6)))] << 4) |
            (uint32_t)sbox[7][sbox_bit(l[5] & 0x3f)];

    return (bitnum_intl(state,15,0)  | bitnum_intl(state,6,1)   | bitnum_intl(state,19,2)  |
            bitnum_intl(state,20,3)  | bitnum_intl(state,28,4)  | bitnum_intl(state,11,5)  |
            bitnum_intl(state,27,6)  | bitnum_intl(state,16,7)  | bitnum_intl(state,0,8)   |
            bitnum_intl(state,14,9)  | bitnum_intl(state,22,10) | bitnum_intl(state,25,11) |
            bitnum_intl(state,4,12)  | bitnum_intl(state,17,13) | bitnum_intl(state,30,14) |
            bitnum_intl(state,9,15)  | bitnum_intl(state,1,16)  | bitnum_intl(state,7,17)  |
            bitnum_intl(state,23,18) | bitnum_intl(state,13,19) | bitnum_intl(state,31,20) |
            bitnum_intl(state,26,21) | bitnum_intl(state,2,22)  | bitnum_intl(state,8,23)  |
            bitnum_intl(state,18,24) | bitnum_intl(state,12,25) | bitnum_intl(state,29,26) |
            bitnum_intl(state,5,27)  | bitnum_intl(state,21,28) | bitnum_intl(state,10,29) |
            bitnum_intl(state,3,30)  | bitnum_intl(state,24,31));
}

static void des_crypt(const uint8_t *in, uint8_t *out, const uint8_t key[16][6]) {
    uint32_t s0, s1;
    initial_permutation(in, &s0, &s1);
    for (int i = 0; i < 15; i++) {
        uint32_t previous = s1;
        s1 = f(s1, key[i]) ^ s0;
        s0 = previous;
    }
    s0 = f(s1, key[15]) ^ s0;
    inverse_permutation(s0, s1, out);
}

static void key_schedule(const uint8_t *key, int decrypt, uint8_t schedule[16][6]) {
    static const int shift[16] = {1,1,2,2,2,2,2,2,1,2,2,2,2,2,2,1};
    static const int perm_c[28] = {56,48,40,32,24,16,8,0,57,49,41,33,25,17,9,1,58,50,42,34,26,18,10,2,59,51,43,35};
    static const int perm_d[28] = {62,54,46,38,30,22,14,6,61,53,45,37,29,21,13,5,60,52,44,36,28,20,12,4,27,19,11,3};
    static const int compression[48] = {13,16,10,23,0,4,2,27,14,5,20,9,22,18,11,3,25,7,15,6,26,19,12,1,40,51,30,36,
                                        46,54,29,39,50,44,32,47,43,48,38,55,33,52,45,41,49,35,28,31};

    uint32_t c = 0, d = 0;
    for (int i = 0; i < 28; i++) {
        c |= (uint32_t)bitnum(key, perm_c[i], 31 - i);
        d |= (uint32_t)bitnum(key, perm_d[i], 31 - i);
    }
    for (int i = 0; i < 16; i++) {
        int s = shift[i];
        c = ((c << s) | (c >> (28 - s))) & 0xfffffff0u;
        d = ((d << s) | (d >> (28 - s))) & 0xfffffff0u;
        int target = decrypt ? 15 - i : i;
        memset(schedule[target], 0, 6);
        for (int j = 0; j < 24; j++) {
            schedule[target][j / 8] |= (uint8_t)bitnum_intr(c, compression[j], 7 - (j % 8));
        }
        for (int j = 24; j < 48; j++) {
            schedule[target][j / 8] |= (uint8_t)bitnum_intr(d, compression[j] - 27, 7 - (j % 8));
        }
    }
}

/* Decrypts `length` bytes (multiple of 8) in place using 3DES-ECB. */
void kumone_qq_des_decrypt(uint8_t *data, size_t length, const uint8_t key[24]) {
    uint8_t k1[16][6], k2[16][6], k3[16][6];
    key_schedule(key + 16, 1, k1);
    key_schedule(key + 8, 0, k2);
    key_schedule(key, 1, k3);
    uint8_t block[8], out[8];
    for (size_t offset = 0; offset + 8 <= length; offset += 8) {
        memcpy(block, data + offset, 8);
        des_crypt(block, out, k1);
        des_crypt(out, block, k2);
        des_crypt(block, out, k3);
        memcpy(data + offset, out, 8);
    }
}

/* Inflates a zlib stream. Returns 0 on success; caller frees *out. */
int kumone_zlib_inflate(const uint8_t *input, size_t input_length, uint8_t **out, size_t *out_length) {
    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    if (inflateInit(&stream) != Z_OK) return -1;
    size_t capacity = input_length * 12 + 4096;
    uint8_t *buffer = malloc(capacity);
    if (!buffer) { inflateEnd(&stream); return -1; }
    stream.next_in = (Bytef *)input;
    stream.avail_in = (uInt)input_length;
    size_t used = 0;
    for (;;) {
        if (used == capacity) {
            capacity *= 2;
            uint8_t *grown = realloc(buffer, capacity);
            if (!grown) { free(buffer); inflateEnd(&stream); return -1; }
            buffer = grown;
        }
        stream.next_out = buffer + used;
        stream.avail_out = (uInt)(capacity - used);
        int status = inflate(&stream, Z_NO_FLUSH);
        used = capacity - stream.avail_out;
        if (status == Z_STREAM_END) break;
        if (status != Z_OK && status != Z_BUF_ERROR) {
            free(buffer); inflateEnd(&stream); return -1;
        }
        if (status == Z_BUF_ERROR && used < capacity) {
            free(buffer); inflateEnd(&stream); return -1;
        }
    }
    inflateEnd(&stream);
    *out = buffer;
    *out_length = used;
    return 0;
}
