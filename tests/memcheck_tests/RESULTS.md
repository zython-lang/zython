# `--memcheck` on real programs

`zy run --memcheck` builds each program twice with `-OReleaseSafe` (explicit frees disabled; freed memory filled with `0xAA` and never reused), runs both with the same arguments and input, and compares stdout, stderr and the exit code. A difference would mean that the program read memory the compiler had freed.

Command for every program, one run per `flock`, standard input from `/dev/null`:

```
flock /tmp/zython-build.lock timeout 1800 bash -c 'ulimit -v 8000000; zig-out/bin/zy run --memcheck main.zy'
```

## Result

| Program | Exit code | Seconds | Verdict |
|---|---|---|---|
| `tests/mem_tests/01_list_loop.zy` | 0 | 26 | memcheck: ok |
| `tests/mem_tests/02_string_loop.zy` | 0 | 37 | memcheck: ok |
| `tests/mem_tests/03_fstring_loop.zy` | 0 | 28 | memcheck: ok |
| `tests/mem_tests/04_dict_set_loop.zy` | 0 | 31 | memcheck: ok |
| `tests/mem_tests/05_alias_list.zy` | 0 | 31 | memcheck: ok |
| `tests/mem_tests/06_alias_str.zy` | 0 | 28 | memcheck: ok |
| `tests/mem_tests/07_param_escape.zy` | 0 | 28 | memcheck: ok |
| `tests/mem_tests/08_fn_local.zy` | 0 | 30 | memcheck: ok |
| `tests/mem_tests/09_owned_fields.zy` | 0 | 26 | memcheck: ok |
| `tests/mem_tests/10_str_escapes.zy` | 0 | 29 | memcheck: ok |
| `tests/perf_tests/16_strrepr.zy` | 0 | 37 | memcheck: ok |
| `tests/perf_tests/25_wordcount.zy` | 0 | 41 | memcheck: ok |
| `tests/perf_tests/26_csv.zy` | 0 | 33 | memcheck: ok |
| `tests/perf_tests/27_format.zy` | 0 | 45 | memcheck: ok |
| `tests/perf_tests/36_strings.zy` | 0 | 30 | memcheck: ok |
| `tests/perf_tests/40_sets.zy` | 0 | 39 | memcheck: ok |
| `tests/perf_tests/60_json.zy` | 0 | 38 | memcheck: ok |
| `tests/perf_tests/70_comp_str.zy` | 0 | 31 | memcheck: ok |
| `tests/perf_tests/73_fstring_modulo.zy` | 0 | 29 | memcheck: ok |
| `tests/perf_tests/79_str_count.zy` | 0 | 46 | memcheck: ok |
| `tests/perf_tests/88_bucles_listas.zy` | 0 | 35 | memcheck: ok |
| `tests/perf_tests/94_del_cortes.zy` | 0 | 28 | memcheck: ok |
| `tests/perf_tests/126_formato_numeros.zy` | 0 | 36 | memcheck: ok |
| `tests/perf_tests/129_listas_en_bucles.zy` | 0 | 31 | memcheck: ok |
| `tests/perf_tests/131_str_metodos.zy` | 0 | 43 | memcheck: ok |
| `tests/perf_tests/133_repr_set_json_dir.zy` | 0 | 48 | memcheck: ok |
| `tests/perf_tests/139_collections.zy` | 0 | 48 | memcheck: ok |
| `tests/perf_tests/115_corte_sin_copia.zy` | 0 | 39 | memcheck: ok |
| `tests/perf_tests/138_defaults_mutables.zy` | 0 | 30 | memcheck: ok |
| `tests/perf_tests/39_inventory.zy` | 0 | 47 | memcheck: ok |

**30 programs: 30 `memcheck: ok`, 0 differences.**

The 10 `tests/mem_tests` and 20 `tests/perf_tests` chosen by name for their work with `str`, `list` and `dict` (`16_strrepr`, `25_wordcount`, `26_csv`, `27_format`, `36_strings`, `40_sets`, `60_json`, `70_comp_str`, `73_fstring_modulo`, `79_str_count`, `88_bucles_listas`, `94_del_cortes`, `126_formato_numeros`, `129_listas_en_bucles`, `131_str_metodos`, `133_repr_set_json_dir`, `139_collections`, `115_corte_sin_copia`, `138_defaults_mutables`, `39_inventory`).

No program printed anything different when freed memory was poisoned, so there is no reproduction to report.

### The poisoned build does free memory

An `ok` only means something if the poisoned build frees. For `tests/mem_tests/02_string_loop.zy`, a copy of the generated program (mode 2) was given a counter in the branch that fills a freed slot: it filled more than 140,000 blocks (a print every 20,000: #1, #20000, ... #140000, 16 bytes each) and its output was unchanged. So the programs exercise the poisoned path heavily and none of them reads what it freed.

## The intermittent failure of `01_containers_loops`

The first run of `tests/memcheck_tests/run.sh` printed `### FAIL 01_containers_loops` with an empty `err.txt` (so no `memcheck: ok` and no message), and later runs passed. Attempts to make it fail again:

| Attempt | Result |
|---|---|
| 10 consecutive `zy run --memcheck` of 01, one `flock` each, `ulimit -v 8000000` | 10 of 10 `memcheck: ok` |
| Cold caches (`ZY_CACHE_DIR`, `ZIG_GLOBAL_CACHE_DIR`, `ZIG_LOCAL_CACHE_DIR` empty), `ulimit -v 8000000` | `memcheck: ok` (35 s) |
| The first script's shape (whole script inside one `flock`, outer `ulimit -v 16000000`, no `flock` per run) | `memcheck: ok` |
| `ulimit -v 600000` (too little memory for the compiler) | exit 1, the compiler's `OutOfMemory` text on stderr |
| Kernel log since midnight (`journalctl -k`) | no OOM kill recorded today |

It did not happen again, so the cause is not established. What the code shows: the empty stderr means that the compiler child run by `--memcheck` ended without writing anything (a signal, for example the host's OOM killer while other workers were building) or that `zy` itself was interrupted: when a child build fails, the tool printed the child's stderr and exited with 1, and an empty stderr printed nothing. That silent case is what made the failure impossible to diagnose; the tool now prints `error: --memcheck: the build with <mode> failed (<termination>)` first, with the exit code or signal, so a repeat will say why.

## Change to the tool

`src/cli/mod.zig`: `runMemcheck` reports which of the two builds failed and how it ended (exit code or signal) before the child's output.
