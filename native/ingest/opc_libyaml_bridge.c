#include "opc_libyaml_bridge.h"

#include <yaml.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define OPC_YAML_MAX_ALIASES 64u
#define OPC_YAML_MAX_DEPTH 64u
#define OPC_YAML_MAX_NODES 200001u

struct opc_yaml_node {
    int kind;
    unsigned char *tag;
    size_t tag_length;
    unsigned char *scalar;
    size_t scalar_length;
    int scalar_style;
    int plain_implicit;
    int quoted_implicit;
    struct opc_yaml_node **items;
    size_t item_count;
    size_t item_capacity;
    struct opc_yaml_pair *pairs;
    size_t pair_count;
    size_t pair_capacity;
};

struct opc_yaml_pair {
    struct opc_yaml_node *key;
    struct opc_yaml_node *value;
};

struct opc_yaml_anchor {
    unsigned char *name;
    size_t name_length;
    struct opc_yaml_node *node;
};

struct opc_yaml_document {
    struct opc_yaml_node **nodes;
    size_t node_count;
    size_t node_capacity;
    struct opc_yaml_anchor *anchors;
    size_t anchor_count;
    size_t anchor_capacity;
    struct opc_yaml_node *root;
    size_t alias_count;
};

static void set_error(int *status, size_t *line, size_t *column,
                      char *message, size_t capacity, int code,
                      size_t error_line, size_t error_column,
                      const char *description) {
    if (status != NULL) *status = code;
    if (line != NULL) *line = error_line;
    if (column != NULL) *column = error_column;
    if (message != NULL && capacity > 0) {
        size_t length = description == NULL ? 0 : strlen(description);
        if (length >= capacity) length = capacity - 1;
        if (length > 0) memcpy(message, description, length);
        message[length] = '\0';
    }
}

static void set_parser_error(yaml_parser_t *parser, int *status,
                             size_t *line, size_t *column,
                             char *message, size_t capacity) {
    size_t error_line = parser->problem_mark.line + 1;
    size_t error_column = parser->problem_mark.column + 1;
    set_error(status, line, column, message, capacity, OPC_YAML_SYNTAX_ERROR,
              error_line, error_column,
              parser->problem == NULL ? "Invalid YAML syntax" : parser->problem);
}

static unsigned char *copy_bytes(const unsigned char *bytes, size_t length) {
    unsigned char *copy;
    if (length == 0) return NULL;
    if (bytes == NULL) return NULL;
    copy = malloc(length);
    if (copy != NULL) memcpy(copy, bytes, length);
    return copy;
}

static int reserve_array(void **array, size_t *capacity, size_t needed,
                         size_t element_size) {
    size_t next_capacity;
    void *next;
    if (needed <= *capacity) return 1;
    next_capacity = *capacity == 0 ? 8 : *capacity;
    while (next_capacity < needed) {
        if (next_capacity > SIZE_MAX / 2) return 0;
        next_capacity *= 2;
    }
    if (element_size != 0 && next_capacity > SIZE_MAX / element_size) return 0;
    next = realloc(*array, next_capacity * element_size);
    if (next == NULL) return 0;
    *array = next;
    *capacity = next_capacity;
    return 1;
}

void opc_yaml_document_free(opc_yaml_document *document) {
    size_t index;
    if (document == NULL) return;
    for (index = 0; index < document->node_count; index++) {
        struct opc_yaml_node *node = document->nodes[index];
        if (node == NULL) continue;
        free(node->tag);
        free(node->scalar);
        free(node->items);
        free(node->pairs);
        free(node);
    }
    for (index = 0; index < document->anchor_count; index++)
        free(document->anchors[index].name);
    free(document->anchors);
    free(document->nodes);
    free(document);
}

