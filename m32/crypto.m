/* OpenSSL 0.9.8, CommonCrypto and IOKit for rewritten 32-bit Mac programs: what a Mac App Store receipt check needs.

   Such a check (Apple's sample code, which many apps used as it was) reads the receipt with libcrypto 0.9.8, a
   library macOS no longer ships, and walks its structures directly:
       PKCS7 *p7 = d2i_PKCS7_bio(BIO_new_file(path, "rb"), NULL);
       OBJ_obj2nid(p7->type) == NID_pkcs7_signed && OBJ_obj2nid(p7->d.sign->contents->type) == NID_pkcs7_data
       X509_STORE_add_cert(store, d2i_X509(NULL, &appleRoot, len)); PKCS7_verify(p7, NULL, store, NULL, out, 0) == 1
       ASN1_OCTET_STRING *o = p7->d.sign->contents->d.data;  ... ASN1_get_object over o->data ...
   and hashes the computer's GUID (the en0 MAC address, from IOKit) with SHA-1 to compare with the receipt's hash.
   So the structures here have 0.9.8's i386 layout in low memory, and the work is done by the Security framework:
   the receipt's signature is checked for real, with the certificates the program adds as the only trust anchors,
   as PKCS7_verify does. Only what such a check uses is here. */
#import <Foundation/Foundation.h>
#include <Security/Security.h>
#include <Security/CMSDecoder.h>
#include <CommonCrypto/CommonDigest.h>
#include <IOKit/IOKitLib.h>
#include "m32.h"

#define O(h) ((id)m32_o(h))
#define H(o) m32_h((void *)(o))
#define CF(h) ((CFTypeRef)m32_o(h))
static int g_ctrace = -1;
#define CTR(...) do { if (g_ctrace < 0) g_ctrace = getenv("M32_TRACE") != NULL; if (g_ctrace) fprintf(stderr, "m32 crypto: " __VA_ARGS__); } while (0)

/* ---- BIO: a low block {magic, data handle}; only memory and file BIOs */
#define BIO_MAGIC 0x42494f21u
typedef struct { uint32_t magic, data; } bio32;
static NSMutableData *bio_data(uint32_t b) { bio32 *x = P(b); return b && x->magic == BIO_MAGIC ? O(x->data) : nil; }
static uint32_t bio_new(NSData *d) {
    bio32 *x = lo_alloc(sizeof *x, 1); x->magic = BIO_MAGIC;
    NSMutableData *m = [d mutableCopy] ?: [NSMutableData new]; x->data = H(m);   /* the handle table keeps it */
    return A32(x);
}
MAC(OPENSSL_add_all_algorithms_noconf) { return 0; }
MAC(ERR_load_crypto_strings) { return 0; }
MAC(BIO_s_mem)     { static uint32_t *method; if (!method) method = lo_alloc(16, 1); return A32(method); }
MAC(BIO_new)       { return bio_new(nil); }
MAC(BIO_new_file)  { NSData *d = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:S(0)]]; CTR("BIO_new_file %s: %s\n", S(0), d ? "read" : "missing"); return d ? bio_new(d) : 0; }
MAC(BIO_free)      { bio32 *x = P(a[0]); if (a[0] && x->magic == BIO_MAGIC) { x->magic = 0; lo_free(x); } return 1; }

/* ---- PKCS7 in 0.9.8's i386 layout: PKCS7 {asn1, length, state, detached, type, d}, PKCS7_SIGNED {version, md_algs,
   cert, crl, signer_info, contents}, ASN1_STRING {length, type, data, flags}, ASN1_OBJECT {sn, ln, nid, ...}.
   A PKCS7 that d2i_PKCS7_bio made carries its decoder (a handle) in word 8, past the fields. */
