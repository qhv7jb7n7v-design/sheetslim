// The headers of libxml2 in this folder, not those of the system or of an SDK (ADR-0017).
#ifndef LIBXML_STATIC
#define LIBXML_STATIC  // linked into the program: on Windows the functions are not imported from a DLL
#endif
#include "libxml/parser.h"
#include "libxml/parserInternals.h"  // for the tests: `xmlNewInputFromFile`, which the module of the macOS SDK exports too
#include "libxml/xmlerror.h"