static struct opc_yaml_node *new_node(opc_yaml_document *document, int kind,
                                      const yaml_char_t *tag, size_t tag_length,
                                      int *status) {
    struct opc_yaml_node *node;
    if (document->node_count >= OPC_YAML_MAX_NODES) {
        if (status != NULL) *status = OPC_YAML_NODE_LIMIT;
        return NULL;
    }
    node = calloc(1, sizeof(*node));
    if (node == NULL) {
        if (status != NULL) *status = OPC_YAML_NO_MEMORY;
        return NULL;
    }
    node->kind = kind;
    if (tag != NULL && tag_length > 0) {
        node->tag = copy_bytes(tag, tag_length);
        if (node->tag == NULL) {
            free(node);
            if (status != NULL) *status = OPC_YAML_NO_MEMORY;
            return NULL;
        }
        node->tag_length = tag_length;
    }
    if (!reserve_array((void **)&document->nodes, &document->node_capacity,
                       document->node_count + 1, sizeof(*document->nodes))) {
        free(node->tag);
        free(node);
        if (status != NULL) *status = OPC_YAML_NO_MEMORY;
        return NULL;
    }
    document->nodes[document->node_count++] = node;
    return node;
}

static int register_anchor(opc_yaml_document *document,
                           const yaml_char_t *anchor,
                           struct opc_yaml_node *node, int *status) {
    size_t length;
    unsigned char *name;
    if (anchor == NULL) return 1;
    length = strlen((const char *)anchor);
    name = copy_bytes(anchor, length);
    if (length > 0 && name == NULL) {
        if (status != NULL) *status = OPC_YAML_NO_MEMORY;
        return 0;
    }
    if (!reserve_array((void **)&document->anchors, &document->anchor_capacity,
                       document->anchor_count + 1, sizeof(*document->anchors))) {
        free(name);
        if (status != NULL) *status = OPC_YAML_NO_MEMORY;
        return 0;
    }
    document->anchors[document->anchor_count].name = name;
    document->anchors[document->anchor_count].name_length = length;
    document->anchors[document->anchor_count].node = node;
    document->anchor_count++;
    return 1;
}

static struct opc_yaml_node *find_anchor(const opc_yaml_document *document,
                                         const yaml_char_t *anchor) {
    size_t index;
    size_t length;
    if (anchor == NULL) return NULL;
    length = strlen((const char *)anchor);
    index = document->anchor_count;
    while (index > 0) {
        const struct opc_yaml_anchor *candidate = &document->anchors[--index];
        if (candidate->name_length == length &&
            (length == 0 || memcmp(candidate->name, anchor, length) == 0))
            return candidate->node;
    }
    return NULL;
}

static int append_item(struct opc_yaml_node *node,
                       struct opc_yaml_node *item, int *status) {
    if (!reserve_array((void **)&node->items, &node->item_capacity,
                       node->item_count + 1, sizeof(*node->items))) {
        if (status != NULL) *status = OPC_YAML_NO_MEMORY;
        return 0;
    }
    node->items[node->item_count++] = item;
    return 1;
}

static int append_pair(struct opc_yaml_node *node,
                       struct opc_yaml_node *key,
                       struct opc_yaml_node *value, int *status) {
    if (!reserve_array((void **)&node->pairs, &node->pair_capacity,
                       node->pair_count + 1, sizeof(*node->pairs))) {
        if (status != NULL) *status = OPC_YAML_NO_MEMORY;
        return 0;
    }
    node->pairs[node->pair_count].key = key;
    node->pairs[node->pair_count].value = value;
    node->pair_count++;
    return 1;
}

static int next_event(yaml_parser_t *parser, yaml_event_t *event,
                      int *status, size_t *line, size_t *column,
                      char *message, size_t capacity) {
    if (yaml_parser_parse(parser, event)) return 1;
    set_parser_error(parser, status, line, column, message, capacity);
    return 0;
}