enum { NID_pkcs7_data = 21, NID_pkcs7_signed = 22, V_ASN1_OCTET_STRING = 4 };
#define P7_MAGIC 0x50374d33u
static uint32_t asn1_object(int nid) { uint32_t *o = lo_alloc(24, 1); o[2] = (uint32_t)nid; return A32(o); }
MAC(OBJ_obj2nid)   { return a[0] ? ((uint32_t *)P(a[0]))[2] : 0; }
MAC(d2i_PKCS7_bio) {
    NSData *der = bio_data(a[0]);
    if (!der.length) return 0;
    CMSDecoderRef dec = NULL; CFDataRef content = NULL; size_t nsig = 0;
    if (CMSDecoderCreate(&dec) || CMSDecoderUpdateMessage(dec, der.bytes, der.length) || CMSDecoderFinalizeMessage(dec)
        || CMSDecoderGetNumSigners(dec, &nsig) || !nsig || CMSDecoderCopyContent(dec, &content) || !content) {
        CTR("d2i_PKCS7_bio: not a signed message\n");
        if (content) CFRelease(content);
        if (dec) CFRelease(dec);
        return 0;
    }
    uint32_t n = (uint32_t)CFDataGetLength(content);
    uint32_t *os = lo_alloc(16, 1), *inner = lo_alloc(48, 1), *sign = lo_alloc(32, 1), *p7 = lo_alloc(48, 1);
    uint8_t *bytes = lo_alloc(n + 1, 0); memcpy(bytes, CFDataGetBytePtr(content), n); CFRelease(content);
    os[0] = n; os[1] = V_ASN1_OCTET_STRING; os[2] = A32(bytes);
    inner[4] = asn1_object(NID_pkcs7_data); inner[5] = A32(os);
    sign[5] = A32(inner);
    p7[4] = asn1_object(NID_pkcs7_signed); p7[5] = A32(sign); p7[7] = P7_MAGIC; p7[8] = H(dec);
    CTR("d2i_PKCS7_bio: signed data, %u bytes of content, %zu signer(s)\n", n, nsig);
    if (a[1]) *(uint32_t *)P(a[1]) = A32(p7);
    return A32(p7);
}
MAC(PKCS7_free)    { return 0; }      /* the blocks are small and a check makes one; the decoder stays with its handle */

/* ---- X509 and X509_STORE: a certificate is a SecCertificate handle; a store a low block {magic, array handle} */
#define STORE_MAGIC 0x58353039u
MAC(d2i_X509) {    /* (X509 **px, const unsigned char **pp, long len) */
    uint32_t *pp = P(a[1]); int32_t len = (int32_t)a[2];
    if (!pp || len <= 0) return 0;
    CFDataRef d = CFDataCreate(NULL, P(*pp), len);
    SecCertificateRef c = SecCertificateCreateWithData(NULL, d); CFRelease(d);
    if (!c) { CTR("d2i_X509: not a certificate\n"); return 0; }
    *pp += (uint32_t)len;
    uint32_t h = H(c);
    if (a[0]) *(uint32_t *)P(a[0]) = h;
    return h;
}
MAC(X509_free)     { return 0; }
MAC(X509_STORE_new) { uint32_t *s = lo_alloc(8, 1); s[0] = STORE_MAGIC; s[1] = H([NSMutableArray new]); return A32(s); }
MAC(X509_STORE_add_cert) {
    uint32_t *s = P(a[0]); id c = O(a[1]);
    if (!a[0] || s[0] != STORE_MAGIC || !c) return 0;
    [(NSMutableArray *)O(s[1]) addObject:c]; return 1;
}
MAC(X509_STORE_free) { return 0; }
/* PKCS7_verify(p7, certs, store, indata, out, flags): the signature over the content, and a chain from the signer to
   a certificate in the store (only those: as OpenSSL, not the system's roots). The content goes to out. 1 or 0. */
