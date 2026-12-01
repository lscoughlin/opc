#include "opc_utf8proc_bridge.h"

#include <utf8proc.h>

int32_t opc_utf8proc_combining_class(int32_t codepoint) {
    const utf8proc_property_t *property = utf8proc_get_property(codepoint);
    return property == NULL ? 0 : property->combining_class;
}
