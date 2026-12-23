"""Convert Google's MediaPipe face landmark + blendshape networks (Apache 2.0) to Core ML.

The TFLite graphs only use a small set of standard ops, so they are rebuilt directly in
PyTorch from the flatbuffer and traced into Core ML. Output is numerically checked against
the original TFLite models; the script fails if they disagree.

    uv venv -p 3.12 .venv && uv pip install -r tools/requirements.txt
    python tools/convert_models.py --task face_landmarker.task --out build/models
"""
import argparse, sys, zipfile
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
import coremltools as ct
from ai_edge_litert import schema_py_generated as S
from ai_edge_litert.interpreter import Interpreter

OPS = {v: k for k, v in vars(S.BuiltinOperator).items() if not k.startswith("_")}
DTYPES = {0: np.float32, 1: np.float16, 2: np.int32, 4: np.int64, 6: np.bool_, 9: np.int8}


def activation(x, code):
    return {0: lambda v: v, 1: F.relu, 3: F.relu6}[code](x)


class TFLiteGraph(torch.nn.Module):
    def __init__(self, blob, nchw):
        super().__init__()
        self.m = S.ModelT.InitFromObj(S.Model.GetRootAs(blob, 0))
        self.g = self.m.subgraphs[0]
        self.nchw = nchw  # True: keep activations NCHW throughout (pure CNNs)
        self.shapes = [tuple(t.shape) if t.shape is not None else () for t in self.g.tensors]
        self.consts = {}
        for i, t in enumerate(self.g.tensors):
            data = self.m.buffers[t.buffer].data
            if data is not None and len(data):
                a = np.frombuffer(bytes(data), DTYPES[t.type]).reshape(self.shapes[i])
                self.consts[i] = a.astype(np.float32) if a.dtype == np.float16 else a.copy()
        for op in self.g.operators:  # fold weight dequantisation
            if self.name(op) == "DEQUANTIZE" and op.inputs[0] in self.consts:
                self.consts[op.outputs[0]] = self.consts[op.inputs[0]].astype(np.float32)

    def name(self, op):
        c = self.m.operatorCodes[op.opcodeIndex]
        return OPS[max(c.builtinCode, c.deprecatedBuiltinCode)]

    @staticmethod
    def same_pad(size, k, s):
        total = max((int(np.ceil(size / s)) - 1) * s + k - size, 0)
        return total // 2, total - total // 2

    def conv_input(self, x, idx, k, s, padding):
        if not self.nchw:
            x = x.permute(0, 3, 1, 2)
        if padding == 0:
            _, h, w, _ = self.shapes[idx]
            (t, b), (l, r) = self.same_pad(h, k[0], s[0]), self.same_pad(w, k[1], s[1])
            if t or b or l or r:
                x = F.pad(x, (l, r, t, b))
        return x

    def out4(self, x):
        return x if self.nchw else x.permute(0, 2, 3, 1)

    def forward(self, x):
        env = {self.g.inputs[0]: x}

        def val(i):
            if i in env:
                return env[i]
            c = torch.from_numpy(np.array(self.consts[i]))
            if self.nchw and c.dim() == 4:
                c = c.permute(0, 3, 1, 2)
            elif self.nchw and c.dim() == 3:  # PReLU slopes H,W,C
                c = c.permute(2, 0, 1)
            return c

        for op in self.g.operators:
            n, i, o, p = self.name(op), op.inputs, op.outputs[0], op.builtinOptions
            if o in self.consts:
                continue
            if n in ("CONV_2D", "DEPTHWISE_CONV_2D"):
                w = torch.from_numpy(np.array(self.consts[i[1]]))
                b = torch.from_numpy(np.array(self.consts[i[2]])) if len(i) > 2 and i[2] >= 0 else None
                s = (p.strideH, p.strideW)
                a = self.conv_input(val(i[0]), i[0], w.shape[1:3], s, p.padding)
                depth = n.startswith("DEPTH")
                w = w.permute(3, 0, 1, 2) if depth else w.permute(0, 3, 1, 2)
                r = F.conv2d(a, w, b, s, 0, (p.dilationHFactor, p.dilationWFactor), w.shape[0] if depth else 1)
                r = self.out4(activation(r, p.fusedActivationFunction))
            elif n == "MAX_POOL_2D":
                k, s = (p.filterHeight, p.filterWidth), (p.strideH, p.strideW)
                r = self.out4(F.max_pool2d(self.conv_input(val(i[0]), i[0], k, s, p.padding), k, s))
            elif n == "PRELU":
                slope = self.consts[i[1]].reshape(-1)
                assert self.nchw and slope.size == self.shapes[i[0]][-1]
                r = F.prelu(val(i[0]), torch.from_numpy(slope.copy()))
            elif n == "PAD":
                q = self.consts[i[1]].tolist()
                q = [q[0], q[3], q[1], q[2]] if self.nchw else q
                r = F.pad(val(i[0]), [v for ax in reversed(q) for v in ax])
            elif n in ("ADD", "SUB", "MUL", "DIV", "SQUARED_DIFFERENCE"):
                a, b = val(i[0]), val(i[1])
                r = {"ADD": lambda: a + b, "SUB": lambda: a - b, "MUL": lambda: a * b, "DIV": lambda: a / b,
                     "SQUARED_DIFFERENCE": lambda: (a - b) * (a - b)}[n]()
                r = activation(r, getattr(p, "fusedActivationFunction", 0) or 0)
            elif n in ("MEAN", "SUM"):
                ax = [int(v) for v in np.atleast_1d(self.consts[i[1]])]
                r = getattr(val(i[0]), n.lower())(dim=ax, keepdim=bool(p.keepDims))
            elif n == "NEG":
                r = -val(i[0])
            elif n == "RSQRT":
                r = torch.rsqrt(val(i[0]))
            elif n == "SQRT":
                r = torch.sqrt(val(i[0]))
            elif n == "LOGISTIC":
                r = torch.sigmoid(val(i[0]))
            elif n == "TRANSPOSE":
                r = val(i[0]).permute(*[int(v) for v in self.consts[i[1]]])
            elif n == "RESHAPE":
                a = val(i[0])
                if self.nchw and a.dim() == 4:
                    a = a.permute(0, 2, 3, 1)
                r = a.reshape(self.shapes[o])
            elif n == "CONCATENATION":
                r = torch.cat([val(k) for k in i], dim=p.axis)
            elif n == "STRIDED_SLICE":
                a, (bg, en, st) = val(i[0]), [self.consts[k].tolist() for k in i[1:4]]
                assert not p.ellipsisMask and not p.newAxisMask
                idx = []
                for d, (u, v, w) in enumerate(zip(bg, en, st)):
                    if p.shrinkAxisMask >> d & 1:
                        idx.append(int(u))
                    else:
                        idx.append(slice(None if p.beginMask >> d & 1 else int(u), None if p.endMask >> d & 1 else int(v), int(w)))
                r = a[tuple(idx)]
            else:
                raise NotImplementedError(n)
            env[o] = r
        return tuple(env[k].reshape(1, -1) for k in self.g.outputs)