static struct opc_yaml_node *parse_node_event(
    yaml_parser_t *parser, opc_yaml_document *document, yaml_event_t *event,
    size_t depth, int *status, size_t *line, size_t *column,
    char *message, size_t capacity) {
    struct opc_yaml_node *node = NULL;
    if (event->type == YAML_SCALAR_EVENT) {
        node = new_node(document, OPC_YAML_SCALAR, event->data.scalar.tag,
                        event->data.scalar.tag == NULL ? 0 :
                        strlen((const char *)event->data.scalar.tag), status);
        if (node != NULL) {
            node->scalar = copy_bytes(event->data.scalar.value,
                                      event->data.scalar.length);
            if (event->data.scalar.length > 0 && node->scalar == NULL) {
                if (status != NULL) *status = OPC_YAML_NO_MEMORY;
                node = NULL;
            } else {
                node->scalar_length = event->data.scalar.length;
                node->scalar_style = (int)event->data.scalar.style;
                node->plain_implicit = event->data.scalar.plain_implicit;
                node->quoted_implicit = event->data.scalar.quoted_implicit;
                if (!register_anchor(document, event->data.scalar.anchor,
                                     node, status)) node = NULL;
            }
        }
        yaml_event_delete(event);
        return node;
    }
    if (event->type == YAML_ALIAS_EVENT) {
        document->alias_count++;
        if (document->alias_count > OPC_YAML_MAX_ALIASES) {
            set_error(status, line, column, message, capacity,
                      OPC_YAML_ALIAS_LIMIT, event->start_mark.line + 1,
                      event->start_mark.column + 1,
                      "YAML alias limit exceeded");
            yaml_event_delete(event);
            return NULL;
        }
        node = find_anchor(document, event->data.alias.anchor);
        yaml_event_delete(event);
        if (node == NULL && status != NULL) *status = OPC_YAML_SYNTAX_ERROR;
        return node;
    }
    if (event->type == YAML_SEQUENCE_START_EVENT ||
        event->type == YAML_MAPPING_START_EVENT) {
        int is_sequence = event->type == YAML_SEQUENCE_START_EVENT;
        const yaml_char_t *tag = is_sequence ? event->data.sequence_start.tag :
                                                 event->data.mapping_start.tag;
        const yaml_char_t *anchor = is_sequence ? event->data.sequence_start.anchor :
                                                    event->data.mapping_start.anchor;
        if (depth >= OPC_YAML_MAX_DEPTH) {
            set_error(status, line, column, message, capacity,
                      OPC_YAML_DEPTH_LIMIT, event->start_mark.line + 1,
                      event->start_mark.column + 1,
                      "YAML collection depth limit exceeded");
            yaml_event_delete(event);
            return NULL;
        }
        node = new_node(document, is_sequence ? OPC_YAML_SEQUENCE : OPC_YAML_MAPPING,
                        tag, tag == NULL ? 0 : strlen((const char *)tag), status);
        if (node == NULL || !register_anchor(document, anchor, node, status)) {
            yaml_event_delete(event);
            return NULL;
        }
        yaml_event_delete(event);

        for (;;) {
            yaml_event_t child_event;
            struct opc_yaml_node *first;
            if (!next_event(parser, &child_event, status, line, column,
                            message, capacity)) return NULL;
            if ((is_sequence && child_event.type == YAML_SEQUENCE_END_EVENT) ||
                (!is_sequence && child_event.type == YAML_MAPPING_END_EVENT)) {
                yaml_event_delete(&child_event);
                break;
            }
            first = parse_node_event(parser, document, &child_event, depth + 1,
                                     status, line, column, message, capacity);
            if (first == NULL) return NULL;
            if (is_sequence) {
                if (!append_item(node, first, status)) return NULL;
            } else {
                struct opc_yaml_node *value;
                if (!next_event(parser, &child_event, status, line, column,
                                message, capacity)) return NULL;
                value = parse_node_event(parser, document, &child_event, depth + 1,
                                         status, line, column, message, capacity);
                if (value == NULL || !append_pair(node, first, value, status)) return NULL;
            }
        }
        return node;
    }
    if (status != NULL) *status = OPC_YAML_SYNTAX_ERROR;
    set_error(status, line, column, message, capacity, OPC_YAML_SYNTAX_ERROR,
              event->start_mark.line + 1, event->start_mark.column + 1,
              "A YAML document node was expected");
    yaml_event_delete(event);
    return NULL;
}

