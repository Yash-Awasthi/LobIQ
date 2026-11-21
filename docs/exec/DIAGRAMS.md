# Diagrams

One diagram per subsystem, read from the source rather than drawn by hand:

| Subsystem | Diagram | Drawn from |
|---|---|---|
| Book | [book.svg](../diagrams/book.svg) | every header in `src/book/`, the declarations it makes, the includes between them |
| OMS | [oms.svg](../diagrams/oms.svg) | `src/exec/oms.hpp` and the first-party headers it includes |
| SimVenue | [simvenue.svg](../diagrams/simvenue.svg) | `src/exec/sim_venue.hpp` and the first-party headers it includes |
| Studio | [studio.svg](../diagrams/studio.svg) | `studio/` runtime files: imports, asset tags, quoted file names, globals used across scripts |

Regenerate and check:

```bash
scripts/diagrams.sh --write        # rewrite docs/diagrams/*.svg
scripts/diagrams.sh --check        # what CI runs: fail on a stale or missing diagram
```

The check is the point. A hand-drawn box diagram is a picture of what someone remembered; these are
re-read from the tree on every run, so a new declaration appears in its box and a moved include moves
its arrow, and a diagram left behind fails the gate instead of quietly misleading the reader. A file
added outside the four selections is not drawn, which is a decision about scope, not a fact about the
folder; the alternative — drawing everything — was rejected because a picture with every header in it
answers no question a reader has.

What the pictures deliberately leave out: function bodies, template parameters, and the stdlib. A box
lists the declarations a translation unit offers, truncated at six with a `+N more` line so that a
large struct list does not become the whole picture. Blue is a file in the subsystem, dashed grey is a
first-party header it borrows from elsewhere in `src/`.

Naming a subsystem at the top of this page is the commitment; the diagram below it is the evidence that
the name still means something.