def tflite_run(blob, x):
    it = Interpreter(model_content=blob)
    it.allocate_tensors()
    it.set_tensor(it.get_input_details()[0]["index"], x)
    it.invoke()
    return [it.get_tensor(d["index"]).reshape(1, -1) for d in it.get_output_details()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--task", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--face", help="optional 256x256 face crop .npy (HWC, 0..1) for a realistic check")
    a = ap.parse_args()
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    z = zipfile.ZipFile(a.task)
    lic = "Apache-2.0. Converted from Google MediaPipe Face Landmarker."

    blob = z.read("face_landmarks_detector.tflite")
    net = TFLiteGraph(blob, nchw=True).eval()
    x = np.load(a.face).astype(np.float32)[None] if a.face else np.random.default_rng(0).random((1, 256, 256, 3), np.float32)
    ref = tflite_run(blob, x)
    tx = torch.from_numpy(x).permute(0, 3, 1, 2).contiguous()
    with torch.no_grad():
        got = [t.numpy() for t in net(tx)]
    err = max(float(np.abs(g - r).max()) for g, r in zip(got, ref))
    print(f"FaceMesh torch vs tflite max abs err {err:.5f}")
    assert err < 0.05
    ml = ct.convert(torch.jit.trace(net, tx), inputs=[ct.ImageType("image", tx.shape, scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
                    outputs=[ct.TensorType("landmarks"), ct.TensorType("presence"), ct.TensorType("handedness")],
                    minimum_deployment_target=ct.target.macOS14, compute_precision=ct.precision.FLOAT16)
    ml.license, ml.author, ml.short_description = lic, "Google MediaPipe", "478 3D face + iris landmarks"
    ml.save(str(out / "FaceMesh.mlpackage"))

    from PIL import Image
    img = Image.fromarray((x[0] * 255).round().astype(np.uint8))
    p = ml.predict({"image": img})
    xr = np.asarray(img, np.float32)[None] / 255
    d = np.abs(p["landmarks"].reshape(-1, 3)[:, :2] - tflite_run(blob, xr)[0].reshape(-1, 3)[:, :2])
    print(f"FaceMesh coreml vs tflite xy err mean {d.mean():.4f}px max {d.max():.4f}px (of 256), presence {p['presence'].ravel()}")

    blob = z.read("face_blendshapes.tflite")
    net = TFLiteGraph(blob, nchw=False).eval()
    pts = np.random.default_rng(0).random((1, 146, 2), np.float32)
    ref = tflite_run(blob, pts)[0]
    with torch.no_grad():
        got = net(torch.from_numpy(pts))[0].numpy()
    print(f"Blendshapes torch vs tflite max abs err {np.abs(got - ref).max():.6f}")
    assert np.abs(got - ref).max() < 1e-3
    ml = ct.convert(torch.jit.trace(net, torch.from_numpy(pts)), inputs=[ct.TensorType("points", pts.shape)], outputs=[ct.TensorType("scores")],
                    minimum_deployment_target=ct.target.macOS14, compute_precision=ct.precision.FLOAT32)
    ml.license, ml.author = lic, "Google MediaPipe"
    ml.save(str(out / "Blendshapes.mlpackage"))
    print(f"Blendshapes coreml err {np.abs(ml.predict({'points': pts})['scores'] - ref).max():.6f}")


if __name__ == "__main__":
    main()
