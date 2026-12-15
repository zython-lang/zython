# Results: real programs (tests/corpus) against CPython

Each `NN_*.py` was copied to a temporary directory as `p.py` and run under `python3 p.py` and under `zy build p.py && ./zy-out/program` (`ZY_OPT=Debug`, `tests/corpus/run.sh`); stdout, stderr and the exit code were compared directly. The directory holds 30 programs.

- **OK**: stdout, stderr and exit code match CPython 3.14 exactly.
- **DIFF**: it builds and exits with the same code, but stdout or stderr differs.
- **BUILD**: `zy build` reports a compile error and does not run the program.
- **CRASH**: the compiler panics, or the program builds and exits with a code different from CPython's.

| File | Program | Result |
|---|---|---|
| `01_inventory_cli.py` | Inventory manager: a command-line program with subcommands, a JSON store, | OK |
| `02_calc_interpreter.py` | A small expression language: tokenizer, recursive-descent parser to an AST, | OK |
| `03_log_analyzer.py` | Web server log analysis: generates a deterministic access log, parses it | OK |
| `04_async_pipeline.py` | An asyncio pipeline: producers feed a bounded queue, workers transform | OK |
| `05_bank_unittest.py` | A small banking library and its unittest suite, run with a text runner | OK |
| `06_event_simulation.py` | Discrete-event simulation of a small supermarket: customers arrive, shop, | OK |
| `07_markdown_html.py` | A Markdown-to-HTML converter: headings with ids and a table of contents, | OK |
| `08_csv_etl.py` | An ETL job over CSV: extract rows from several "files" (in memory), clean | OK |
| `09_grid_game.py` | Grid algorithms of a small game: maze generation (randomized DFS with a | OK |
| `10_http_api.py` | A JSON API served with http.server in a background thread and exercised | OK |
| `11_text_adventure.py` | A text adventure engine: rooms and exits, items with inheritance and | OK |
| `12_solvers.py` | Constraint solvers: a sudoku solver with constraint propagation and | OK |
| `13_text_algorithms.py` | String algorithms: Huffman coding (encode/decode with a bit buffer), edit | OK |
| `14_plugin_system.py` | A plugin and event system: plugins register themselves through | OK |
| `15_number_theory.py` | Number theory with Python's arbitrary-precision integers: a segmented | OK |
| `16_exact_linear_algebra.py` | Exact linear algebra with fractions.Fraction: a Matrix class with | OK |
| `17_threads_pool.py` | Threads: a producer/consumer with queue.Queue and sentinels, a thread | OK |
| `18_mini_sql.py` | A tiny SQL engine over in-memory tables: a tokenizer, a parser for | OK |
| `19_stream_pipeline.py` | Stream processing with generators and itertools: a sensor feed is | OK |
| `20_file_sync.py` | A directory synchronizer, the kind of system script people write: it | OK |
| `21_report_templates.py` | Invoices and reports from templates: string.Template with safe | OK |
| `22_chess_perft.py` | A chess move generator on a 0x88 board: pseudo-legal moves for every | OK |
| `23_geometry.py` | 2-D geometry: an immutable Vector with operators, an abstract Shape | OK |
| `24_json_parser.py` | A JSON parser and serializer written by hand, checked against the json | OK |
| `25_regex_toolkit.py` | Regular expressions in real use: validating form input, extracting | OK |
| `26_micro_framework.py` | A micro web framework exercised through a test client (no sockets): | OK |
| `27_scheduler_dates.py` | Scheduling with datetime: recurring events (daily, weekly on given days, | OK |
| `28_oop_mixins.py` | Object-oriented design with cooperative multiple inheritance: mixins for | OK |
| `29_binary_archive.py` | A binary archive format built with struct: a header, an index of entries | OK |
| `30_spreadsheet.py` | A spreadsheet engine: cells hold numbers, text or formulas (=A1+B2*2, | OK |

**30 programs: 30 OK, 0 DIFF, 0 BUILD, 0 CRASH.**
