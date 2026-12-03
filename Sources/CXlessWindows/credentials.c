// Windows only (Package.swift): the user's own secrets, DPAPI and Credential Manager (secrets: { backend: windows }).
#ifdef _WIN32

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif

#include "CXlessWindows.h"

#include <windows.h>
#include <wincrypt.h>
#include <dpapi.h>
#include <wincred.h>
#include <string.h>
#include <wchar.h>

// Nothing here goes beyond a DWORD of length: a store's key, not a file.
static int too_long(size_t length) { return length > 0x7fffffffu; }

void xless_secret_free(void *bytes, size_t length) {
    if (!bytes) return;
    SecureZeroMemory(bytes, length);
    LocalFree(bytes);
}

// What DPAPI gave (LocalAlloc'd), handed on as it is.
static unsigned long give(DATA_BLOB *blob, void **out, size_t *out_length) {
    *out = blob->pbData;
    *out_length = blob->cbData;
    return 0;
}

unsigned long xless_dpapi_protect(const void *bytes, size_t length, const void *entropy, size_t entropy_length, const wchar_t *description,
                                  void **out, size_t *out_length) {
    *out = NULL;
    *out_length = 0;
    if (too_long(length) || too_long(entropy_length)) return ERROR_INVALID_PARAMETER;
    DATA_BLOB in = { (DWORD)length, (BYTE *)bytes };
    DATA_BLOB extra = { (DWORD)entropy_length, (BYTE *)entropy };
    DATA_BLOB sealed = { 0, NULL };
    if (!CryptProtectData(&in, description, entropy_length ? &extra : NULL, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN, &sealed)) {
        DWORD code = GetLastError();
        return code ? code : ERROR_GEN_FAILURE;
    }
    return give(&sealed, out, out_length);
}

unsigned long xless_dpapi_unprotect(const void *sealed, size_t length, const void *entropy, size_t entropy_length, void **out, size_t *out_length) {
    *out = NULL;
    *out_length = 0;
    if (too_long(length) || too_long(entropy_length)) return ERROR_INVALID_PARAMETER;
    DATA_BLOB in = { (DWORD)length, (BYTE *)sealed };
    DATA_BLOB extra = { (DWORD)entropy_length, (BYTE *)entropy };
    DATA_BLOB plain = { 0, NULL };
    if (!CryptUnprotectData(&in, NULL, entropy_length ? &extra : NULL, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN, &plain)) {
        DWORD code = GetLastError();
        return code ? code : ERROR_GEN_FAILURE;
    }
    return give(&plain, out, out_length);
}

unsigned long xless_credential_write(const wchar_t *target, const wchar_t *user, const wchar_t *comment, const void *bytes, size_t length) {
    if (length > CRED_MAX_CREDENTIAL_BLOB_SIZE) return ERROR_INVALID_PARAMETER;
    CREDENTIALW credential;
    memset(&credential, 0, sizeof credential);
    credential.Type = CRED_TYPE_GENERIC;
    credential.TargetName = (LPWSTR)target;
    credential.Comment = (LPWSTR)comment;
    credential.CredentialBlobSize = (DWORD)length;
    credential.CredentialBlob = (LPBYTE)bytes;
    credential.Persist = CRED_PERSIST_LOCAL_MACHINE;
    credential.UserName = (LPWSTR)user;
    if (!CredWriteW(&credential, 0)) {
        DWORD code = GetLastError();
        return code ? code : ERROR_GEN_FAILURE;
    }
    return 0;
}

unsigned long xless_credential_read(const wchar_t *target, wchar_t *user, size_t user_length, void **out, size_t *out_length) {
    *out = NULL;
    *out_length = 0;
    if (user_length) user[0] = 0;
    PCREDENTIALW credential = NULL;
    if (!CredReadW(target, CRED_TYPE_GENERIC, 0, &credential)) {
        DWORD code = GetLastError();
        return code ? code : ERROR_GEN_FAILURE;
    }
    unsigned long code = 0;
    size_t name = credential->UserName ? wcslen(credential->UserName) : 0;
    if (name >= user_length) {
        code = ERROR_INSUFFICIENT_BUFFER;
    } else {
        if (name) memcpy(user, credential->UserName, name * sizeof *user);
        user[name] = 0;
        DWORD size = credential->CredentialBlobSize;
        // Its own copy, so that what Credential Manager handed over is zeroed and freed here.
        void *copy = LocalAlloc(LMEM_FIXED, size ? size : 1);
        if (!copy) {
            code = ERROR_NOT_ENOUGH_MEMORY;
        } else {
            if (size) memcpy(copy, credential->CredentialBlob, size);
            *out = copy;
            *out_length = size;
        }
    }
    if (credential->CredentialBlob && credential->CredentialBlobSize) SecureZeroMemory(credential->CredentialBlob, credential->CredentialBlobSize);
    CredFree(credential);
    return code;
}

unsigned long xless_credential_delete(const wchar_t *target) {
    if (!CredDeleteW(target, CRED_TYPE_GENERIC, 0)) {
        DWORD code = GetLastError();
        return code ? code : ERROR_GEN_FAILURE;
    }
    return 0;
}

#endif
