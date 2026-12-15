# Feature probes

One small deterministic Python program per row of `docs/features.md` whose
Zython column is Yes or Partial. Each file `NN_topic.py` exercises that feature
with several cases and prints the results, so CPython and Zython output can be
compared. `featpkg/` is the package used by `54_modules_packages.py`.

Run one program (compares CPython against `zy run`, prints `OK` or `DIFF` plus
the diff):

    bash .work/probes/chk.sh $PWD/tests/features/02_match.py zig-out/bin/zy 20

Run them one at a time, never in parallel. `RESULTS.md` records the latest
outcome of every program.
