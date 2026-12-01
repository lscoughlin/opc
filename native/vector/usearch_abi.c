#include <stddef.h>
#include <stdio.h>
#include <usearch.h>

_Static_assert(sizeof(usearch_init_options_t) == 64,
               "USearch options size differs from the reviewed Pascal record");
_Static_assert(offsetof(usearch_init_options_t, metric_kind) == 0,
               "USearch metric_kind offset changed");
_Static_assert(offsetof(usearch_init_options_t, metric) == 8,
               "USearch metric callback offset changed");
_Static_assert(offsetof(usearch_init_options_t, quantization) == 16,
               "USearch scalar offset changed");
_Static_assert(offsetof(usearch_init_options_t, dimensions) == 24,
               "USearch dimensions offset changed");
_Static_assert(offsetof(usearch_init_options_t, connectivity) == 32,
               "USearch connectivity offset changed");
_Static_assert(offsetof(usearch_init_options_t, expansion_add) == 40,
               "USearch expansion_add offset changed");
_Static_assert(offsetof(usearch_init_options_t, expansion_search) == 48,
               "USearch expansion_search offset changed");
_Static_assert(offsetof(usearch_init_options_t, multi) == 56,
               "USearch multi offset changed");

int main(void) {
    printf("USearch options ABI: size=%zu dimensions=%zu connectivity=%zu "
           "expansion_add=%zu expansion_search=%zu multi=%zu\n",
           sizeof(usearch_init_options_t),
           offsetof(usearch_init_options_t, dimensions),
           offsetof(usearch_init_options_t, connectivity),
           offsetof(usearch_init_options_t, expansion_add),
           offsetof(usearch_init_options_t, expansion_search),
           offsetof(usearch_init_options_t, multi));
    return 0;
}
