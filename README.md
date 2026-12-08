# ecdysis

Evaluates calc rows again from a recorded evaluation, taking it for granted that the REPL may die. A REPL can die in the middle of a
row: a segfault in C code called through it ends the whole REPL. When that happens, the row becomes `died` with the signal, a new REPL is
started, and the rows left go on. The output is calc rows in the shape of [Xipe Totec](https://github.com/Crux-xurC/xipe_totec)'s
Book.

It is one of the tools before [Chicomecoatl](https://github.com/Crux-xurC/chicomecoatl), whose `come leveling` adds its rows to the
table.

## Use

```
nix develop
mix escript.build
ecdysis <record.jsonl> [--max-restarts N] [--output-bytes N]     # one JSON object a line on standard output
```

## What it reads

ecdysis reads a record that Xipe Totec keeps when an evaluation is asked with `record` (`xipe eval --record`): one JSON Lines file per
pass, listed by `xipe do record/list` and taken away by `xipe do record/discard`. The temporary directories the REPL was started from are
kept with it, so ecdysis can start the REPL again as `launch` says. The format is decided
and kept in Xipe Totec — [xipe_totec](https://github.com/Crux-xurC/xipe_totec), `document/verification/lib-repl-sender_record.exs.md`.
That record (D-eval-record) also says why the record exists and what was not chosen. ecdysis reads format `1`:

| `type` | Fields ecdysis uses |
|---|---|
| `pass` | `format` |
| `entry` | `call`, `code`, `refs`, `timeout_ms`: every row planned, including the rows never written to the REPL |
| `launch` | `argv`, `cwd`, `env`, `message` (`ready_pattern`, `ready_probe`, `exit_input`, `restart_after_timeout`). `env` has the record's mark `XIPE_TOTEC_RECORD`, so the REPLs ecdysis starts, and what they leave running, are found and ended by `record/discard` too |
| `exit` | `session`, `status`, `signal` |
| `kill`, `interrupt` | `session` |
| `send`, `output` | `session`, `text`: what the session printed after its last write, for a row that died |
| `result` | `call`, `outcome`, `session_gen`; `result`, `result_type`, `repr`, `compare`, `bin`; `error`; `ref` |
| `cancelled` | a stopped evaluation is not read |
| `end` | a record without it was cut short, and is not read |

Apart from the record, ecdysis relies only on the markers the REPL prints (`XT_READY`, `XT_BEGIN_<id>` … `XT_END_<id>`,
`XT_ERROR_<id>`). They are the same in every language.

## What it does

1. A row whose `result` is in the record is taken as it is (`source` `record`)
2. Xipe Totec records a death as a hang, `session_hung` (at once, without killing anything). ecdysis therefore looks for an `exit` of
   that session that comes before any `kill` or `interrupt` of it, which means the REPL ended by itself. In that case the row becomes
   `died`. A `session_hung` row whose session was killed first really hung, and stays as it is
3. ecdysis evaluates the rows Xipe Totec never evaluated (`aborted`) itself (`source` `ecdysis`). It starts a REPL as `launch` says,
   waits for it to be ready, and writes each row's `code`:
   - If a row refers to a row (`refs`) whose variable `xt_<id>` is not in this REPL, ecdysis writes that row's `code` again first. The
     functions are taken as referentially transparent, as Xipe Totec does
   - When the REPL dies, the row is `died` and a new REPL is started for the next row
   - When a row runs past its deadline (`timeout_ms` + 2 s), the REPL is killed, the row is `session_hung`, and the same happens. After
     `--max-restarts` (default 3) such restarts, the rows left are `not_evaluated` (`max_restarts`)
   - A REPL that does not start makes the rows left `not_evaluated` at once (`boot_failed`), without counting restarts: it would not
     start for the next row either. So ecdysis never goes round on one place
   - After a `timeout` in a REPL whose launch says `restart_after_timeout`, a new REPL is started, as Xipe Totec does
4. Rows left out before the pass (`result` `skipped`, no `entry`) come last, from the record

The REPL is an OS process in its own process group (erlexec), monitored by ecdysis, so its death is seen the moment it happens. When it
ends, everything it started goes with it: its process group, and -- when the machine has systemd's user instance -- its own systemd scope,
which also holds the processes that left the group (`setsid`, daemons, a cleared environment), as Xipe Totec does (D-repl-scope).
`ECDYSIS_SCOPE=off` runs it in its process group only. The restart is not a supervisor's, which would start the same work again: the row the REPL died
on is not tried again.

## What it writes

One line per row, the rows planned first in the order of the plan, under the Book's names:

| Row | Fields |
|---|---|
| a value | `state` `ok`, `result`, `result_type`, `repr`, `compare`, `bin`, `session` |
| an error | `state` `eval_error`, `error` (`timeout`, `max_heap`, `session_hung`, or the exception's text), `session` |
| the REPL died | `state` `eval_error`, `error` (`the REPL died: SIGSEGV`), `died` (`status`, `signal`, `output`, `truncated`, and `omitted_bytes` when truncated) |
| not evaluated | `skipped` (the row it refers to, which was not `ok`; `why` when that row was lost while it was written again), or `not_evaluated` (`reason`: `boot_failed` or `max_restarts`, and `text`) |

Every line also has `type` `call`, `id`, and `source` (`record` or `ecdysis`). `session` is the record's `session_gen` or `ecdysis/<n>`.
The word is `died`, not `crash`: Xipe Totec uses `crash` for an exception the row raised.

`died`'s `output` is what the REPL printed after the row was written: its last words, such as a sanitizer's report. Over 4 KB
(`--output-bytes`), its beginning and its end are kept, 2 KB each, because a report says what happened first and how it ended last; the
bytes between are marked in the text (`[… N bytes left out …]`) and counted in `omitted_bytes`, and the whole is in the record. ecdysis
does not read it: whether it is a sanitizer's report is for whoever reads the rows.

## Tests

```
mix test
```

The tests use hand-written records and a fake REPL (`test/fake_repl.sh`): a shell script that prints the markers and can die by
SIGSEGV, hang, or fail on command. Xipe Totec is not needed.
