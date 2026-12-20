// Temporary-copy key capture hook for WeChat macOS 4.x.
// Injected with DYLD_INSERT_LIBRARIES into a throw-away, ad-hoc signed copy of
// WeChat.app (never the official app). Interposes CCKeyDerivationPBKDF and
// writes matching 256000-round PBKDF2 password/salt candidates to a private
// file specified by WX_KEY_CAPTURE_OUT. When WX_KEY_CAPTURE_SALT is set (hex),
// only candidates for that database salt are written.
//
// The app validates every candidate against the SQLCipher first-page HMAC and
// deletes the capture file immediately afterwards. This library never prints
// secrets and never touches the official WeChat process.

#include <CommonCrypto/CommonHMAC.h>
#include <CommonCrypto/CommonKeyDerivation.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// PBKDF2 implementation using CCHmac (not interposed) so the hook does not
// need to resolve/call the original CCKeyDerivationPBKDF symbol. WeChat 4.x
// only uses kCCPBKDF2 (algorithm 2); SHA1/SHA256/SHA512 PRFs are supported.
static int wx_pbkdf2(CCPBKDFAlgorithm algorithm, const char *password,
                     size_t password_len, const uint8_t *salt, size_t salt_len,
                     CCPseudoRandomAlgorithm prf, unsigned rounds,
                     uint8_t *derived_key, size_t derived_key_len) {
    if (algorithm != kCCPBKDF2) return -1;
    if (rounds == 0 || derived_key_len == 0 || !derived_key) return -1;

    CCHmacAlgorithm hmac_alg;
    size_t hlen;
    switch (prf) {
        case kCCPRFHmacAlgSHA1:
            hmac_alg = kCCHmacAlgSHA1;
            hlen = CC_SHA1_DIGEST_LENGTH;
            break;
        case kCCPRFHmacAlgSHA256:
            hmac_alg = kCCHmacAlgSHA256;
            hlen = CC_SHA256_DIGEST_LENGTH;
            break;
        case kCCPRFHmacAlgSHA512:
            hmac_alg = kCCHmacAlgSHA512;
            hlen = CC_SHA512_DIGEST_LENGTH;
            break;
        default:
            return -1;
    }

    const uint8_t *pw = (const uint8_t *)(password ? password : (const char *)"");
    const uint8_t *sa = (const uint8_t *)(salt ? salt : (const uint8_t *)"");
    uint8_t u[CC_SHA512_DIGEST_LENGTH];
    uint8_t t[CC_SHA512_DIGEST_LENGTH];
    size_t produced = 0;
    uint32_t block = 1;

    while (produced < derived_key_len) {
        uint8_t be[4] = {
            (uint8_t)(block >> 24), (uint8_t)(block >> 16),
            (uint8_t)(block >> 8), (uint8_t)block
        };
        CCHmacContext ctx;
        CCHmacInit(&ctx, hmac_alg, pw, password_len);
        CCHmacUpdate(&ctx, sa, salt_len);
        CCHmacUpdate(&ctx, be, sizeof(be));
        CCHmacFinal(&ctx, u);
        memcpy(t, u, hlen);
        for (unsigned i = 1; i < rounds; i++) {
            CCHmacInit(&ctx, hmac_alg, pw, password_len);
            CCHmacUpdate(&ctx, u, hlen);
            CCHmacFinal(&ctx, u);
            for (size_t j = 0; j < hlen; j++) t[j] ^= u[j];
        }
        size_t take = derived_key_len - produced;
        if (take > hlen) take = hlen;
        memcpy(derived_key + produced, t, take);
        produced += take;
        block++;
    }
    return 0;
}

static void wxhex(const unsigned char *in, size_t n, char *out) {
    static const char *digits = "0123456789abcdef";
    for (size_t i = 0; i < n; i++) {
        out[2 * i] = digits[in[i] >> 4];
        out[2 * i + 1] = digits[in[i] & 0x0f];
    }
    out[2 * n] = '\0';
}

static int salt_matches_env(const uint8_t *salt, size_t salt_len) {
    const char *wanted = getenv("WX_KEY_CAPTURE_SALT");
    if (!wanted || !*wanted) return 1;
    if (salt_len > 64) return 0;
    char hex[2 * 64 + 1];
    wxhex(salt, salt_len, hex);
    return strcasecmp(hex, wanted) == 0;
}

static int hook_cc_key_derivation_pbkdf(CCPBKDFAlgorithm algorithm,
                                         const char *password,
                                         size_t password_len,
                                         const uint8_t *salt,
                                         size_t salt_len,
                                         CCPseudoRandomAlgorithm prf,
                                         unsigned rounds,
                                         uint8_t *derived_key,
                                         size_t derived_key_len) {
    int rc = wx_pbkdf2(algorithm, password, password_len, salt, salt_len,
                       prf, rounds, derived_key, derived_key_len);
    if (rc != 0) return rc;

    // WeChat 4.x macOS (branch B) derives each DB key as
    // PBKDF2-HMAC-SHA512(passphrase, salt, 256000, 32). Capture only that
    // shape and (optionally) only the salt requested by the app.
    if (rounds != 256000 || derived_key_len != 32 ||
        password_len == 0 || password_len > 128 ||
        salt_len == 0 || salt_len > 64) {
        return rc;
    }
    if (!salt_matches_env(salt, salt_len)) return rc;

    const char *out_path = getenv("WX_KEY_CAPTURE_OUT");
    if (!out_path || !*out_path) return rc;

    char pw_hex[2 * 128 + 1];
    char salt_hex[2 * 64 + 1];
    wxhex((const unsigned char *)password, password_len, pw_hex);
    wxhex(salt, salt_len, salt_hex);

    int fd = open(out_path, O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd < 0) return rc;
    (void)fchmod(fd, 0600);

    char line[1024];
    int n = snprintf(line, sizeof(line),
                     "rounds=%u pwdlen=%zu saltlen=%zu pwd=%s salt=%s\n",
                     rounds, password_len, salt_len, pw_hex, salt_hex);
    if (n > 0) {
        ssize_t ignored = write(fd, line, (size_t)n);
        (void)ignored;
    }
    close(fd);
    return rc;
}

#define WX_DYLD_INTERPOSE(replacement, replacee)                              \
    __attribute__((used)) static struct {                                     \
        const void *replacement;                                              \
        const void *replacee;                                                 \
    } _wx_interpose_##replacee                                                \
        __attribute__((section("__DATA,__interpose"))) = {                    \
            (const void *)(unsigned long)&replacement,                        \
            (const void *)(unsigned long)&replacee };

WX_DYLD_INTERPOSE(hook_cc_key_derivation_pbkdf, CCKeyDerivationPBKDF)
