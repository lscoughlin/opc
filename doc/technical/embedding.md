---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: local_embedding
scope: MiniLM assets, tokenization, and inference
notes:
  - model assets are local and digest checked
  - inference uses the CPU provider from ONNX Runtime 1.24.4
---

# Local embeddings

The embedding profile uses the quantized
`Xenova/all-MiniLM-L6-v2` model. Its model identifier contains the verified
source revision, and its tokenizer identifier contains the measured vocabulary
digest. The model and vocabulary checksums and their preparation details are in
`build/dependencies/model-assets.json` and `deps.lock`. Model preparation reads
only a supplied local directory or the recorded local cache. It has no network
download path.

The profile has 384 output dimensions and a maximum sequence length of 512
tokens. Document input uses `{heading}`, a line feed, and `{body}`. Query input
uses `{query}`. The tokenizer uses WordPiece with the checked vocabulary,
Unicode 18.0.0 NFC text, full default lowercase, accent removal, punctuation
splitting, and CJK splitting. Token spans refer to zero-based, half-open byte
offsets in normalized source text. Inference adds `[CLS]` and `[SEP]`, pads
inputs with `[PAD]`, and uses an attention mask.

The ONNX output is an attention-masked mean over the active token positions,
including the two special tokens. The resulting vector has L2 normalization.
The bridge checks the runtime version, model input names and tensor types,
output name and dimensions, finite output values, and final vector magnitude.
It uses one intra-operation thread and one inter-operation thread.

The quantized model has input-dependent results when unrelated rows share one
native batch. The profile therefore uses `single_sample` inference: each item
in an API batch is processed in its own native call. This keeps an item’s
vector stable when it appears alone or with other inputs. The API bounds input
batches and serializes access to the model session. One persistent watchdog
thread sends native termination for cancellation or a 60-second inference
deadline. A call accepts at most 64 input strings and 4 MiB of combined UTF-8
input.
