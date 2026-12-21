#include "BxTLS/BxTLS.h"

#include <openssl/err.h>

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <openssl/x509.h>
#include <openssl/x509_vfy.h>
#include <stdint.h>

static bool
appendSecCertificate(CFMutableArrayRef array, X509* cert) {
    unsigned char* der = NULL;
    int length = i2d_X509(cert, &der);
    if (length <= 0 || !der) {
        return false;
    }
    CFDataRef data = CFDataCreate(kCFAllocatorDefault, der, length);
    OPENSSL_free(der);
    if (!data) {
        return false;
    }
    SecCertificateRef secCert = SecCertificateCreateWithData(kCFAllocatorDefault, data);
    CFRelease(data);
    if (!secCert) {
        return false;
    }
    CFArrayAppendValue(array, secCert);
    CFRelease(secCert);
    return true;
}

static int
appleVerifyCert(X509_STORE_CTX* storeCtx, void* arg) {
    bool hasCustomCA = arg != NULL;
    if (hasCustomCA) {
        if (X509_verify_cert(storeCtx) == 1) {
            return 1;
        }
        ERR_clear_error();
    }

    X509* leaf = X509_STORE_CTX_get0_cert(storeCtx);
    if (!leaf) {
        X509_STORE_CTX_set_error(storeCtx, X509_V_ERR_UNSPECIFIED);
        return 0;
    }

    CFMutableArrayRef certs = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    if (!certs) {
        X509_STORE_CTX_set_error(storeCtx, X509_V_ERR_OUT_OF_MEM);
        return 0;
    }

    if (!appendSecCertificate(certs, leaf)) {
        CFRelease(certs);
        X509_STORE_CTX_set_error(storeCtx, X509_V_ERR_UNABLE_TO_DECODE_ISSUER_PUBLIC_KEY);
        return 0;
    }

    STACK_OF(X509)* untrusted = X509_STORE_CTX_get0_untrusted(storeCtx);
    if (untrusted) {
        int count = sk_X509_num(untrusted);
        for (int index = 0; index < count; ++index) {
            X509* cert = sk_X509_value(untrusted, index);
            if (!cert || cert == leaf) {
                continue;
            }
            if (index == 0 && X509_cmp(cert, leaf) == 0) {
                continue;
            }
            appendSecCertificate(certs, cert);
        }
    }

    SSL* ssl = static_cast<SSL*>(
        X509_STORE_CTX_get_ex_data(storeCtx, SSL_get_ex_data_X509_STORE_CTX_idx()));
    const char* hostname = NULL;
    char* ownedIp = NULL;
    X509_VERIFY_PARAM* param = X509_STORE_CTX_get0_param(storeCtx);
    if (param) {
        hostname = X509_VERIFY_PARAM_get0_host(param, 0);
        if (!hostname || !hostname[0]) {
            ownedIp = X509_VERIFY_PARAM_get1_ip_asc(param);
            if (ownedIp && ownedIp[0]) {
                hostname = ownedIp;
            }
        }
    }
    if ((!hostname || !hostname[0]) && ssl) {
        hostname = SSL_get_servername(ssl, TLSEXT_NAMETYPE_host_name);
    }

    CFStringRef host = NULL;
    if (hostname && hostname[0]) {
        host = CFStringCreateWithCString(kCFAllocatorDefault, hostname, kCFStringEncodingUTF8);
        if (!host) {
            if (ownedIp) {
                OPENSSL_free(ownedIp);
            }
            CFRelease(certs);
            X509_STORE_CTX_set_error(storeCtx, X509_V_ERR_UNSPECIFIED);
            return 0;
        }
    }
    if (ownedIp) {
        OPENSSL_free(ownedIp);
    }

    bool verifyServer = !ssl || !SSL_is_server(ssl);
    SecPolicyRef policy = SecPolicyCreateSSL(verifyServer, host);
    if (host) {
        CFRelease(host);
    }
    if (!policy) {
        CFRelease(certs);
        X509_STORE_CTX_set_error(storeCtx, X509_V_ERR_UNSPECIFIED);
        return 0;
    }

    SecTrustRef trust = NULL;
    OSStatus status = SecTrustCreateWithCertificates(certs, policy, &trust);
    CFRelease(policy);
    CFRelease(certs);
    if (status != errSecSuccess || !trust) {
        if (trust) {
            CFRelease(trust);
        }
        X509_STORE_CTX_set_error(storeCtx, X509_V_ERR_UNSPECIFIED);
        return 0;
    }

    CFErrorRef error = NULL;
    bool trusted = SecTrustEvaluateWithError(trust, &error);
    if (error) {
        CFRelease(error);
    }
    CFRelease(trust);

    if (trusted) {
        X509_STORE_CTX_set_error(storeCtx, X509_V_OK);
        return 1;
    }
    if (X509_STORE_CTX_get_error(storeCtx) == X509_V_OK) {
        X509_STORE_CTX_set_error(storeCtx, X509_V_ERR_CERT_UNTRUSTED);
    }
    return 0;
}
#endif

