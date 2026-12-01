#ifndef OPC_LIBYAML_BRIDGE_H
#define OPC_LIBYAML_BRIDGE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct opc_yaml_document opc_yaml_document;
typedef struct opc_yaml_node opc_yaml_node;

enum opc_yaml_node_kind {
    OPC_YAML_NO_NODE = 0,
    OPC_YAML_SCALAR = 1,
    OPC_YAML_SEQUENCE = 2,
    OPC_YAML_MAPPING = 3
};

enum opc_yaml_status {
    OPC_YAML_OK = 0,
    OPC_YAML_SYNTAX_ERROR = 1,
    OPC_YAML_EXTRA_DOCUMENT = 2,
    OPC_YAML_ALIAS_LIMIT = 3,
    OPC_YAML_DEPTH_LIMIT = 4,
    OPC_YAML_NODE_LIMIT = 5,
    OPC_YAML_NO_MEMORY = 6
};

int opc_yaml_parse(const unsigned char *source, size_t source_length,
                   opc_yaml_document **document, int *status,
                   size_t *error_line, size_t *error_column,
                   char *error_message, size_t error_capacity);
void opc_yaml_document_free(opc_yaml_document *document);
opc_yaml_node *opc_yaml_document_root(const opc_yaml_document *document);
size_t opc_yaml_document_alias_count(const opc_yaml_document *document);

int opc_yaml_node_kind(const opc_yaml_node *node);
const unsigned char *opc_yaml_node_tag(const opc_yaml_node *node, size_t *length);
const unsigned char *opc_yaml_scalar_value(const opc_yaml_node *node, size_t *length);
int opc_yaml_scalar_style(const opc_yaml_node *node);
int opc_yaml_scalar_plain_implicit(const opc_yaml_node *node);
int opc_yaml_scalar_quoted_implicit(const opc_yaml_node *node);
size_t opc_yaml_sequence_count(const opc_yaml_node *node);
opc_yaml_node *opc_yaml_sequence_item(const opc_yaml_node *node, size_t index);
size_t opc_yaml_mapping_count(const opc_yaml_node *node);
opc_yaml_node *opc_yaml_mapping_key(const opc_yaml_node *node, size_t index);
opc_yaml_node *opc_yaml_mapping_value(const opc_yaml_node *node, size_t index);

#ifdef __cplusplus
}
#endif

#endif
