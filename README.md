# Ebb

TidalCycles-style live coding for Elixir. You write rhythmic patterns, mostly in
mini-notation, in `iex`. Ebb schedules them on its own clock and sends them
to [SuperDirt](https://github.com/musikinformatik/SuperDirt) as timestamped OSC
messages.

The pattern engine follows [Strudel](https://codeberg.org/uzu/strudel)
(`packages/pattern` and `packages/mini`). It is checked against real Strudel
output (see [Testing](#testing)). It is pure Elixir with no dependencies: no
Python, and no external OSC or parser library.

## Quick start

1. Install [SuperCollider](https://supercollider.github.io) and the SuperDirt
   quark (`Quarks.install("SuperDirt")` in SuperCollider, once).
2. Run `iex -S mix` in this folder. Ebb boots SuperCollider and SuperDirt
   for you (see below), `.iex.exs` runs `use Ebb`, and the prompt appears
   once SuperDirt is ready.

```elixir
d1 s("bd*2 [~ sd] bd sd")
d2 s("hh*8") |> gain("0.6 0.9") |> every(4, fast: 2)
d3 note("<c e g b>*2") |> s("superpiano") |> off(0.125, add: 12)
setcps 0.6
hush()
```

## Live-coding API

Everything comes from `use Ebb`.

| You type | It does |
|---|---|
| `d1 pattern` | plays in slot `d1` (`d1` to `d16`), replacing what was there |
| `d1 "bd sd"` | a bare string plays as sounds, same as `s("bd sd")` |
| `pattern \|> d1` | the pipe ends in a slot |
| `:d1 \|> play(pattern)` | the same, with the slot name first |
| `p :drums, pattern` | plays in a slot with any name |
| `d1 do ... end` | one layer per line, stacked (see below) |
| `d1 silence()` / `stop :d1` | silences one slot |
| `hush()` | silences everything |
| `unhush()` | brings back what the last `hush()` stopped (slots played since keep their new pattern) |
| `cps 0.5` / `setcps 0.5` / `setbpm 120` | sets the tempo (bpm counts 4 beats per cycle, or pass a second argument); `cps()` reads it |
| `once pattern` | plays cycle 0 of the pattern once, starting now |
| `solo :d1` / `unsolo()` | plays only some slots |
| `mute :d1` / `unmute :d1` | silences a slot but keeps its pattern (`:all` for every slot) |
| `mix :d1, level: 0.8` | sets a slot's mixer strip (see [Mixer](#mixer)) |
| `now()` | returns the current cycle |

```elixir
d1 do
  s("bd*4")
  s("~ cp") |> every(3, :rev)
  s("hh*8") |> gain(0.7) |> jux(:rev)
end
```

If a pattern fails to parse or query, `d1` prints one line, returns `:error`, and
the old pattern keeps playing, so a typo mid-set doesn't cause silence. Parse
errors show the column and mark the spot with `‸`:

```
ebb: :d2 not changed: mini: expected ")" but the pattern ended at column 7: bd(3,8‸
```

If a pattern passes that check but fails later while it plays (say only on
cycle 12; a raise, `throw` or `exit` all count), the clock logs the error and puts that slot back on its previous
pattern, for the same stretch of time, so only the broken slot changes and it
keeps sounding. Each slot remembers its last 8 patterns; with none left, the
slot stops. Other slots are never touched. `stop` clears that slot's history;
`hush` keeps it for `unhush`.

```
ebb: :d1 failed: boom; back to its previous pattern
```

Every tick runs each slot's query in its own short-lived process, all in
parallel, with a time limit (40 ms) and a memory limit (about 200 MB). A
pattern that hangs or explodes, say `"bd*100000000"` or an endless loop in a
custom function, only costs its own slot: it is killed and handled like any
other failure, so it falls back to its previous pattern, and the other slots
keep their timing. `d1` checks cycle 0 the same way, giving up after 1 s, so
a hanging pattern can't freeze the shell either.

```
ebb: :d2 failed: took longer than 40 ms to compute; is the pattern too heavy?; back to its previous pattern
```

The slots live in a small `Ebb.Slots` process next to the clock. If the clock
process dies anyway, its supervisor restarts it and it carries on with the
same patterns, history, solo, mixer, tempo and phase (`ebb: clock restarted; still
playing [:d1, :d2]`).

If the clock itself stalls (the laptop sleeps, the machine is overloaded), it
does not catch up by sending everything it missed at once: it logs
`ebb: clock fell behind by 4.8 s; skipped the missed events` and carries on
from now.

Some mistakes would otherwise make no sound and no message, so Ebb names them:

- **A misspelled control** such as `control(:gian, 1)` or `|> set(%{gian: 1})` is
  ignored by SuperDirt. The clock logs it once per slot, but only when a known
  control is close, so custom synth parameters stay quiet. Playing the slot
  again clears the list.

  ```
  ebb: :d1 warning: unknown control :gian (did you mean :gain?)
  ```

  Misspelled control *functions* (`|> gian(1)`) and `~m"..."gian` already fail
  when the line compiles.
- **Controls inside `s`, `n` or `note`**, as in `s("hh*8" |> gain(0.8))`, are
  rejected with `s(...) got a control map %{gain: 0.8} instead of sound names;
  check the parentheses`.
- **A non-number** given to `fast`, `slow`, `ply` and the like is rejected with
  `expected a number, got "x"`.

### Write less

- **Strings are mini-notation** wherever a pattern is expected, arguments
  included: `fast("<1 2 4>")`, `euclid("<3 5>", 8)`, `gain("0.5 1")`.
- **Transforms take shorthands.** These are all the same:
  `every(3, &fast(&1, 2))`, `every(3, {:fast, 2})`, `every(3, fast: 2)`. Atoms
  name one-argument functions, as in `every(4, :rev)`. A keyword list applies
  left to right: `off(0.25, add: 12, gain: 0.8)`.
- **The `~m` sigil** checks the mini-notation when the line compiles. Its
  modifier names a control: `~m"bd*2 sd"s` is `s("bd*2 sd")`, `~m"c e g"note`
  is `note("c e g")`, and `~m"0.5 1"gain` is `gain("0.5 1")`.
- **Shift operators** from Tidal: `0.25 ~> pat` plays later and `0.25 <~ pat`
  plays earlier.
- **Pipe everything.** Pattern-first arguments read left to right. A string
  can go first, as in `"bd*2 [sn cp]" |> s() |> fast(2) |> every(3, :rev) |> d1`.
  (Elixir needs the `()` on `s()` in a pipe.)
- **Controls chain** with structure from the left:
  `s("bd sd") |> n("<0 3>") |> lpf(800) |> room(0.3)`.

## OSC control (Tidal's protocol)

Ebb listens on UDP `127.0.0.1:6010`, Tidal's control port, for the messages
Tidal's own stream understands (`Sound.Tidal.Stream.Listen`). Controllers
that already drive Tidal, such as TouchOSC, Open Stage Control, Max or Pd,
drive Ebb as they are.

| Message | Does |
|---|---|
| `/ctrl name value` | sets an external control, read with `cf("name", default)`, `ci`, `cs` or `cp` |
| `/mute id`, `/unmute id`, `/muteAll`, `/unmuteAll` | mutes slots; they keep their patterns |
| `/solo id`, `/unsolo id`, `/unsoloAll` | solos slots |
| `/silence id`, `/hush` | stops a slot, or everything |
| `/setcps x`, `/setbpm x` | sets the tempo |
| `/setCycle x`, `/resetCycles` | jumps the cycle count |
| `/nudgeAll seconds` | shifts every event in time |

Ids follow Tidal: `1` (or `"1"`, or `"d1"`) is `d1`, and any other name
matches a slot played with `p(name, ...)`.

```elixir
d1 s("bd*4") |> lpf(cf("knob", 0.5) |> mul(4000))   # a fader on /ctrl knob
d2 s(cp("beat"))      # /ctrl beat "hh*2 [~ cp]" swaps the rhythm
```

`cf`, `ci`, `cs` and `cp` are Tidal's `cF`, `cI`, `cS` and `cP`, with the name
first. A string sent with `/ctrl` is read as mini-notation, so a controller
can send whole rhythms. These messages only control playback; they never run
code. Set `ctrl_port` or `ctrl_host` in `config/config.exs`, or
`ctrl_listen: false` to turn the listener off. If the port is taken (Tidal is
running, say), Ebb logs it and carries on without listening.

## Pattern server (other languages)

`Ebb.Server` listens on TCP `127.0.0.1:6013` for patterns from other
languages, one JSON object per line. A pattern is a tree of calls, built
only from Ebb's pattern functions; no code is evaluated.

```
> {"id": 1, "op": "play", "slot": "d1", "pattern": ["every", 4, ["fast", 2], ["s", "bd*2 [~ sd]"]]}
< {"id": 1, "ok": true}
> {"id": 2, "op": "play", "slot": "d1", "pattern": ["fsat", 2, "hh*8"]}
< {"id": 2, "error": "tree: unknown function \"fsat\" (did you mean fast?)"}
```

Errors come back to the client, and the slot keeps its old pattern. Later
failures are pushed as events. The server also takes `once`, `stop`,
`hush`, `unhush`, `mute`, `solo`, `mix`, `setcps` and `query`, which returns the
events as JSON without playing them. A clock restart doesn't drop clients.
The full format is in [docs/protocol.md](docs/protocol.md). Set
`server_listen: false` to turn it off; to listen beyond loopback, set
`server_host` and `server_token`.

## Playing from an editor (no prompt)

`bin/ebb` runs Ebb without an `iex` prompt. It keeps playing whether or not
an editor is connected; Ctrl+C or a TERM signal stops it, and SuperDirt with
it. `bin/ebb-eval` sends it Elixir code on stdin and prints one line of JSON:

```sh
bin/ebb
echo 'd1 s("bd*2 sd")' | bin/ebb-eval --source set.exs --line 6 --gen 3
```

```json
{"ok": true, "slots": ["d1"], "value": ":ok", "output": "", "gen": 3, "error": null, "errors": []}
```

- All options are optional. `--source` names the code in error messages,
  `--line` is the 0-based line the code starts on, and `--gen` is a number
  of your own, returned in the reply.
- Every reply has all of these fields. Plink's `plink --listen` replies the
  same way, and
  [its docs](https://github.com/kwayebopp/plink/blob/main/docs/listen.md#evaluating)
  describe the fields for both projects. For `p` and `once`, the line of an
  error is where their statement starts.
- A pattern that is rejected (its slot keeps the old one) doesn't stop the
  code after it. Any other error does.
- It exits 0 if the code worked and 1 if it failed. It exits 2, with a
  message on stderr and no JSON, if Ebb could not be reached or the options
  are wrong.
- Variables and imports last from one evaluation to the next, as in `iex`.
  Code still running after 10 seconds is stopped.
- To see patterns that fail on a later cycle, stay connected to the pattern
  server, which sends each failure as a line of JSON: `nc 127.0.0.1 6013`
  (see [events](docs/protocol.md#events)).

- To outline words as they sound, evaluate with `--gen` and ask the pattern
  server for [highlights](docs/protocol.md#highlights).

The node is `ebb@127.0.0.1`; set `EBB_NODE` for both scripts to change it. It
accepts connections from this machine only, from programs that can read your
`~/.erlang.cookie`. Inside a node you can call `eval_source/4` directly.

To play with other Elixir libraries, or with your own modules and config, make
a Mix project that depends on Ebb and run `bin/ebb` in its folder:

```elixir
# mix.exs of your project
defp deps, do: [{:ebb, path: "/path/to/ebb"}]
```

```sh
ln -s /path/to/ebb/bin/ebb /path/to/ebb/bin/ebb-eval ~/.local/bin/   # once; any folder on your PATH
cd ~/my-set && ebb
```

TeX has an `ebb` command too. If `command -v ebb` shows that one, link Ebb under
another name, such as `~/.local/bin/ebb-live`.

In any other folder, `ebb` starts from its own. Scripts can name the project
with `EBB_PROJECT=~/my-set` instead. `ebb-eval` works the same from anywhere. Ebb's own `config/config.exs` isn't read then;
put `config :ebb, ...` in your project to change a setting. Code in your
project can send events to connected editors with `Ebb.emit/1`
(see [events](docs/protocol.md#events)).

## Mini-notation

| Syntax | Meaning |
|---|---|
| `a b c` | a sequence; the steps share the cycle |
| `[a b]` | a sub-sequence that fits in one step |
| `<a b>` | one step per cycle, in turn |
| `a, b` | a stack (also inside `[]`, `<>`, `{}`) |
| `a \| b` | a random choice each cycle |
| `a b . c d` | grouping, the same as `[a b] [c d]` |
| `{a b c, d e}` | a polymeter; `{a b c}%4` sets the steps per cycle |
| `~` or `-` | a rest |
| `a*2`, `a/2` | faster or slower; the factor can be a pattern, as in `a*<2 3>` |
| `a!3`, `a !` | replicate |
| `a@3`, `a _ _` | weight (elongate) |
| `a?`, `a?0.3` | degrade (randomly drop) |
| `a(3,8,2)` | a euclidean rhythm (pulses, steps, rotation); `a(4)` segments |
| `bd:3` | tail: makes `["bd", 3]`, which `s` reads as `s: "bd", n: 3` |
| `0..3` | a range: `0 1 2 3` |
| `^a b` | marks this sequence as the step-count source |

There is one deliberate difference from Strudel. Strudel reads `0..3` as one
word, because `.` can be part of a word there. Ebb treats `..` as a range
anywhere.

## SuperCollider and SuperDirt

With the default `superdirt: :auto`, starting the app runs `sclang` and waits
until SuperDirt is listening and scsynth has finished loading the samples.
SuperDirt says it is listening before the samples are in memory (unless
`startup.scd` calls `s.sync`), so Ebb also sends scsynth `/sync` and waits
for `/synced`. Quitting stops sclang and scsynth again.

- **Your `startup.scd` is respected.** sclang always runs it. If it mentions
  SuperDirt, Ebb assumes it starts SuperDirt (with your audio device and
  samples) and only waits. Otherwise Ebb runs `priv/superdirt/boot.scd`, a
  default setup. Set `superdirt_script:` to use your own file instead.
- **An existing SuperDirt is reused.** If something already listens on UDP
  57120, for example SuperDirt you started in the SuperCollider IDE, Ebb
  boots nothing and sends there.
- **No leftovers.** sclang runs under `priv/superdirt/run.sh`, which kills
  sclang and scsynth as soon as the Erlang VM goes away, however it exits:
  `System.stop()`, Ctrl+C twice, a crash or `kill -9`.
- **sclang warnings show up in iex.** Missing samples, "late" messages and
  errors appear as log warnings. `Ebb.SuperDirt.log(50)` shows the last
  lines sclang printed, and `Ebb.SuperDirt.status()` returns `:ready`,
  `:booting`, `:loading` or `:not_managed`.

| Config (`config/config.exs`) | Default | |
|---|---|---|
| `superdirt` | `:auto` (`false` in test) | `false` leaves SuperDirt to you |
| `sclang` | on `PATH`, else the macOS app bundle | path to `sclang` |
| `superdirt_script` | none | a `.scd` file to run instead |
| `superdirt_timeout` | `60` | seconds to wait before giving up on the prompt (it keeps waiting in the background) |

Booting takes about 15 to 30 seconds, mostly loading samples.

### Mixer

Each slot has a mixer strip, which changes its events on the way to SuperDirt:

```elixir
mix :d1, level: 0.8, filter: -0.4   # only the keys given change
mix :d1, reverb: 0.3, delay: 0.2
mix :d1                             # returns the strip
mix :d1, reset: true                # back to the defaults
```

| Key | Range | Default | Does |
|---|---|---|---|
| `level` | 0 to 1.5 | 1 | multiplies `gain`; 0 is silent |
| `filter` | -1 to 1 | 0 | below 0 takes away highs, above 0 lows, in place of the pattern's `djf` |
| `reverb` | 0 to 1 | 0 | adds to `room` |
| `delay` | 0 to 1 | 0 | adds to `delay`, at 3/16 of a cycle unless the pattern sets `delaytime` |

- A strip belongs to the slot, not to its pattern. Set it before the slot plays
  if you like; it stays through new patterns, `mute`, `solo` and `hush`.
- It changes the next notes, not the ones already sounding.
- SuperDirt raises `gain` to the 4th power, so 1.5 is about 5 times as loud
  as 1 (14 dB).
- `reverb` and `delay` belong to an orbit in SuperDirt. Slots that share one,
  such as `d1` and the named slots, change each other's.
- `filter` needs SuperDirt's extra effects, which need sc3-plugins. That filter
  also takes away what is above 10 kHz at any setting but 0.

Editors can draw a mixer from the pattern server's
[`mix` events](docs/protocol.md#mixer).

### Orbits

As in Tidal, `d1` to `d12` each play on a SuperDirt orbit of their own: `d1` on
0, `d2` on 1, up to `d12` on 11. SuperDirt has one
`room`, `delay` and other global effects per orbit, so one slot's reverb leaves
the others alone. `cut` groups work within an orbit too, so they don't reach
across slots.

A pattern's own `orbit` wins: put slots that should share effects or `cut`
groups on the same one, such as `d2 s("hh*8") |> orbit(0)`. `d13` to
`d16`, slots with other names and `once` play on orbit 0, along with `d1`.

### Troubleshooting

- **No sound.** Check what holds the ports: `lsof -nP -iUDP:57120 -iUDP:57110`.
  A leftover `sclang` on 57120 makes Ebb reuse it, and a leftover `scsynth` on
  57110 stops a new server from booting. Quit them and start again.
  SuperCollider plays through the default output unless `startup.scd` names a
  device (`s.options.outDevice`).
- **"late" warnings.** SuperCollider got the event after its play time.
  - A few small ones: raise `latency` in `config/config.exs` (to 0.3, say).
  - Bursts of up to several seconds: SuperCollider itself is stalling,
    usually because the machine is short of memory or CPU, and samples paged
    out to swap are slow to read back. Quit large apps, or load fewer sample
    folders in `startup.scd`.
- **"Buffer UGen: no buffer data".** A sample played before it had loaded.
  Ebb waits for `/synced` when it boots SuperDirt, so this only happens with a
  SuperDirt you started yourself: add `s.sync;` after `loadSoundFiles`.
- **Slow boot.** Loading samples takes most of the time, and on macOS
  Spotlight indexing the sample folders adds load. A folder whose name ends in
  `.noindex` is skipped by Spotlight; a symlink at the old path keeps SuperDirt
  working.

## Pattern library

All of these live in `Ebb.Pattern`. They take the pattern first, so they
chain with `|>`. Most arguments accept patterns.

- **Constructors:** `pure`, `silence`, `gap`, `fastcat`/`seq`/`sequence`,
  `slowcat`/`cat`, `stack`, `stepcat`/`timecat`, `polymeter`, `run`, `rand_cat`
- **Time:** `fast`, `slow`, `early`, `late`, `rev`, `revv`, `compress`,
  `fast_gap`, `focus`, `zoom`, `ply`, `iter`, `iter_back`, `palindrome`,
  `repeat_cycles`, `segment`/`seg`
- **Conditionals and layers:** `every`/`first_of`, `last_of`, `when_`,
  `off`, `superimpose`, `layer`, `jux`, `jux_by`, `sometimes_by`
  (`sometimes`, `often`, `rarely`, `almost_always`, `almost_never`)
- **Structure:** `struct`, `mask`, `euclid`, `euclid_rot`, `degrade`,
  `degrade_by`, `undegrade_by`
- **Steps (Strudel's stepwise model):** `pace`, `expand`, `contract`, `extend`
- **Signals:** `saw`, `isaw`, `sine`, `cosine`, `square`, `tri`, `rand`,
  `irand`, `time`, `range`
- **Arithmetic:** `add`, `sub`, `mul`, `set`. They work on numbers and on the
  matching keys of control maps.
- **Applicative and monadic:** `fmap`, `app_left`, `app_right`, `app_both`,
  `bind`, `join`, `inner_bind`/`inner_join`, `outer_bind`/`outer_join`,
  `squeeze_bind`/`squeeze_join`, `reset_join`, `restart_join`, `patternify`
- **Querying:** `query_arc(pat, 0, 1)`, `first_cycle(pat)`. In iex, `inspect`
  shows the first cycle's onsets.

`Ebb.Extras` adds functions that need controls or that only Tidal has:

- **Echoes:** `echo(times, time, feedback)`, `stut(times, feedback, time)`,
  `echo_with(times, time, fn p, i -> ... end)`
- **Ghost notes:** `ghost`, `ghost_by(t)`, `ghost_with(t, f)`
- **Rearranging:** `bite(n, indices)`, `chew(n, indices)` (bite plus speed),
  `rot(n)`, `rolled`/`rolled_by(t)` (strums chords)
- **Selective:** `fix(match, f)`, `unfix(match, f)`, `contrast(match, f, g)`,
  where `match` is a control map such as `%{s: "sn"}` or a pattern of them.
  The matcher comes first, unlike Tidal: `fix(%{s: "sn"}, speed: 2)`.
- **Switching:** `sew(bools, other)` and `stitch(bools, other)`; Tidal's
  `sew bools a b` is `a |> sew(bools, b)`. `inv` flips booleans.
- **Numbers:** `quantise(n)` (halves round to even, as in Tidal), `qfloor(n)`,
  `qceil(n)`
- **Euclid, Tidal style:** `euclid_off`/`eoff(pulses, steps, rot)` shifts
  left, unlike Strudel's `euclid_rot`; `euclid_full(pulses, steps, other)`
  fills the gaps with `other`.
- **Random cycles:** `some_cycles`/`somecycles`, `some_cycles_by`,
  `choose_cycles`/`cycle_choose`

`Ebb.Signals` adds randomness and value helpers:

- **Bipolar signals (-1 to 1):** `sine2`, `cosine2`, `saw2`, `isaw2`,
  `square2`, `tri2`, `rand2`; also `isquare`, `itri`, `perlin`,
  `to_bipolar`, `from_bipolar`
- **Random:** `brand`, `brand_by(p)`, `randrun(n)`, `choose(list)`,
  `wchoose([[value, weight], ...])`, `wchoose_cycles`/`wrandcat`,
  `randcat`, `shuffle(n)`, `scramble(n)`, `seed(n)`, `undegrade`,
  `deg`/`deg_by`, `always`, `never`
- **Values:** `range2`, `rangex`, `round_`, `floor_`, `ceil_`

`Ebb.Structure` adds more of Tidal's time and structure functions:

- **Time:** `inside`, `outside`, `linger`, `brak`, `press`, `press_by`,
  `beat`, `swing`, `swing_by`, `hurry`, `sparsity`, `within(a, b, f)`
  (Tidal's), `within_` (Tidal's `within'`, zoomed in) and `within_split`
  (Strudel's)
- **Chunks and repeats:** `chunk`/`slow_chunk`, `chunk_back`, `fast_chunk`,
  `ply_with`, `apply_`, `apply_n`, `bypass`
- **Restarting:** `restart`, `reset` (and `_all`), `ribbon`/`rib`
- **Lookups:** `arp(indices)` (notes of a chord in turn), `inhabit(map)`
- **Steps:** `take`, `drop`, `replicate`, `step_early`, `step_late`,
  `stack_left`, `stack_right`, `stack_center`, `stepalt`,
  `polymeter_steps`, `arrange([[cycles, pat], ...])`
- **Euclid:** `euclid_legato`, `euclid_legato_rot`, `bjork([k, n, r])`
- **Structure:** `mask_all`, `struct_all`, `keep`, `keepif`
- **Operators:** `div_`, `mod`, `pow`, `band`, `bor`, `bxor`, `blshift`,
  `brshift`, `lt`, `gt`, `lte`, `gte`, `eq`, `ne`, `and_`, `or_`

`Ebb.Tonal` has `scale("c:minor")`, chord names in `n` and `note`
(`n("<c'maj e'min7'ii>")`, as in Tidal), `mirror`/`flip(axis)` (melodic
inversion), `chord`, `scale_names` and `chord_names`. `Ebb.Sampling` has
`chop`, `striate`, `slice`, `splice`, `loop_at` and `fit`.

Chord names take modifiers, applied left to right:

| Modifier | Does | Example |
|---|---|---|
| `'i`, `'ii` | inverts, once per `i` | `c'maj'i` is 4 7 12 |
| `'o` | drops the root an octave | `c'maj'o` is -12 4 7 |
| `'5` | plays that many notes, going up | `c'maj'5` is 0 4 7 12 16 |
| `'d2` | drops the second note from the top an octave (jazz's "drop 2"); any number works | `c'maj7'd2` is -5 0 4 11 |
| `'no5` | leaves out the fifth; any degree works | `c'maj7'no5` is 0 4 11 |

Names ending in `_` (`round_`, `div_`, `and_`, `apply_`, `when_`) avoid
clashes with Kernel; pattern trees call them by the plain name.

`Ebb.Controls` has `s`/`sound`, `n`, `note`, `gain`, `pan`, `speed`,
`cutoff`/`lpf`, `resonance`, `hcutoff`/`hpf`, `room`, `size`, `orbit`, `legato`,
`shape`, `crush`, `delay`, and many more SuperDirt parameters. For anything
else, use `control(:name, pat)`. Note names follow Tidal: `c5` (or `c`) is 0,
`a4` is -3, and `cs5`/`c#5` is 1.

## Design

- `Ebb.Fraction` holds exact rational time (it is normalised, so `==`
  works). `Ebb.TimeSpan` and `Ebb.Hap` (whole, part, value, context)
  build on it. A hap's context records its mini-notation source locations.
- `Ebb.Pattern` is a query function from `Ebb.State` (a span plus a
  controls map) to haps. It also has an optional `steps` count, as Strudel's
  `_steps` does. `patternify/4` plays the role of Strudel's `register`: it
  patterns the arguments, inner-joins them by default, can keep the step count,
  and skips the join when every argument is a plain value.
- `Ebb.Mini` is a hand-written tokenizer and recursive-descent parser for
  the `krill.pegjs` grammar. Its compiler mirrors `mini.mjs`, including the
  random seeds for `?` and `|`, so results match Strudel's.
- `Ebb.Clock` is a GenServer that ticks every 50 ms and corrects its own
  drift. On each tick it queries one tick ahead and sends each onset as an OSC
  bundle timestamped at onset time plus `latency` (0.2 s by default). The
  queries run in one process per slot (`spawn_monitor` plus
  `:max_heap_size`), so no pattern code runs in the clock itself. The
  supervisor uses `rest_for_one` over `[Ebb.SuperDirt, Ebb.Slots,
  Ebb.Clock]`, and the clock saves its state to `Ebb.Slots` after every
  change.
  Changing the cps re-anchors the cycle-to-time mapping, so the tempo changes
  without a jump.
- `Ebb.OSC` is a native OSC 1.0 encoder and decoder.

Configure it in `config/config.exs` (`host`, `port`, `cps`, `latency`, `tick`,
`query_timeout`, `query_max_heap`),
or start your own clock with `Ebb.Clock.start_link(port: 57121, name: MyClock)`.

## Testing

```bash
mix test
```

- `test/ebb/strudel_conformance_test.exs` replays about 100 cases from
  `test/fixtures/strudel_cases.json` (mini-notation, combinators, joins,
  randomness). It compares the haps with `strudel_expected.json`, which was
  generated by running real Strudel (`@strudel/core` and `@strudel/mini` 1.3.0).
  To regenerate it:

  ```bash
  npm i --ignore-scripts @strudel/core@1.3.0 @strudel/mini@1.3.0   # in a scratch folder
  node test/fixtures/gen_strudel.mjs test/fixtures
  ```

  Run the second command from the scratch folder, with a copy of
  `gen_strudel.mjs` there and the path to this project's `test/fixtures`.

- The unit tests cover `Fraction`, `TimeSpan`, OSC byte layout, controls, the
  mini parser, and the live API. The live-API tests send real UDP to a local
  listener that stands in for SuperDirt.

## Not yet

These are not built yet: Ableton Link sync, the rest of Strudel's stepwise
functions (`take`, `drop`, `stepJoin`), `chunk`, `arp`, scales, and MIDI output.

## AI use

Ebb is a port of TidalCycles and Strudel, and its license follows theirs.
Unlike them, it was written with substantial help from an AI coding assistant
(Claude, by Anthropic), working under its author's direction. The assistant
generated most of the code, tests and documentation. The author made the
design decisions, chose what to build, and tested it with real SuperCollider.
Behaviour is checked against Strudel's own output (99 conformance cases), but
read the code before relying on it.

The Tidal and Strudel communities follow a
[post-AI humane policy](https://codeberg.org/uzu/strudel/src/branch/main/POLICY.md)
and decline LLM-generated contributions. Ebb is not an official Tidal or
Strudel project. Please don't submit code from it to either project, and don't
bring questions about Ebb to their channels.

That policy also notes that LLM-generated code may have no copyright holder in
many jurisdictions. Ebb's AGPL-3.0-or-later license covers whatever parts of it
are copyrightable.

## License

Ebb ports the design and algorithms of **Strudel** (© Strudel contributors,
AGPL-3.0-or-later) and **TidalCycles** (© Tidal contributors, GPL-3.0),
including the pattern semantics and the mini-notation grammar. Many thanks to
Alex McLean and everyone in the Tidal and Strudel communities.

Ebb is free software under the **GNU Affero General Public License v3.0 or
later**; see [LICENSE](LICENSE). Its sister Ruby port,
[Plink](https://github.com/kwayebopp/plink), uses the same license.

Why AGPL rather than Tidal's GPL v3? Much of Ebb is ported from Strudel, which
is AGPL v3, so Ebb has to be AGPL v3 too. GPL v3 and AGPL v3 are written to be
combined (section 13 of each), so this also respects Tidal's license.
