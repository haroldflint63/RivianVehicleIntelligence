"""Runs gradient-boosted trees, and explains them, without any ML library.

Models are trained offline with XGBoost and exported as JSON. Shipping XGBoost, NumPy and SHAP
to a serverless function would add hundreds of megabytes to evaluate a few hundred small trees.
`contributions` is the exact TreeSHAP algorithm (Lundberg et al., 2018). The training script
checks both functions against XGBoost's own output, and a test repeats that on saved examples.
"""

import math
import struct
from dataclasses import dataclass
from typing import Any


def _f32(x: float) -> float:
    """XGBoost compares in single precision, so a tie must be decided the same way."""
    return float(struct.unpack("f", struct.pack("f", x))[0])


def sigmoid(x: float) -> float:
    return 1.0 / (1.0 + math.exp(-max(-60.0, min(60.0, x))))


@dataclass(frozen=True)
class Tree:
    feature: list[int]  # -1 marks a leaf
    threshold: list[float]
    left: list[int]
    right: list[int]
    value: list[float]
    cover: list[float]  # training weight that reached each node

    def leaf(self, x: list[float]) -> float:
        i = 0
        while self.feature[i] >= 0:
            i = self.left[i] if x[self.feature[i]] < self.threshold[i] else self.right[i]
        return self.value[i]

    def mean(self, i: int = 0) -> float:
        if self.feature[i] < 0:
            return self.value[i]
        a, b = self.left[i], self.right[i]
        return (self.cover[a] * self.mean(a) + self.cover[b] * self.mean(b)) / self.cover[i]


@dataclass(frozen=True)
class Forest:
    base: float
    trees: list[Tree]

    @staticmethod
    def load(raw: dict[str, Any]) -> "Forest":
        return Forest(raw["base"], [Tree(*t) for t in raw["trees"]])

    def raw(self, x: list[float]) -> float:
        x = [_f32(v) for v in x]
        return self.base + sum(t.leaf(x) for t in self.trees)

    def contributions(self, x: list[float]) -> tuple[float, list[float]]:
        """(average output, how far each feature moved this one). They add up to raw(x)."""
        x = [_f32(v) for v in x]
        phi = [0.0] * len(x)
        for t in self.trees:
            _shap(t, x, phi, 0, [], 1.0, 1.0, -1)
        return self.base + sum(t.mean() for t in self.trees), phi


# A path entry: feature, share of paths flowing through when it is unknown, when known, weight
Path = list[tuple[int, float, float, float]]


def _extend(path: Path, zero: float, one: float, feature: int) -> Path:
    n = len(path)
    out = [*path, (feature, zero, one, 1.0 if n == 0 else 0.0)]
    for i in range(n - 1, -1, -1):
        f, z, o, w = out[i + 1]
        out[i + 1] = (f, z, o, w + one * out[i][3] * (i + 1) / (n + 1))
        f, z, o, w = out[i]
        out[i] = (f, z, o, zero * w * (n - i) / (n + 1))
    return out


def _unwind(path: Path, at: int) -> Path:
    n = len(path) - 1
    _, zero, one, _ = path[at]
    weights = [p[3] for p in path]
    carry = weights[n]
    for i in range(n - 1, -1, -1):
        if one != 0:
            kept = weights[i]
            weights[i] = carry * (n + 1) / ((i + 1) * one)
            carry = kept - weights[i] * zero * (n - i) / (n + 1)
        else:
            weights[i] = weights[i] * (n + 1) / (zero * (n - i))
    rest = [p[:3] for i, p in enumerate(path) if i != at]
    return [(f, z, o, weights[i]) for i, (f, z, o) in enumerate(rest)]


def _shap(
    t: Tree, x: list[float], phi: list[float], i: int, path: Path, zero: float, one: float, f: int
) -> None:
    path = _extend(path, zero, one, f)
    if t.feature[i] < 0:
        for k in range(1, len(path)):
            weight = sum(p[3] for p in _unwind(path, k))
            phi[path[k][0]] += weight * (path[k][2] - path[k][1]) * t.value[i]
        return
    split = t.feature[i]
    hot, cold = (t.left[i], t.right[i]) if x[split] < t.threshold[i] else (t.right[i], t.left[i])
    in_zero = in_one = 1.0
    for k in range(1, len(path)):
        if path[k][0] == split:
            in_zero, in_one = path[k][1], path[k][2]
            path = _unwind(path, k)
            break
    cover = t.cover[i]
    _shap(t, x, phi, hot, path, in_zero * t.cover[hot] / cover, in_one, split)
    _shap(t, x, phi, cold, path, in_zero * t.cover[cold] / cover, 0.0, split)
