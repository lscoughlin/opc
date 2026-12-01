#include <cmark.h>
#include <stdio.h>
#include <string.h>

static int parse_heading(const char *text, int expect_heading) {
    cmark_parser *parser = cmark_parser_new(CMARK_OPT_DEFAULT);
    cmark_node *document = NULL;
    int result = 1;
    if (parser == NULL) return 1;
    cmark_parser_feed(parser, text, strlen(text));
    document = cmark_parser_finish(parser);
    if (document == NULL) goto done;
    cmark_node *node = cmark_node_first_child(document);
    if (expect_heading) {
        if (node != NULL && cmark_node_get_type(node) == CMARK_NODE_PARAGRAPH) {
            node = cmark_node_next(node);
            result = node != NULL && cmark_node_get_type(node) == CMARK_NODE_HEADING &&
                     cmark_node_get_start_line(node) == 2 ? 0 : 1;
        }
    } else {
        result = node == NULL || cmark_node_get_type(node) != CMARK_NODE_HEADING ? 0 : 1;
    }
done:
    if (document != NULL) cmark_node_free(document);
    cmark_parser_free(parser);
    return result;
}

int main(void) {
    if (parse_heading("preamble\n## title\n", 1) != 0 ||
        parse_heading("plain text\n", 0) != 0) {
        fputs("cmark source-position probe failed\n", stderr);
        return 1;
    }
    puts("cmark heading source position and cleanup passed");
    return 0;
}
