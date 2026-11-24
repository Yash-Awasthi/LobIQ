# Deprecation

A tool's name and a flag's spelling are a promise to whoever scripted against them, so a removal is
announced before it happens and never arrives in the release that first mentions it.

## Stages

1. Announce. The tool or flag keeps working unchanged. A `CHANGELOG.md` entry and a `STATUS.md` note say
   what will replace it and in which release, and the runtime prints one line on stderr naming the
   replacement.
2. Overlap for one minor release. The old form and the new form both work, and the old form still
   prints the note from the announce stage.
3. Remove at the following minor release. The old tool or flag is gone: an argument that still uses it
   exits 2 with the replacement named, and the `CHANGELOG.md` entry for the removal is written in the
   same commit.

## What does not need this

- The experimental scripts under `scripts/demo`.
- Anything whose header or documentation marks it experimental.
- A removal that only touches unreleased code.

## Formats

On-disk formats are not covered here: they are versioned by major in
[docs/exec/FORMATS.md](exec/FORMATS.md).
