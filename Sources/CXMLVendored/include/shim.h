// The headers of libxml2 in this folder, not those of the system or of an SDK (ADR-0017).
#ifndef LIBXML_STATIC
#define LIBXML_STATIC  // linked into the program: on Windows the functions are not imported from a DLL
#endif
#include "libxml/parser.h"
#include "libxml/parserInternals.h"  // for the tests: `xmlNewInputFromFile`, which the module of the macOS SDK exports too
#include "libxml/xmlerror.h"

/// Takes an error back that the reader does not count: a namespace URI that is not a valid URI leaves the document
/// well formed. Newer versions of libxml2 stop looking after any error: what follows the root is then no error (seen
/// in 2.15.4), and after 100 errors (2.11.0) a prefix without a declaration is none.
static inline void xloptTakeBackError(xmlParserCtxtPtr context) {
#if LIBXML_VERSION >= 21100
    context->errNo = XML_ERR_OK;
    if (context->nbErrors > 0) context->nbErrors -= 1;
#endif
}