extern "C" SSL_CTX*
brixInitSSL(const char* clientCert, const char* clientKey, const char* caCert) {
    SSL_load_error_strings();
    SSL_library_init();
    OpenSSL_add_all_algorithms();

    SSL_CTX* ctx = SSL_CTX_new(SSLv23_method());
    if (!ctx) {
        return NULL;
    }

    SSL_CTX_set_options(ctx, SSL_OP_SINGLE_DH_USE);

    SSL_CTX_set_mode(ctx, SSL_MODE_RELEASE_BUFFERS);
    SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);

    bool hasClientCert = clientCert && clientCert[0];
    bool hasClientKey = clientKey && clientKey[0];
    if (hasClientCert || hasClientKey) {
        if (!hasClientCert || !hasClientKey) {
            SSL_CTX_free(ctx);
            return NULL;
        }

        if (SSL_CTX_use_certificate_file(ctx, clientCert, SSL_FILETYPE_PEM) <= 0) {
            ERR_print_errors_fp(stderr);
            SSL_CTX_free(ctx);
            return NULL;
        }

        if (SSL_CTX_use_PrivateKey_file(ctx, clientKey, SSL_FILETYPE_PEM) <= 0) {
            ERR_print_errors_fp(stderr);
            SSL_CTX_free(ctx);
            return NULL;
        }
    }

#ifdef __APPLE__
    bool hasCustomCA = false;
    if (caCert && caCert[0]) {
        if (!SSL_CTX_load_verify_locations(ctx, caCert, NULL)) {
            ERR_print_errors_fp(stderr);
            SSL_CTX_free(ctx);
            return NULL;
        }
        hasCustomCA = true;
    }
    SSL_CTX_set_cert_verify_callback(
        ctx, appleVerifyCert, reinterpret_cast<void*>(static_cast<uintptr_t>(hasCustomCA ? 1 : 0)));
#else
    int loadedDefaultCA = SSL_CTX_set_default_verify_paths(ctx);
    int loadedCustomCA = 0;
    if (caCert && caCert[0]) {
        loadedCustomCA = SSL_CTX_load_verify_locations(ctx, caCert, NULL);
        if (!loadedCustomCA) {
            ERR_print_errors_fp(stderr);
            SSL_CTX_free(ctx);
            return NULL;
        }
        if (!loadedDefaultCA) {
            ERR_clear_error();
        }
    }
    if (!loadedDefaultCA && !loadedCustomCA) {
        ERR_print_errors_fp(stderr);
        SSL_CTX_free(ctx);
        return NULL;
    }
#endif

    return ctx;
}

extern "C" int
xSSL_is_init_finished(SSL* ssl) {
    return SSL_is_init_finished(ssl);
}

extern "C" int
xSSL_set_tlsext_host_name(SSL* s, const char* name) {
    return SSL_set_tlsext_host_name(s, name);
}

extern "C" int
xSSL_set1_host(SSL* s, const char* name) {
    return SSL_set1_host(s, name);
}
