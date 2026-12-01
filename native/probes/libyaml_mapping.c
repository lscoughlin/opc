#include <yaml.h>
#include <stdio.h>
#include <string.h>

static int parse_mapping(const char *input, int expect_mapping) {
    yaml_parser_t parser;
    yaml_document_t document;
    int parser_ready = 0;
    int document_ready = 0;
    int result = 1;
    if (!yaml_parser_initialize(&parser)) return 1;
    parser_ready = 1;
    yaml_parser_set_input_string(&parser, (const unsigned char *)input, strlen(input));
    if (!yaml_parser_load(&parser, &document)) { result = expect_mapping ? 1 : 0; goto done; }
    document_ready = 1;
    yaml_node_t *root = yaml_document_get_root_node(&document);
    if (expect_mapping) result = root != NULL && root->type == YAML_MAPPING_NODE ? 0 : 1;
    else result = root == NULL ? 0 : 1;
done:
    if (document_ready) yaml_document_delete(&document);
    if (parser_ready) yaml_parser_delete(&parser);
    return result;
}

int main(void) {
    if (parse_mapping("name: opc\ncount: 1\n", 1) != 0) {
        fputs("LibYAML mapping probe failed\n", stderr);
        return 1;
    }
    if (parse_mapping("[\n  a,\n", 0) != 0) {
        fputs("LibYAML error-path cleanup probe failed\n", stderr);
        return 1;
    }
    puts("LibYAML mapping and error cleanup passed");
    return 0;
}
