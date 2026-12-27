/*
 * Ours, not of libxml2: what its configure script would find out about the system (ADR-0017). What the library
 * can do is set in include/libxml/xmlversion.h.
 *
 * XML_SYSCONFDIR is needed by the catalogs only, HAVE_DECL_GLOB and HAVE_DECL_MMAP by xmllint only,
 * HAVE_FUNC_ATTRIBUTE_DESTRUCTOR by a shared library only: none of them is here.
 */
#define HAVE_STDINT_H 1

#if defined(_WIN32)
#define HAVE_DECL_GETENTROPY 0 /* BCryptGenRandom is used there */
#else
#define HAVE_DECL_GETENTROPY 1 /* macOS, glibc from 2.25, musl, WASI */
#endif

#if !defined(__wasi__)
#define XML_THREAD_LOCAL _Thread_local
#endif

/*
 * No file is ever opened or read. libxml2 has no setting for that: the calls it opens files with and the one that
 * takes over an open file, all in xmlIO.c, are answered here (WASI has no dup() anyway). The XML comes from memory in
 * chunks (ADR-0003), and the loader of external entities refuses as well: this is the second lock on the same door.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#if defined(_WIN32)
#include <io.h>
#include <wchar.h>
#else
#include <unistd.h>
#endif

static inline int xloptNoFile(void) {
    errno = EACCES;
    return -1;
}

static inline FILE *xloptNoStream(void) {
    errno = EACCES;
    return NULL;
}

#define open(...) xloptNoFile()
#define _wopen(...) xloptNoFile()
#define dup(...) xloptNoFile()
#define fopen(...) xloptNoStream()
#define _wfopen(...) xloptNoStream()
