"""Neko Cloud machine-learning service.

nekod sends it photo thumbnails and search text; it never sees the NAS itself.

  POST /analyze  body: JPEG  -> {"clip": [512 floats], "faces": [{"box": [x, y, w, h], "score": s, "embedding": [128 floats]}]}
  POST /text     body: {"text": "..."} -> {"clip": [512 floats]}
  GET  /health

CLIP: sentence-transformers clip-ViT-B-32 for images and its multilingual text twin (50+ languages,
including Chinese), which maps text into the same vector space. Faces: OpenCV YuNet (detection) and
SFace (recognition). All vectors are L2-normalised. Models download on first start into NEKO_ML_MODELS.
"""

import io
import json
import os
import threading
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import cv2
import numpy as np
from PIL import Image

MODELS = os.environ.get("NEKO_ML_MODELS", os.path.join(os.path.dirname(__file__), "models"))
FACE_MODELS = {
    "face_detection_yunet_2023mar.onnx": "https://github.com/opencv/opencv_zoo/raw/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx",
    "face_recognition_sface_2021dec.onnx": "https://github.com/opencv/opencv_zoo/raw/main/models/face_recognition_sface/face_recognition_sface_2021dec.onnx",
}
MIN_FACE_SCORE = 0.85
MIN_FACE_PX = 24  # smaller faces in a 512px thumbnail are too blurry to recognise

_lock = threading.Lock()
_recog_lock = threading.Lock()
_models = {}


def models():
    with _lock:
        if not _models:
            os.makedirs(MODELS, exist_ok=True)
            for name, url in FACE_MODELS.items():
                path = os.path.join(MODELS, name)
                if not os.path.exists(path):
                    print(f"downloading {name}", flush=True)
                    urllib.request.urlretrieve(url, path + ".part")
                    os.replace(path + ".part", path)
            from sentence_transformers import SentenceTransformer

            cache = os.path.join(MODELS, "hf")
            _models["image"] = SentenceTransformer("clip-ViT-B-32", cache_folder=cache)
            _models["text"] = SentenceTransformer("sentence-transformers/clip-ViT-B-32-multilingual-v1", cache_folder=cache)
            _models["detect"] = os.path.join(MODELS, "face_detection_yunet_2023mar.onnx")
            _models["recog"] = cv2.FaceRecognizerSF.create(os.path.join(MODELS, "face_recognition_sface_2021dec.onnx"), "")
        return _models


def unit(v):
    v = np.asarray(v, dtype=np.float32).ravel()
    n = float(np.linalg.norm(v))
    return (v / n if n > 0 else v).tolist()


def analyze(jpeg: bytes):
    m = models()
    pil = Image.open(io.BytesIO(jpeg)).convert("RGB")
    clip = m["image"].encode(pil, convert_to_numpy=True)
    bgr = cv2.cvtColor(np.asarray(pil), cv2.COLOR_RGB2BGR)
    h, w = bgr.shape[:2]
    # YuNet keeps per-size state, so make one per call (cheap) instead of sharing across threads.
    det = cv2.FaceDetectorYN.create(m["detect"], "", (w, h), MIN_FACE_SCORE, 0.3, 5000)
    _, found = det.detect(bgr)
    faces = []
    for row in found if found is not None else []:
        x, y, fw, fh = (float(v) for v in row[:4])
        if min(fw, fh) < MIN_FACE_PX:
            continue
        # The shared SFace net reuses its output buffer: parallel calls returned each other's embeddings.
        with _recog_lock:
            emb = unit(m["recog"].feature(m["recog"].alignCrop(bgr, row)))
        faces.append({
            "box": [max(x, 0) / w, max(y, 0) / h, fw / w, fh / h],
            "score": float(row[-1]),
            "embedding": emb,
        })
    return {"clip": unit(clip), "faces": faces}


def text(t: str):
    return {"clip": unit(models()["text"].encode(t, convert_to_numpy=True))}


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            self.reply(200, {"status": "ok", "loaded": bool(_models)})
        else:
            self.reply(404, {"error": "not found"})

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n <= 0 or n > 32 << 20:
            return self.reply(400, {"error": "body required (max 32 MB)"})
        body = self.rfile.read(n)
        try:
            if self.path == "/analyze":
                self.reply(200, analyze(body))
            elif self.path == "/text":
                t = str(json.loads(body).get("text", "")).strip()[:500]
                if not t:
                    return self.reply(400, {"error": "text required"})
                self.reply(200, text(t))
            else:
                self.reply(404, {"error": "not found"})
        except Exception as e:  # report bad images to nekod instead of dropping the connection
            self.reply(500, {"error": str(e)})

    def log_message(self, fmt, *args):
        pass


if __name__ == "__main__":
    addr = os.environ.get("NEKO_ML_LISTEN", "0.0.0.0:3003")
    host, port = addr.rsplit(":", 1)
    if os.environ.get("NEKO_ML_PRELOAD", "1") == "1":
        models()
    print(f"neko-ml listening on {addr}", flush=True)
    ThreadingHTTPServer((host, int(port)), Handler).serve_forever()