MAC(PKCS7_verify) {
    uint32_t *p7 = P(a[0]), *s = P(a[2]);
    if (!a[0] || p7[7] != P7_MAGIC) { CTR("PKCS7_verify: not a PKCS7 of ours\n"); return 0; }
    CMSDecoderRef dec = (CMSDecoderRef)CF(p7[8]);
    NSArray *anchors = a[2] && s[0] == STORE_MAGIC ? O(s[1]) : @[];
    SecPolicyRef pol = SecPolicyCreateBasicX509();
    CMSSignerStatus st = kCMSSignerUnsigned; SecTrustRef trust = NULL; OSStatus vr = 0;
    OSStatus e = CMSDecoderCopySignerStatus(dec, 0, pol, false, &st, &trust, &vr);
    CFRelease(pol);
    int ok = 0;
    if (e || !trust) CTR("PKCS7_verify: no signer status (%d)\n", (int)e);
    else if (st != kCMSSignerValid && st != kCMSSignerNeedsDetachedContent) CTR("PKCS7_verify: the signature does not match (status %d)\n", (int)st);
    else {
        CFErrorRef err = NULL;
        SecTrustSetAnchorCertificates(trust, (__bridge CFArrayRef)anchors);
        SecTrustSetAnchorCertificatesOnly(trust, true);
        ok = anchors.count && SecTrustEvaluateWithError(trust, &err);
        if (!ok) CTR("PKCS7_verify: no chain to the program's %lu certificate(s): %s\n", (unsigned long)anchors.count,
                     err ? [[(__bridge NSError *)err localizedDescription] UTF8String] : "no anchors");
        if (err) CFRelease(err);
    }
    if (trust) CFRelease(trust);
    if (ok && a[4]) {
        uint32_t *os = P(((uint32_t *)P(((uint32_t *)P(p7[5]))[5]))[5]);
        [bio_data(a[4]) appendBytes:P(os[2]) length:os[0]];
    }
    CTR("PKCS7_verify: %s\n", ok ? "valid" : "invalid");
    return ok ? 1 : 0;
}

/* ---- ASN1_get_object(const unsigned char **pp, long *plength, int *ptag, int *pclass, long omax), as 0.9.8: the
   header at *pp is read and *pp moved past it. Returns 0x20 for a constructed object, | 1 for indefinite length,
   0x80 on an error (and on a length running past omax, with the header still read). */
MAC(ASN1_get_object) {
    uint32_t *pp = P(a[0]); const uint8_t *p = P(*pp); int32_t max = (int32_t)a[4];
    if (max <= 0) return 0x80;
    const uint8_t *start = p;
    int cls = *p & 0xc0, cons = *p & 0x20, tag = *p & 0x1f; p++; max--;
    if (tag == 0x1f) {
        tag = 0;
        while (max > 0 && (*p & 0x80)) { tag = (tag << 7) | (*p++ & 0x7f); max--; if (tag > 0xffffff) return 0x80; }
        if (max <= 0) return 0x80;
        tag = (tag << 7) | (*p++ & 0x7f); max--;
    }
    if (max <= 0) return 0x80;
    int inf = 0; uint32_t len = 0;
    if (*p == 0x80) { inf = 1; p++; max--; }
    else if (*p & 0x80) {
        int n = *p++ & 0x7f; max--;
        if (n > 4 || n > max) return 0x80;
        while (n--) { len = (len << 8) | *p++; max--; }
        if (len > 0x7fffffff) return 0x80;
    } else { len = *p++; max--; }
    if (inf && !cons) return 0x80;
    *(uint32_t *)P(a[1]) = len; *(uint32_t *)P(a[2]) = (uint32_t)tag; *(uint32_t *)P(a[3]) = (uint32_t)cls;
    *pp += (uint32_t)(p - start);
    int ret = cons | inf;
    if ((int32_t)len > max) ret |= 0x80;
    return (uint32_t)ret;
}

/* ---- SHA-1: EVP over CommonCrypto (EVP_MD_CTX {digest, engine, flags, md_data}: md_data holds a low CC_SHA1_CTX),
   and CommonCrypto itself, whose context has the same layout in both views */
