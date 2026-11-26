"""Three baseline policies for `LobiqEnv`, and the inventory cap they share.

They exist so an episode's reward is readable before any learning: a random quote, a time-weighted
quote and a quote at a participation rate of the touch. Nothing here learns; each policy is a
schedule, and `rl/record_episode.py` puts one of them on disk with its rewards.

    from baselines import make
    policy = make("twap", size=100)     # random, twap, pov
    action = policy.act(obs)            # (bid_offset, ask_offset, size), or None for flat
"""

import random


class Policy:
    """Base: an inventory cap, a seed, and an action from an observation."""

    name = "policy"

    def __init__(self, max_inventory=500):
        self.max_inventory = int(max_inventory)
        self._rng = random.Random(0)

    def reset(self, seed=None):
        self._rng = random.Random(seed)
        return seed

    def act(self, obs):
        raise NotImplementedError

    def sides(self, obs):
        """Which sides may still be quoted: joining a side at the cap only grows the position."""
        inv = float(obs["inventory"])
        return (inv < self.max_inventory, inv > -self.max_inventory)  # (bid allowed, ask allowed)

    def quote(self, obs, bid_offset, ask_offset, size):
        bid_ok, ask_ok = self.sides(obs)
        size = max(1, min(int(size), 1_000_000))
        if not bid_ok and not ask_ok:
            return None
        return (bid_offset if bid_ok else -1, ask_offset if ask_ok else -1, size)

    def __repr__(self):
        return f"{self.name}(max_inventory={self.max_inventory})"


class RandomPolicy(Policy):
    """A uniform quote behind the touch: offsets 0-2 ticks, size 1 to `max_size` shares."""

    name = "random"

    def __init__(self, max_size=100, max_offset=2, **kw):
        super().__init__(**kw)
        self.max_size, self.max_offset = int(max_size), int(max_offset)

    def act(self, obs):
        off = lambda: self._rng.randint(0, self.max_offset)
        return self.quote(obs, off(), off(), self._rng.randint(1, self.max_size))


class TwapPolicy(Policy):
    """The time-weighted baseline: the same quote, `size` shares, on both sides, every step."""

    name = "twap"

    def __init__(self, size=100, **kw):
        super().__init__(**kw)
        self.size = int(size)

    def act(self, obs):
        return self.quote(obs, 0, 0, self.size)


class PovPolicy(Policy):
    """Participation of the touch: quote `participation` of the thinner side's resting size.

    The observation carries the shares at the best bid and ask and not the day's traded volume, so
    this is participation of what a quoting policy can see, stated as such in docs/RL.md.
    """

    name = "pov"

    def __init__(self, participation=0.1, max_size=500, **kw):
        super().__init__(**kw)
        self.participation, self.max_size = float(participation), int(max_size)

    def act(self, obs):
        touch = min(float(obs["bid_qty"]), float(obs["ask_qty"]))
        return self.quote(obs, 0, 0, min(self.max_size, round(self.participation * touch) or 1))


def make(name, **kw):
    """The policy named `name`; an unknown name is an error, not a default."""
    for cls in (RandomPolicy, TwapPolicy, PovPolicy):
        if cls.name == name:
            return cls(**kw)
    raise ValueError(f"unknown policy {name!r}: expected one of random, twap, pov")
