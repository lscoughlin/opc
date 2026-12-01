#define _POSIX_C_SOURCE 200809L
#include <utf8proc.h>

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    utf8proc_uint8_t *bytes;
    size_t length;
} byte_string;

static void free_byte_string(byte_string *value) {
    free(value->bytes);
    value->bytes = NULL;
    value->length = 0;
}

static int encode_sequence(const char *field, byte_string *result) {
    size_t capacity = strlen(field) * 4 + 1;
    result->bytes = malloc(capacity);
    result->length = 0;
    if (result->bytes == NULL) return 0;

    const char *cursor = field;
    while (*cursor != '\0') {
        while (*cursor == ' ' || *cursor == '\t') cursor++;
        if (*cursor == '\0') break;
        errno = 0;
        char *end = NULL;
        unsigned long codepoint = strtoul(cursor, &end, 16);
        if (errno != 0 || end == cursor || codepoint > 0x10FFFFUL ||
            (*end != '\0' && *end != ' ' && *end != '\t')) {
            free_byte_string(result);
            return 0;
        }
        utf8proc_ssize_t written = utf8proc_encode_char(
            (utf8proc_int32_t)codepoint, result->bytes + result->length);
        if (written <= 0) {
            free_byte_string(result);
            return 0;
        }
        result->length += (size_t)written;
        cursor = end;
    }
    return 1;
}

static int same_bytes(const utf8proc_uint8_t *left, size_t left_length,
                      const byte_string *right) {
    return left_length == right->length &&
           (left_length == 0 || memcmp(left, right->bytes, left_length) == 0);
}

static int nfc_equals(const byte_string *source, const byte_string *expected) {
    utf8proc_uint8_t *normalized = NULL;
    utf8proc_ssize_t length = utf8proc_map(
        source->bytes, (utf8proc_ssize_t)source->length, &normalized,
        UTF8PROC_COMPOSE | UTF8PROC_STABLE);
    int matches = length >= 0 &&
        same_bytes(normalized, (size_t)(length < 0 ? 0 : length), expected);
    utf8proc_free(normalized);
    return matches;
}

static int check_normalization_file(const char *path, size_t *row_count) {
    FILE *input = fopen(path, "rb");
    char *line = NULL;
    size_t capacity = 0;
    ssize_t line_length;
    size_t line_number = 0;
    int ok = input != NULL;
    *row_count = 0;
    if (!ok) {
        fprintf(stderr, "cannot open normalization data: %s\n", path);
        return 0;
    }

    while ((line_length = getline(&line, &capacity, input)) >= 0) {
        line_number++;
        char *comment = strchr(line, '#');
        if (comment != NULL) *comment = '\0';
        char *cursor = line;
        while (*cursor == ' ' || *cursor == '\t' || *cursor == '\r' || *cursor == '\n') cursor++;
        if (*cursor == '\0' || *cursor == '@') continue;

        char *fields[5] = {0};
        size_t field_count = 0;
        fields[field_count++] = cursor;
        for (; *cursor != '\0'; cursor++) {
            if (*cursor == ';') {
                *cursor = '\0';
                if (field_count < 5) fields[field_count++] = cursor + 1;
            }
        }
        if (field_count != 5) {
            fprintf(stderr, "invalid normalization row at line %zu\n", line_number);
            ok = 0;
            break;
        }

        byte_string values[5] = {{0}};
        for (size_t i = 0; i < 5; i++) {
            if (!encode_sequence(fields[i], &values[i])) {
                fprintf(stderr, "invalid code point sequence at line %zu\n", line_number);
                ok = 0;
                break;
            }
        }
        if (ok && (!nfc_equals(&values[0], &values[1]) ||
                   !nfc_equals(&values[1], &values[1]) ||
                   !nfc_equals(&values[2], &values[1]) ||
                   !nfc_equals(&values[3], &values[3]) ||
                   !nfc_equals(&values[4], &values[3]))) {
            fprintf(stderr, "NFC conformance failure at line %zu\n", line_number);
            ok = 0;
        }
        for (size_t i = 0; i < 5; i++) free_byte_string(&values[i]);
        if (!ok) break;
        (*row_count)++;
    }

    free(line);
    fclose(input);
    return ok && *row_count > 0;
}

static int check_length_aware_cases(void) {
    static const utf8proc_uint8_t decomposed[] = {0x65, 0xCC, 0x81};
    static const utf8proc_uint8_t composed[] = {0xC3, 0xA9};
    static const utf8proc_uint8_t embedded_nul[] = {0x65, 0x00, 0xCC, 0x81};
    static const utf8proc_uint8_t invalid_utf8[] = {0xC0, 0xAF};
    utf8proc_uint8_t *output = NULL;
    utf8proc_ssize_t length = utf8proc_map(
        decomposed, sizeof(decomposed), &output, UTF8PROC_COMPOSE | UTF8PROC_STABLE);
    int ok = length == (utf8proc_ssize_t)sizeof(composed) &&
             memcmp(output, composed, sizeof(composed)) == 0;
    utf8proc_free(output);
    output = NULL;

    length = utf8proc_map(embedded_nul, sizeof(embedded_nul), &output,
                          UTF8PROC_COMPOSE | UTF8PROC_STABLE);
    ok = ok && length == (utf8proc_ssize_t)sizeof(embedded_nul) &&
         memcmp(output, embedded_nul, sizeof(embedded_nul)) == 0;
    utf8proc_free(output);
    output = NULL;

    length = utf8proc_map(invalid_utf8, sizeof(invalid_utf8), &output,
                          UTF8PROC_COMPOSE | UTF8PROC_STABLE);
    ok = ok && length < 0;
    utf8proc_free(output);
    if (!ok) fputs("length-aware NFC edge probe failed\n", stderr);
    return ok;
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s NormalizationTest.txt\n", argv[0]);
        return 2;
    }
    if (strcmp(utf8proc_version(), "2.12.0") != 0 ||
        strcmp(utf8proc_unicode_version(), "18.0.0") != 0) {
        fprintf(stderr, "unexpected utf8proc or Unicode version: %s / %s\n",
                utf8proc_version(), utf8proc_unicode_version());
        return 1;
    }
    if (!check_length_aware_cases()) return 1;
    size_t rows = 0;
    if (!check_normalization_file(argv[1], &rows)) return 1;
    printf("utf8proc %s Unicode %s passed %zu Unicode 18 NFC rows and length-aware cases\n",
           utf8proc_version(), utf8proc_unicode_version(), rows);
    return 0;
}
