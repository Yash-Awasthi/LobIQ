"""The four things a caller uses from a Gymnasium space, in the standard library.

Gymnasium is not a dependency of this repository (docs/RL.md, "What is deliberately excluded"), so
this module carries what `LobiqEnv` needs to present the same surface: `shape`, `low`, `high`,
`contains()`, `sample()` and a seed. Wrappers, rendering and a registration table are out of scope.
"""

import math
import random


def _num(x):
    """A finite or infinite float, or None if x is not a number at all."""
    try:
        v = float(x)
    except (TypeError, ValueError):
        return None
    return v if not math.isnan(v) else None


class Space:
    """Base: a name, a shape, contains() and a seeded sample()."""

    shape = ()
    dtype = float
    name = "space"

    def __init__(self, name=None):
        if name:
            self.name = name
        self._rng = random.Random(0)

    def children(self):
        return ()

    def seed(self, seed=None):
        """Seed this space and its members, so the same seed gives the same sample all the way down."""
        self._rng = random.Random(seed)
        for i, child in enumerate(self.children()):
            child.seed(None if seed is None else seed + i + 1)
        return seed

    def contains(self, x):
        raise NotImplementedErro

    def sample(self):
        raise NotImplementedErro

    def __repr__(self):
        return f"{self.name}{self.shape}"


class Box(Space):
    """A scalar or a 1-D array of numbers in [low, high]; `shape=None` accepts any length 1-D."""

    def __init__(self, low=-math.inf, high=math.inf, shape=(), dtype=float, name="box"):
        super().__init__(name)
        self.low, self.high, self.shape, self.dtype = low, high, shape, dtype

    def contains(self, x):
        if self.shape is None:
            if not isinstance(x, (list, tuple)):
                return False
            return all(self._in(v) for v in x)
        if self.shape == ():
            return self._in(x)
        return isinstance(x, (list, tuple)) and len(x) == self.shape[0] and all(self._in(v) for v in x)

    def _in(self, v):
        f = _num(v)
        if f is None or not (self.low <= f <= self.high):
            return False
        return self.dtype is not int or f == int(f)  # an integer box holds whole numbers only

    def sample(self):
        def one():
            lo = self.low if math.isfinite(self.low) else -1e6
            hi = self.high if math.isfinite(self.high) else 1e6
            if self.dtype is int:
                return self._rng.randint(int(lo), int(hi))
            return self._rng.uniform(lo, hi)
        if self.shape is None:
            return [one() for _ in range(4)]
        if self.shape == ():
            return one()
        return [one() for _ in range(self.shape[0])]


class Tuple(Space):
    """A fixed-length tuple of spaces; `allow_none` admits None as "no action" (Gymnasium has no such space)."""

    def __init__(self, spaces, allow_none=False, name="tuple"):
        super().__init__(name)
        self.spaces, self.allow_none, self.shape = list(spaces), allow_none, (len(spaces),)

    def contains(self, x):
        if x is None:
            return self.allow_none
        if not isinstance(x, (list, tuple)) or len(x) != len(self.spaces):
            return False
        return all(s.contains(v) for s, v in zip(self.spaces, x))

    def children(self):
        return self.spaces

    def sample(self):
        return tuple(s.sample() for s in self.spaces)


class Dict(Space):
    """A dictionary of named spaces; every key must be present and nothing else, unless `extra`."""

    def __init__(self, spaces, extra=False, name="dict"):
        super().__init__(name)
        self.spaces, self.extra, self.shape = dict(spaces), extra, None

    def contains(self, x):
        if not isinstance(x, dict):
            return False
        if not self.extra and set(x) != set(self.spaces):
            return False
        return all(s.contains(x[k]) for k, s in self.spaces.items() if k in x)

    def children(self):
        return list(self.spaces.values())

    def sample(self):
        return {k: s.sample() for k, s in self.spaces.items()}