int opc_yaml_parse(const unsigned char *source, size_t source_length,
                   opc_yaml_document **output_document, int *output_status,
                   size_t *error_line, size_t *error_column,
                   char *error_message, size_t error_capacity) {
    yaml_parser_t parser;
    yaml_event_t event;
    opc_yaml_document *document = NULL;
    struct opc_yaml_node *root = NULL;
    int parser_ready = 0;
    int status = OPC_YAML_OK;
    int result = 0;
    if (output_document != NULL) *output_document = NULL;
    set_error(output_status, error_line, error_column, error_message,
              error_capacity, OPC_YAML_OK, 0, 0, "");
    if (output_document == NULL || (source_length > 0 && source == NULL)) {
        set_error(output_status, error_line, error_column, error_message,
                  error_capacity, OPC_YAML_SYNTAX_ERROR, 0, 0,
                  "Invalid YAML bridge input");
        return 0;
    }
    document = calloc(1, sizeof(*document));
    if (document == NULL) {
        set_error(output_status, error_line, error_column, error_message,
                  error_capacity, OPC_YAML_NO_MEMORY, 0, 0,
                  "YAML allocation failed");
        return 0;
    }
    if (!yaml_parser_initialize(&parser)) {
        status = OPC_YAML_NO_MEMORY;
        set_error(output_status, error_line, error_column, error_message,
                  error_capacity, status, 0, 0, "LibYAML parser initialization failed");
        goto cleanup;
    }
    parser_ready = 1;
    yaml_parser_set_input_string(&parser, source, source_length);
    if (!next_event(&parser, &event, &status, error_line, error_column,
                    error_message, error_capacity)) goto cleanup;
    if (event.type != YAML_STREAM_START_EVENT) {
        set_error(&status, error_line, error_column, error_message,
                  error_capacity, OPC_YAML_SYNTAX_ERROR,
                  event.start_mark.line + 1, event.start_mark.column + 1,
                  "YAML stream start was expected");
        yaml_event_delete(&event);
        goto cleanup;
    }
    yaml_event_delete(&event);
    if (!next_event(&parser, &event, &status, error_line, error_column,
                    error_message, error_capacity)) goto cleanup;
    if (event.type == YAML_STREAM_END_EVENT) {
        yaml_event_delete(&event);
        set_error(&status, error_line, error_column, error_message,
                  error_capacity, OPC_YAML_SYNTAX_ERROR, 1, 1,
                  "A YAML document was expected");
        goto cleanup;
    }
    if (event.type != YAML_DOCUMENT_START_EVENT) {
        set_error(&status, error_line, error_column, error_message,
                  error_capacity, OPC_YAML_SYNTAX_ERROR,
                  event.start_mark.line + 1, event.start_mark.column + 1,
                  "YAML document start was expected");
        yaml_event_delete(&event);
        goto cleanup;
    }
    yaml_event_delete(&event);
    if (!next_event(&parser, &event, &status, error_line, error_column,
                    error_message, error_capacity)) goto cleanup;
    if (event.type == YAML_DOCUMENT_END_EVENT) {
        yaml_event_delete(&event);
        set_error(&status, error_line, error_column, error_message,
                  error_capacity, OPC_YAML_SYNTAX_ERROR, 1, 1,
                  "A YAML document value was expected");
        goto cleanup;
    }
    root = parse_node_event(&parser, document, &event, 0, &status,
                            error_line, error_column, error_message,
                            error_capacity);
    if (root == NULL) {
        if (status == OPC_YAML_SYNTAX_ERROR && error_message != NULL &&
            error_message[0] == '\0')
            set_error(&status, error_line, error_column, error_message,
                      error_capacity, status, 0, 0, "Invalid YAML document value");
        goto cleanup;
    }
    document->root = root;
    if (!next_event(&parser, &event, &status, error_line, error_column,
                    error_message, error_capacity)) goto cleanup;
    if (event.type != YAML_DOCUMENT_END_EVENT) {
        set_error(&status, error_line, error_column, error_message,
                  error_capacity, OPC_YAML_SYNTAX_ERROR,
                  event.start_mark.line + 1, event.start_mark.column + 1,
                  "YAML document end was expected");
        yaml_event_delete(&event);
        goto cleanup;
    }
    yaml_event_delete(&event);
    if (!next_event(&parser, &event, &status, error_line, error_column,
                    error_message, error_capacity)) goto cleanup;
    if (event.type == YAML_DOCUMENT_START_EVENT) {
        set_error(&status, error_line, error_column, error_message,
                  error_capacity, OPC_YAML_EXTRA_DOCUMENT,
                  event.start_mark.line + 1, event.start_mark.column + 1,
                  "YAML input must contain one document");
        yaml_event_delete(&event);
        goto cleanup;
    }
    if (event.type != YAML_STREAM_END_EVENT) {
        set_error(&status, error_line, error_column, error_message,
                  error_capacity, OPC_YAML_SYNTAX_ERROR,
                  event.start_mark.line + 1, event.start_mark.column + 1,
                  "YAML stream end was expected");
        yaml_event_delete(&event);
        goto cleanup;
    }
    yaml_event_delete(&event);
    result = 1;
    status = OPC_YAML_OK;

cleanup:
    if (parser_ready) yaml_parser_delete(&parser);
    if (!result && error_message != NULL && error_capacity > 0 &&
        error_message[0] == '\0') {
        const char *description = "Invalid YAML input";
        switch (status) {
        case OPC_YAML_ALIAS_LIMIT: description = "YAML alias limit exceeded"; break;
        case OPC_YAML_DEPTH_LIMIT: description = "YAML collection depth limit exceeded"; break;
        case OPC_YAML_NODE_LIMIT: description = "YAML node limit exceeded"; break;
        case OPC_YAML_NO_MEMORY: description = "YAML allocation failed"; break;
        case OPC_YAML_EXTRA_DOCUMENT: description = "YAML input must contain one document"; break;
        default: break;
        }
        set_error(&status, error_line, error_column, error_message,
                  error_capacity, status, 0, 0, description);
    }
    if (output_status != NULL) *output_status = status;
    if (result) *output_document = document;
    else opc_yaml_document_free(document);
    return result;
}

