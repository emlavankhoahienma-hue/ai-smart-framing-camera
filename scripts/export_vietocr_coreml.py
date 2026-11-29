"""Export pinned official VietOCR vgg_seq2seq weights to iOS CoreML + FP16 Decoder.

Produces:
  - VietOCREncoder.mlpackage  (VGG19-BN + BiGRU Encoder, iOS 17 mlprogram, EnumeratedShapes)
  - VietOCRDecoder.bin        (32-byte VOCR header + exact ordered FP16 Bahdanau GRU weights, 2.45 MB)
  - VietOCRVocab.json         (233-token official VietOCR vocabulary)
  - VietOCRModelManifest.json (provenance SHA-256 + macOS CoreML parity report)
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import struct
import sys
import time
import urllib.request
from pathlib import Path

import coremltools as ct
import numpy as np
from PIL import Image, ImageDraw, ImageFont
import torch
from torch import nn
from torchvision import models


VIETOCR_WEIGHTS_URL = "https://vocr.vn/data/vietocr/vgg_seq2seq.pth"
VIETOCR_WEIGHTS_SHA256 = "0921503a41375a0584268e23ef3d414ea478a8fe8777865c7745d38f2d0bc5db"

# Exact official VietOCR character table from config/base.yml (229 chars + 4 special tokens = 233)
VIETOCR_CHARS = (
    "aAàÀảẢãÃáÁạẠăĂằẰẳẲẵẴắẮặẶâÂầẦẩẨẫẪấẤậẬ"
    "bBcCdDđĐ"
    "eEèÈẻẺẽẼéÉẹẸêÊềỀểỂễỄếẾệỆ"
    "fFgGhH"
    "iIìÌỉỈĩĨíÍịỊ"
    "jJkKlLmMnN"
    "oOòÒỏỎõÕóÓọỌôÔồỒổỔỗỖốỐộỘơƠờỜởỞỡỠớỚợỢ"
    "pPqQrRsStT"
    "uUùÙủỦũŨúÚụỤưƯừỪửỬữỮứỨựỰ"
    "vVwWxX"
    "yYỳỲỷỶỹỸýÝỵỴ"
    "zZ0123456789!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~ "
)

SUPPORTED_WIDTHS = [64, 96, 128, 192, 256, 320, 384, 512]
IMAGE_HEIGHT = 32
DECODER_MAGIC = 0x52434F56  # "VOCR" little-endian
DECODER_VERSION = 1


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def ensure_weights(cache_path: Path) -> Path:
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    if cache_path.is_file():
        actual = sha256_file(cache_path)
        if actual == VIETOCR_WEIGHTS_SHA256:
            print(f"Using cached VietOCR weights: {cache_path}")
            return cache_path
        print(f"Cached VietOCR weights hash mismatch ({actual}); re-downloading...")
        cache_path.unlink()

    tmp_path = cache_path.with_suffix(".pth.part")
    for attempt in range(1, 4):
        try:
            print(f"Downloading VietOCR vgg_seq2seq weights (attempt {attempt}/3)...")
            req = urllib.request.Request(
                VIETOCR_WEIGHTS_URL,
                headers={"User-Agent": "AISmartFramingCamera-CI/1.0"},
            )
            with urllib.request.urlopen(req, timeout=120) as resp, tmp_path.open("wb") as out:
                while True:
                    block = resp.read(1024 * 1024)
                    if not block:
                        break
                    out.write(block)
            actual = sha256_file(tmp_path)
            if actual != VIETOCR_WEIGHTS_SHA256:
                raise RuntimeError(
                    f"VietOCR weights SHA-256 mismatch: expected {VIETOCR_WEIGHTS_SHA256}, got {actual}"
                )
            tmp_path.replace(cache_path)
            print(f"Verified VietOCR weights SHA-256: {actual}")
            return cache_path
        except Exception as exc:
            if tmp_path.exists():
                tmp_path.unlink()
            if attempt == 3:
                raise
            print(f"Download attempt {attempt} failed: {exc}; retrying in 5s...")
            time.sleep(5)
    raise RuntimeError("Failed to download VietOCR weights")


# ---------------------------------------------------------------------------
# Exact standalone VietOCR vgg_seq2seq PyTorch architecture (matches strict=True)
# ---------------------------------------------------------------------------

class _VggBackbone(nn.Module):
    def __init__(self, hidden: int = 256, dropout: float = 0.5) -> None:
        super().__init__()
        cnn = models.vgg19_bn(weights=None)
        ss = [[2, 2], [2, 2], [2, 1], [2, 1], [1, 1]]
        ks = [[2, 2], [2, 2], [2, 1], [2, 1], [1, 1]]
        pool_idx = 0
        for i, layer in enumerate(cnn.features):
            if isinstance(layer, nn.MaxPool2d):
                cnn.features[i] = nn.AvgPool2d(
                    kernel_size=ks[pool_idx], stride=ss[pool_idx], padding=0
                )
                pool_idx += 1
        self.features = cnn.features
        self.dropout = nn.Dropout(dropout)
        self.last_conv_1x1 = nn.Conv2d(512, hidden, 1)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        conv = self.features(x)
        conv = self.dropout(conv)
        conv = self.last_conv_1x1(conv)
        conv = conv.transpose(-1, -2)
        conv = conv.reshape(conv.shape[0], conv.shape[1], -1)
        conv = conv.permute(-1, 0, 1)
        return conv


class _CNNWrapper(nn.Module):
    def __init__(self) -> None:
        super().__init__()
        self.model = _VggBackbone(hidden=256, dropout=0.5)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.model(x)


class _Encoder(nn.Module):
    def __init__(self, emb_dim: int = 256, enc_hid: int = 256, dec_hid: int = 256, dropout: float = 0.1) -> None:
        super().__init__()
        self.rnn = nn.GRU(emb_dim, enc_hid, bidirectional=True)
        self.fc = nn.Linear(enc_hid * 2, dec_hid)
        self.dropout = nn.Dropout(dropout)

    def forward(self, src: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        embedded = self.dropout(src)
        h0 = torch.zeros(2, src.shape[1], 256, dtype=src.dtype, device=src.device)
        outputs, hidden = self.rnn(embedded, h0)
        hidden = torch.tanh(self.fc(torch.cat((hidden[0], hidden[1]), dim=1)))
        return outputs, hidden


class _Attention(nn.Module):
    def __init__(self, enc_hid: int = 256, dec_hid: int = 256) -> None:
        super().__init__()
        self.attn = nn.Linear(enc_hid * 2 + dec_hid, dec_hid)
        self.v = nn.Linear(dec_hid, 1, bias=False)

    def forward(self, hidden: torch.Tensor, encoder_outputs: torch.Tensor) -> torch.Tensor:
        src_len = encoder_outputs.shape[0]
        h_rep = hidden.unsqueeze(1).repeat(1, src_len, 1)
        enc_perm = encoder_outputs.permute(1, 0, 2)
        energy = torch.tanh(self.attn(torch.cat((h_rep, enc_perm), dim=2)))
        scores = self.v(energy).squeeze(2)
        return torch.softmax(scores, dim=1)


class _Decoder(nn.Module):
    def __init__(self, vocab_size: int = 233, emb_dim: int = 256, enc_hid: int = 256, dec_hid: int = 256, dropout: float = 0.1) -> None:
        super().__init__()
        self.output_dim = vocab_size
        self.attention = _Attention(enc_hid, dec_hid)
        self.embedding = nn.Embedding(vocab_size, emb_dim)
        self.rnn = nn.GRU(enc_hid * 2 + emb_dim, dec_hid)
        self.fc_out = nn.Linear(enc_hid * 2 + dec_hid + emb_dim, vocab_size)
        self.dropout = nn.Dropout(dropout)

    def forward(self, token: torch.Tensor, hidden: torch.Tensor, encoder_outputs: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        embedded = self.dropout(self.embedding(token.unsqueeze(0)))
        alpha = self.attention(hidden, encoder_outputs).unsqueeze(1)
        weighted = torch.bmm(alpha, encoder_outputs.permute(1, 0, 2)).permute(1, 0, 2)
        rnn_in = torch.cat((embedded, weighted), dim=2)
        out, new_hidden = self.rnn(rnn_in, hidden.unsqueeze(0))
        logits = self.fc_out(torch.cat((out.squeeze(0), weighted.squeeze(0), embedded.squeeze(0)), dim=1))
        return logits, new_hidden.squeeze(0)


class _Seq2Seq(nn.Module):
    def __init__(self, vocab_size: int = 233) -> None:
        super().__init__()
        self.encoder = _Encoder(256, 256, 256, 0.1)
        self.decoder = _Decoder(vocab_size, 256, 256, 256, 0.1)


class _VietOCRFull(nn.Module):
    def __init__(self, vocab_size: int = 233) -> None:
        super().__init__()
        self.cnn = _CNNWrapper()
        self.transformer = _Seq2Seq(vocab_size)


class _EncoderExportModule(nn.Module):
    """Single-batch CoreML export wrapper for VGG19-BN + BiGRU encoder."""

    def __init__(self, full: _VietOCRFull) -> None:
        super().__init__()
        self.features = full.cnn.model.features
        self.last_conv_1x1 = full.cnn.model.last_conv_1x1
        self.rnn = full.transformer.encoder.rnn
        self.fc = full.transformer.encoder.fc

    def forward(self, image: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        conv = self.features(image)          # (1, 512, 2, W/4)
        conv = self.last_conv_1x1(conv)      # (1, 256, 2, W/4)
        conv = conv.transpose(-1, -2)        # (1, 256, W/4, 2)
        conv = conv.reshape(1, 256, -1)      # (1, 256, W/2) — dynamic -1 for EnumeratedShapes
        src = conv.permute(2, 0, 1)          # (W/2, 1, 256)
        h0 = torch.zeros(2, 1, 256, dtype=image.dtype)
        enc_out, hidden = self.rnn(src, h0)  # enc_out: (W/2, 1, 512), hidden: (2, 1, 256)
        cat_h = torch.cat((hidden[0:1, 0, :], hidden[1:2, 0, :]), dim=1)  # (1, 512)
        init_hidden = torch.tanh(self.fc(cat_h)).reshape(256)             # (256,)
        encoder_outputs = enc_out.reshape(-1, 512)                        # (W/2, 512)
        return encoder_outputs, init_hidden


def export_decoder_binary(decoder: _Decoder, out_path: Path) -> tuple[str, int]:
    """Export exact FP16 Bahdanau GRU decoder weights matching NativeOpticsCore.cpp."""
    sd = {k: v.detach().cpu().numpy().astype(np.float32) for k, v in decoder.state_dict().items()}

    emb = sd["embedding.weight"]                  # (233, 256)
    attn_w = sd["attention.attn.weight"]          # (256, 768) = [W_h(256), W_e(512)]
    attn_w_h = np.ascontiguousarray(attn_w[:, :256])
    attn_w_e = np.ascontiguousarray(attn_w[:, 256:])
    attn_b = sd["attention.attn.bias"]            # (256,)
    attn_v = sd["attention.v.weight"].reshape(256)  # (256,)
    gru_w_ih = sd["rnn.weight_ih_l0"]             # (768, 768)
    gru_b_ih = sd["rnn.bias_ih_l0"]               # (768,)
    gru_w_hh = sd["rnn.weight_hh_l0"]             # (768, 256)
    gru_b_hh = sd["rnn.bias_hh_l0"]               # (768,)
    fc_out_w = sd["fc_out.weight"]                # (233, 1024)
    fc_out_b = sd["fc_out.bias"]                  # (233,)

    ordered = [
        emb, attn_w_h, attn_w_e, attn_b, attn_v,
        gru_w_ih, gru_b_ih, gru_w_hh, gru_b_hh,
        fc_out_w, fc_out_b,
    ]
    half_chunks = [np.ascontiguousarray(arr.reshape(-1), dtype=np.float16) for arr in ordered]
    total_halfs = sum(c.size for c in half_chunks)
    assert total_halfs == 1283561, f"Unexpected VietOCR decoder FP16 element count: {total_halfs}"

    header = struct.pack(
        "<8I",
        DECODER_MAGIC,
        DECODER_VERSION,
        233,
        256,
        256,
        512,
        total_halfs,
        0,
    )
    with out_path.open("wb") as f:
        f.write(header)
        for chunk in half_chunks:
            f.write(chunk.tobytes())

    digest = sha256_file(out_path)
    return digest, out_path.stat().st_size


def decode_greedy_fp16_reference(
    blob_bytes: bytes,
    encoder_outputs: np.ndarray,
    init_hidden: np.ndarray,
    max_steps: int = 96,
) -> tuple[list[int], float]:
    """Exact bit-for-bit NumPy mirror of C++20 `noc_vietocr_decode_greedy`."""
    magic, version, V, E, H, C, total_halfs, _ = struct.unpack("<8I", blob_bytes[:32])
    assert magic == DECODER_MAGIC and version == DECODER_VERSION
    raw = np.frombuffer(blob_bytes[32:], dtype=np.float16).astype(np.float32)
    assert raw.size == total_halfs

    off = 0
    def take(shape: tuple[int, ...]) -> np.ndarray:
        nonlocal off
        n = int(np.prod(shape))
        out = raw[off:off + n].reshape(shape)
        off += n
        return out

    w_emb = take((V, E))
    w_attn_h = take((H, H))
    w_attn_e = take((H, C))
    b_attn = take((H,))
    v_attn = take((H,))
    w_gru_ih = take((3 * H, E + C))
    b_gru_ih = take((3 * H,))
    w_gru_hh = take((3 * H, H))
    b_gru_hh = take((3 * H,))
    w_fc = take((V, H + C + E))
    b_fc = take((V,))

    enc_proj = encoder_outputs @ w_attn_e.T + b_attn[None, :]  # (src_len, H)
    hidden = init_hidden.astype(np.float32).copy()
    cur_token = 1
    tokens: list[int] = []
    probs: list[float] = []

    for _ in range(max_steps):
        emb = w_emb[cur_token]
        hid_proj = w_attn_h @ hidden
        scores = np.tanh(enc_proj + hid_proj[None, :]) @ v_attn
        scores -= np.max(scores)
        exp_s = np.exp(scores)
        alpha = exp_s / np.sum(exp_s)
        weighted = alpha @ encoder_outputs

        gru_in = np.concatenate([emb, weighted])
        gi = w_gru_ih @ gru_in + b_gru_ih
        gh = w_gru_hh @ hidden + b_gru_hh
        r = 1.0 / (1.0 + np.exp(-np.clip(gi[:H] + gh[:H], -16.0, 16.0)))
        z = 1.0 / (1.0 + np.exp(-np.clip(gi[H:2 * H] + gh[H:2 * H], -16.0, 16.0)))
        n = np.tanh(gi[2 * H:] + r * gh[2 * H:])
        hidden = (1.0 - z) * n + z * hidden

        fc_in = np.concatenate([hidden, weighted, emb])
        logits = w_fc @ fc_in + b_fc
        best = int(np.argmax(logits))
        if best in (0, 2):
            break
        m_l = float(logits[best])
        tok_prob = float(1.0 / np.sum(np.exp(logits - m_l)))
        tokens.append(best)
        probs.append(tok_prob)
        cur_token = best

    mean_conf = float(np.mean(probs)) if probs else 0.0
    return tokens, mean_conf


def decode_tokens(tokens: list[int]) -> str:
    chars = []
    for t in tokens:
        idx = t - 4
        if 0 <= idx < len(VIETOCR_CHARS):
            chars.append(VIETOCR_CHARS[idx])
    return "".join(chars)


def find_vietnamese_font() -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    candidates = [
        "/System/Library/Fonts/Supplemental/Arial.ttf",
        "/System/Library/Fonts/Supplemental/Times New Roman.ttf",
        "/System/Library/Fonts/Supplemental/Tahoma.ttf",
        "/System/Library/Fonts/SFNS.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    ]
    for path in candidates:
        if os.path.isfile(path):
            return ImageFont.truetype(path, size=24)
    return ImageFont.load_default()


def render_test_line(text: str, font: ImageFont.FreeTypeFont | ImageFont.ImageFont) -> tuple[np.ndarray, int]:
    dummy = Image.new("RGB", (800, 48), (255, 255, 255))
    draw = ImageDraw.Draw(dummy)
    bbox = draw.textbbox((0, 0), text, font=font)
    tw = max(16, bbox[2] - bbox[0])
    th = max(16, bbox[3] - bbox[1])
    pad_x = 12
    pad_y = 6
    canvas = Image.new("RGB", (tw + pad_x * 2, th + pad_y * 2), (248, 248, 248))
    ImageDraw.Draw(canvas).text((pad_x - bbox[0], pad_y - bbox[1]), text, fill=(18, 18, 18), font=font)

    raw_w = int(math.ceil((IMAGE_HEIGHT * canvas.width) / max(1, canvas.height)))
    bucket_w = SUPPORTED_WIDTHS[-1]
    for w in SUPPORTED_WIDTHS:
        if raw_w <= w:
            bucket_w = w
            break
    resized = canvas.resize((bucket_w, IMAGE_HEIGHT), Image.Resampling.LANCZOS)
    arr = np.asarray(resized, dtype=np.float32) / 255.0
    nchw = np.transpose(arr, (2, 0, 1))[None, :, :, :]
    return np.ascontiguousarray(nchw, dtype=np.float32), bucket_w


def cosine_sim(a: np.ndarray, b: np.ndarray) -> float:
    af = a.reshape(-1).astype(np.float64)
    bf = b.reshape(-1).astype(np.float64)
    denom = float(np.linalg.norm(af) * np.linalg.norm(bf))
    if denom < 1e-12:
        return 1.0
    return float(np.dot(af, bf) / denom)


def evaluate_coreml_parity(
    mlmodel: ct.models.MLModel,
    full: _VietOCRFull,
    encoder_export: _EncoderExportModule,
    decoder_bytes: bytes,
) -> dict:
    font = find_vietnamese_font()
    samples = [
        "Việt Nam",
        "Nguyễn Thị Hồng Nhung",
        "Phở bò tái nạm 65.000đ",
        "STK: 19036888999011",
        "Invoice #2026 Total $129.50",
        "Cộng hòa xã hội chủ nghĩa Việt Nam",
    ]
    min_enc_cos = 1.0
    min_hid_cos = 1.0
    exact_matches = 0
    total_chars = 0
    matching_chars = 0
    details = []

    with torch.no_grad():
        for text in samples:
            inp, width = render_test_line(text, font)
            pt_enc, pt_hid = encoder_export(torch.from_numpy(inp))
            pt_enc_np = pt_enc.numpy()
            pt_hid_np = pt_hid.numpy()

            # PyTorch reference decode
            pt_tokens = []
            cur = torch.tensor([1], dtype=torch.long)
            h_pt = pt_hid.unsqueeze(0)
            enc_pt_3d = pt_enc.unsqueeze(1)
            for _ in range(96):
                logits, h_pt = full.transformer.decoder(cur, h_pt, enc_pt_3d)
                best = int(torch.argmax(logits, dim=1).item())
                if best in (0, 2):
                    break
                pt_tokens.append(best)
                cur = torch.tensor([best], dtype=torch.long)
            pt_str = decode_tokens(pt_tokens)

            # CoreML encoder + FP16 decoder binary
            cm_out = mlmodel.predict({"image": inp})
            cm_enc = np.asarray(cm_out["encoder_outputs"], dtype=np.float32)
            cm_hid = np.asarray(cm_out["init_hidden"], dtype=np.float32)
            assert cm_enc.shape == (width // 2, 512), f"Bad CoreML encoder shape {cm_enc.shape} for W={width}"
            assert cm_hid.shape == (256,), f"Bad CoreML init_hidden shape {cm_hid.shape}"

            enc_cos = cosine_sim(pt_enc_np, cm_enc)
            hid_cos = cosine_sim(pt_hid_np, cm_hid)
            min_enc_cos = min(min_enc_cos, enc_cos)
            min_hid_cos = min(min_hid_cos, hid_cos)

            cm_tokens, cm_conf = decode_greedy_fp16_reference(decoder_bytes, cm_enc, cm_hid)
            cm_str = decode_tokens(cm_tokens)

            if pt_str == cm_str:
                exact_matches += 1
            total_chars += max(len(pt_str), len(cm_str), 1)
            matching_chars += sum(1 for a, b in zip(pt_str, cm_str) if a == b)
            details.append({
                "prompt": text,
                "width": width,
                "pytorch": pt_str,
                "coreml": cm_str,
                "encCosine": round(enc_cos, 6),
                "hidCosine": round(hid_cos, 6),
                "confidence": round(cm_conf, 4),
            })

    return {
        "checked": True,
        "samples": len(samples),
        "exactPyTorchVsCoreMLMatches": exact_matches,
        "charAgreement": round(matching_chars / max(total_chars, 1), 6),
        "minEncoderCosine": round(min_enc_cos, 6),
        "minHiddenCosine": round(min_hid_cos, 6),
        "details": details,
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache-dir", default=".model-cache/vietocr")
    parser.add_argument("--out-dir", default=".")
    args = parser.parse_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    weights_path = ensure_weights(Path(args.cache_dir) / "vgg_seq2seq.pth")

    full = _VietOCRFull(vocab_size=233)
    state_dict = torch.load(weights_path, map_location="cpu", weights_only=True)
    full.load_state_dict(state_dict, strict=True)
    full.eval()

    # 1. Export FP16 Bahdanau GRU decoder binary + vocabulary JSON
    decoder_bin_path = out_dir / "VietOCRDecoder.bin"
    decoder_sha256, decoder_bytes_len = export_decoder_binary(full.transformer.decoder, decoder_bin_path)
    decoder_bytes = decoder_bin_path.read_bytes()
    print(f"Exported {decoder_bin_path} ({decoder_bytes_len:,} bytes, SHA256={decoder_sha256[:16]}...)")

    vocab_path = out_dir / "VietOCRVocab.json"
    vocab_payload = {
        "pad": 0,
        "sos": 1,
        "eos": 2,
        "mask": 3,
        "vocabSize": 233,
        "chars": VIETOCR_CHARS,
    }
    vocab_path.write_text(json.dumps(vocab_payload, ensure_ascii=False, indent=2), encoding="utf-8")

    # 2. Trace & convert VGG19-BN + BiGRU Encoder to CoreML iOS 17 mlprogram
    encoder_export = _EncoderExportModule(full).eval()
    example_input = torch.rand(1, 3, IMAGE_HEIGHT, 256, dtype=torch.float32)
    with torch.no_grad():
        traced = torch.jit.trace(encoder_export, example_input)

    enum_shapes = ct.EnumeratedShapes(
        shapes=[(1, 3, IMAGE_HEIGHT, w) for w in SUPPORTED_WIDTHS],
        default=(1, 3, IMAGE_HEIGHT, 256),
    )
    mlmodel_fp16 = ct.convert(
        traced,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT16,
        inputs=[ct.TensorType(name="image", shape=enum_shapes, dtype=np.float32)],
        outputs=[
            ct.TensorType(name="encoder_outputs", dtype=np.float32),
            ct.TensorType(name="init_hidden", dtype=np.float32),
        ],
    )

    # 3. Try 8-bit linear symmetric weight quantization (cuts ~40MB -> ~21MB); verify macOS parity!
    selected_model = mlmodel_fp16
    selected_precision = "fp16"
    parity_report = None

    if sys.platform == "darwin":
        try:
            op_config = ct.optimize.coreml.OpLinearQuantizerConfig(
                mode="linear_symmetric",
                dtype="int8",
                granularity="per_channel",
                weight_threshold=2048,
            )
            quant_config = ct.optimize.coreml.OptimizationConfig(global_config=op_config)
            mlmodel_int8 = ct.optimize.coreml.linear_quantize_weights(mlmodel_fp16, config=quant_config)
            int8_parity = evaluate_coreml_parity(mlmodel_int8, full, encoder_export, decoder_bytes)
            print(f"VietOCR INT8 CoreML parity: {json.dumps(int8_parity, ensure_ascii=False)}")
            if (
                int8_parity["minEncoderCosine"] >= 0.992
                and int8_parity["minHiddenCosine"] >= 0.992
                and int8_parity["charAgreement"] >= 0.98
            ):
                selected_model = mlmodel_int8
                selected_precision = "int8_weights_fp16_act"
                parity_report = int8_parity
            else:
                print("INT8 parity below strict 0.992 threshold; falling back to FP16 encoder.")
        except Exception as exc:
            print(f"INT8 weight quantization skipped ({exc}); using FP16 encoder.")

        if parity_report is None:
            parity_report = evaluate_coreml_parity(mlmodel_fp16, full, encoder_export, decoder_bytes)
            print(f"VietOCR FP16 CoreML parity: {json.dumps(parity_report, ensure_ascii=False)}")
            if parity_report["minEncoderCosine"] < 0.995 or parity_report["charAgreement"] < 0.98:
                raise RuntimeError(f"VietOCR FP16 CoreML parity failed: {parity_report}")
    else:
        parity_report = {"checked": False, "note": "CoreML prediction requires macOS"}

    mlpackage_path = out_dir / "VietOCREncoder.mlpackage"
    selected_model.save(str(mlpackage_path))

    manifest = {
        "name": "VietOCR-vgg_seq2seq",
        "upstreamRepository": "pbcquoc/vietocr",
        "weightsURL": VIETOCR_WEIGHTS_URL,
        "weightsSHA256": VIETOCR_WEIGHTS_SHA256,
        "encoderPrecision": selected_precision,
        "inputProfile": "RGB float32 NCHW [0,1]; height=32; LANCZOS bucket width in [64,96,128,192,256,320,384,512]",
        "supportedWidths": SUPPORTED_WIDTHS,
        "vocabSize": 233,
        "decoderBinarySHA256": decoder_sha256,
        "decoderBinaryBytes": decoder_bytes_len,
        "parity": parity_report,
    }
    manifest_path = out_dir / "VietOCRModelManifest.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"Saved {mlpackage_path} ({selected_precision}) & {manifest_path}")


if __name__ == "__main__":
    main()
