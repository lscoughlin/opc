#include <usearch.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int fail(const char *operation, usearch_error_t error) {
    fprintf(stderr, "%s failed: %s\n", operation, error == NULL ? "unknown error" : error);
    return 1;
}

static int search_expected(usearch_index_t index, const float *query) {
    usearch_key_t keys[2] = {0};
    usearch_distance_t distances[2] = {0};
    usearch_error_t error = NULL;
    size_t found = usearch_search(index, query, usearch_scalar_f32_k, 2, keys, distances, &error);
    if (error != NULL) return fail("usearch_search", error);
    if (found != 1 || keys[0] != 42 || fabsf(distances[0]) > 0.0001f) {
        fprintf(stderr, "Unexpected search result: count=%zu key=%llu distance=%f\n",
                found, (unsigned long long)keys[0], (double)distances[0]);
        return 1;
    }
    return 0;
}

int main(void) {
    int result = 1;
    usearch_index_t index = NULL;
    usearch_error_t error = NULL;
    usearch_init_options_t options = {0};
    const float vector[] = {1.0f, 0.0f, 0.0f};
    char path[] = "/tmp/opc-usearch-probe-XXXXXX";
    int descriptor = mkstemp(path);

    if (descriptor < 0) {
        perror("mkstemp");
        goto done;
    }
    close(descriptor);
    if (unlink(path) != 0) {
        perror("unlink");
        goto done;
    }
    if (strcmp(usearch_version(), "2.21.0") != 0) {
        fprintf(stderr, "Unexpected USearch version: %s\n", usearch_version());
        goto done;
    }

    options.metric_kind = usearch_metric_cos_k;
    options.quantization = usearch_scalar_f32_k;
    options.dimensions = 3;
    options.connectivity = 8;
    options.expansion_add = 32;
    options.expansion_search = 32;
    index = usearch_init(&options, &error);
    if (error != NULL) { fail("usearch_init", error); goto done; }
    if (index == NULL) { fputs("usearch_init returned null\n", stderr); goto done; }

    error = NULL;
    usearch_load(index, "/tmp/opc-usearch-probe-model-missing.idx", &error);
    if (error == NULL) { fputs("usearch_load accepted an absent file\n", stderr); goto done; }
    printf("usearch_load failure path: %s\n", error);
    error = NULL;

    usearch_reserve(index, 2, &error);
    if (error != NULL) { fail("usearch_reserve", error); goto done; }
    usearch_add(index, 42, vector, usearch_scalar_f32_k, &error);
    if (error != NULL) { fail("usearch_add", error); goto done; }
    if (!usearch_contains(index, 42, &error) || error != NULL) {
        fail("usearch_contains", error);
        goto done;
    }
    if (search_expected(index, vector) != 0) goto done;

    error = NULL;
    usearch_save(index, path, &error);
    if (error != NULL) { fail("usearch_save", error); goto done; }
    error = NULL;
    usearch_free(index, &error);
    index = NULL;
    if (error != NULL) { fail("usearch_free", error); goto done; }

    index = usearch_init(&options, &error);
    if (error != NULL) { fail("usearch_init for load", error); goto done; }
    if (index == NULL) { fputs("usearch_init for load returned null\n", stderr); goto done; }
    usearch_load(index, path, &error);
    if (error != NULL) { fail("usearch_load", error); goto done; }
    if (search_expected(index, vector) != 0) goto done;

    result = 0;
    puts("USearch 2.21.0 C API save/load/query and handle cleanup passed");
done:
    if (error != NULL) fprintf(stderr, "Native error: %s\n", error);
    if (index != NULL) {
        usearch_error_t free_error = NULL;
        usearch_free(index, &free_error);
        if (free_error != NULL) { fail("usearch_free during cleanup", free_error); result = 1; }
    }
    unlink(path);
    return result;
}