opc_yaml_node *opc_yaml_document_root(const opc_yaml_document *document) {
    return document == NULL ? NULL : document->root;
}

size_t opc_yaml_document_alias_count(const opc_yaml_document *document) {
    return document == NULL ? 0 : document->alias_count;
}

int opc_yaml_node_kind(const opc_yaml_node *node) {
    return node == NULL ? OPC_YAML_NO_NODE : node->kind;
}

const unsigned char *opc_yaml_node_tag(const opc_yaml_node *node, size_t *length) {
    if (length != NULL) *length = node == NULL ? 0 : node->tag_length;
    return node == NULL ? NULL : node->tag;
}

const unsigned char *opc_yaml_scalar_value(const opc_yaml_node *node, size_t *length) {
    if (length != NULL) *length = node == NULL ? 0 : node->scalar_length;
    return node == NULL ? NULL : node->scalar;
}

int opc_yaml_scalar_style(const opc_yaml_node *node) {
    return node == NULL ? 0 : node->scalar_style;
}

int opc_yaml_scalar_plain_implicit(const opc_yaml_node *node) {
    return node == NULL ? 0 : node->plain_implicit;
}

int opc_yaml_scalar_quoted_implicit(const opc_yaml_node *node) {
    return node == NULL ? 0 : node->quoted_implicit;
}

size_t opc_yaml_sequence_count(const opc_yaml_node *node) {
    return node == NULL || node->kind != OPC_YAML_SEQUENCE ? 0 : node->item_count;
}

opc_yaml_node *opc_yaml_sequence_item(const opc_yaml_node *node, size_t index) {
    if (node == NULL || node->kind != OPC_YAML_SEQUENCE || index >= node->item_count)
        return NULL;
    return node->items[index];
}

size_t opc_yaml_mapping_count(const opc_yaml_node *node) {
    return node == NULL || node->kind != OPC_YAML_MAPPING ? 0 : node->pair_count;
}

opc_yaml_node *opc_yaml_mapping_key(const opc_yaml_node *node, size_t index) {
    if (node == NULL || node->kind != OPC_YAML_MAPPING || index >= node->pair_count)
        return NULL;
    return node->pairs[index].key;
}

opc_yaml_node *opc_yaml_mapping_value(const opc_yaml_node *node, size_t index) {
    if (node == NULL || node->kind != OPC_YAML_MAPPING || index >= node->pair_count)
        return NULL;
    return node->pairs[index].value;
}
