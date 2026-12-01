#ifndef OPC_ONNX_BRIDGE_H
#define OPC_ONNX_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct opc_onnx_session opc_onnx_session;

int opc_onnx_create(const char *runtime_path, const char *model_path,
                    opc_onnx_session **result, char *error, size_t error_capacity);
int opc_onnx_run(opc_onnx_session *session, const int64_t *input_ids,
                 const int64_t *attention_mask, const int64_t *token_type_ids,
                 size_t batch_size, size_t sequence_length, float *output,
                 char *error, size_t error_capacity);
int opc_onnx_cancel(opc_onnx_session *session, char *error,
                    size_t error_capacity);
void opc_onnx_destroy(opc_onnx_session *session);

#ifdef __cplusplus
}
#endif
#endif