MAC(EVP_sha1)          { static uint32_t *md; if (!md) md = lo_alloc(16, 1); return A32(md); }
MAC(EVP_MD_CTX_init)   { memset(P(a[0]), 0, 16); return 0; }
MAC(EVP_DigestInit_ex) { uint32_t *c = P(a[0]); CC_SHA1_CTX *s = lo_alloc(sizeof *s, 1); CC_SHA1_Init(s); c[0] = a[1]; c[3] = A32(s); return 1; }
MAC(EVP_DigestUpdate)  { uint32_t *c = P(a[0]); if (!c[3]) return 0; CC_SHA1_Update(P(c[3]), P(a[1]), a[2]); return 1; }
MAC(EVP_DigestFinal_ex) {
    uint32_t *c = P(a[0]); if (!c[3]) return 0;
    CC_SHA1_Final(P(a[1]), P(c[3])); lo_free(P(c[3])); c[3] = 0;
    if (a[2]) *(uint32_t *)P(a[2]) = CC_SHA1_DIGEST_LENGTH;
    return 1;
}
MAC(CC_SHA1_Init)   { return (uint32_t)CC_SHA1_Init(P(a[0])); }
MAC(CC_SHA1_Update) { return (uint32_t)CC_SHA1_Update(P(a[0]), P(a[1]), a[2]); }
MAC(CC_SHA1_Final)  { return (uint32_t)CC_SHA1_Final(P(a[0]), P(a[1])); }
MAC(CC_SHA1)        { return CC_SHA1(P(a[0]), a[1], P(a[2])) ? a[2] : 0; }

/* ---- IOKit: io_object_t and mach ports are 32-bit numbers in both views; dictionaries and properties are handles */
MAC(IOMasterPort)  { *(uint32_t *)P(a[1]) = kIOMainPortDefault; return 0; }
MAC(IOBSDNameMatching) { return H(IOBSDNameMatching(a[0], a[1], S(2))); }
MAC(IOServiceMatching) { return H(IOServiceMatching(S(0))); }
MAC(IOServiceGetMatchingServices) {    /* consumes one reference to the dictionary: the handle's object stays */
    CFTypeRef d = CF(a[1]); if (d) CFRetain(d);
    io_iterator_t it = 0; kern_return_t r = IOServiceGetMatchingServices(a[0], d, &it);
    *(uint32_t *)P(a[2]) = it; return (uint32_t)r;
}
MAC(IOIteratorNext) { return IOIteratorNext(a[0]); }
MAC(IOObjectRelease) { return (uint32_t)IOObjectRelease(a[0]); }
MAC(IORegistryEntryGetParentEntry) { io_registry_entry_t p = 0; kern_return_t r = IORegistryEntryGetParentEntry(a[0], S(1), &p); *(uint32_t *)P(a[2]) = p; return (uint32_t)r; }
MAC(IORegistryEntryCreateCFProperty) { return H(IORegistryEntryCreateCFProperty(a[0], CF(a[1]), NULL, a[3])); }

/* ---- the Security framework's certificate calls such a check makes to find Apple's root among the system's */
MAC(SecTrustCopyAnchorCertificates) {   /* (CFArrayRef *anchors) */
    CFArrayRef r = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    OSStatus e = SecTrustCopyAnchorCertificates(&r);
#pragma clang diagnostic pop
    *(uint32_t *)P(a[0]) = r ? H(r) : 0; return (uint32_t)e;
}
MAC(SecCertificateCopyCommonName) { CFStringRef n = NULL; OSStatus e = SecCertificateCopyCommonName((SecCertificateRef)CF(a[0]), &n); *(uint32_t *)P(a[1]) = n ? H(n) : 0; return (uint32_t)e; }
/* SecCertificateGetData(cert, CSSM_DATA *): CSSM_DATA is {CSSM_SIZE Length, uint8 *Data}, both 32-bit here; the
   program reads the bytes in place, so they are a low copy kept as long as the certificate */
MAC(SecCertificateGetData) {
    CFDataRef d = SecCertificateCopyData((SecCertificateRef)CF(a[0]));
    if (!d) return (uint32_t)errSecParam;
    static NSMutableDictionary *copies;   /* certificate handle -> low address of its bytes */
    if (!copies) copies = [NSMutableDictionary new];
    NSNumber *k = @(a[0]); uint32_t lo = [copies[k] unsignedIntValue], n = (uint32_t)CFDataGetLength(d);
    if (!lo) { uint8_t *b = lo_alloc(n + 1, 0); memcpy(b, CFDataGetBytePtr(d), n); lo = A32(b); copies[k] = @(lo); }
    CFRelease(d);
    uint32_t *cd = P(a[1]); cd[0] = n; cd[1] = lo; return 0;
}
