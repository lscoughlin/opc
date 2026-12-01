#!/usr/bin/env python3
"""Create fixed MiniLM vectors from local model files and the Python ORT oracle."""
import json
import hashlib
from pathlib import Path

import numpy as np
import onnxruntime as ort
import tokenizers
from tokenizers import Tokenizer, models, normalizers, pre_tokenizers, processors

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "assets/models/all-MiniLM-L6-v2"
MODEL = ASSETS / "model_quantized.onnx"
VOCAB = ASSETS / "vocab.txt"

texts = [
    "local search",
    "Installation\nAdd the package before the first use.",
    "local search",
]
if ort.__version__ != "1.24.4":
    raise SystemExit("The local oracle requires ONNX Runtime 1.24.4")
if tokenizers.__version__ != "0.22.2":
    raise SystemExit("The local oracle requires tokenizers 0.22.2")
if np.__version__ != "2.4.4":
    raise SystemExit("The local oracle requires NumPy 2.4.4")

tokenizer = Tokenizer(models.WordPiece.from_file(str(VOCAB), unk_token="[UNK]"))
tokenizer.normalizer = normalizers.BertNormalizer(
    clean_text=True, handle_chinese_chars=True, strip_accents=True, lowercase=True
)
tokenizer.pre_tokenizer = pre_tokenizers.BertPreTokenizer()
tokenizer.post_processor = processors.TemplateProcessing(
    single="[CLS] $A [SEP]",
    special_tokens=[("[CLS]", 101), ("[SEP]", 102)],
)
encodings = [tokenizer.encode(text) for text in texts]
sequence_length = 512

options = ort.SessionOptions()
options.intra_op_num_threads = 1
options.inter_op_num_threads = 1
options.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
session = ort.InferenceSession(str(MODEL), options, providers=["CPUExecutionProvider"])
vectors = []
for row, encoding in enumerate(encodings):
    ids = np.zeros((1, sequence_length), dtype=np.int64)
    mask = np.zeros_like(ids)
    types = np.zeros_like(ids)
    ids[0, : len(encoding.ids)] = encoding.ids
    mask[0, : len(encoding.ids)] = encoding.attention_mask
    output = session.run(["last_hidden_state"], {
        "input_ids": ids,
        "attention_mask": mask,
        "token_type_ids": types,
    })[0]
    pooled = output[0, : len(encoding.ids)].mean(axis=0)
    pooled = pooled / np.linalg.norm(pooled)
    vectors.append([float(value) for value in pooled])

result = {
    "model_sha256": hashlib.sha256(MODEL.read_bytes()).hexdigest(),
    "tokenizer_sha256": hashlib.sha256(VOCAB.read_bytes()).hexdigest(),
    "runtime_version": ort.__version__,
    "inference_batch_policy": "single_sample",
    "inputs": texts,
    "token_ids": [item.ids for item in encodings],
    "vectors": vectors,
}
output_path = ROOT / "test/model/minilm-golden.json"
output_path.write_text(json.dumps(result, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
print(output_path)
