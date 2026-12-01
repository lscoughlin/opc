#include <utf8proc.h>

#include <stdio.h>
#include <string.h>

int main(void) {
    if (strcmp(utf8proc_version(), "2.12.0") != 0 ||
        strcmp(utf8proc_unicode_version(), "18.0.0") != 0 ||
        utf8proc_tolower('A') != 'a' ||
        utf8proc_category('A') != UTF8PROC_CATEGORY_LU ||
        utf8proc_category(0x03B1) != UTF8PROC_CATEGORY_LL ||
        utf8proc_category(0x4E2D) != UTF8PROC_CATEGORY_LO ||
        utf8proc_category(0x0301) != UTF8PROC_CATEGORY_MN ||
        utf8proc_category('7') != UTF8PROC_CATEGORY_ND ||
        utf8proc_category('.') != UTF8PROC_CATEGORY_PO) {
        fputs("Unicode property probe failed\n", stderr);
        return 1;
    }
    printf("utf8proc %s Unicode %s category and lowercase probes passed\n",
           utf8proc_version(), utf8proc_unicode_version());
    return 0;
}
