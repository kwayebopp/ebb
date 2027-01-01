# Ebb pattern server protocol

Version 1. Any language that can open a TCP socket and write JSON can drive
Ebb. The server is `Ebb.Server`; the trees are built by `Ebb.Tree`.

## Transport

- TCP, `127.0.0.1:6013` by default (`server_host`, `server_port`).
- One JSON object per line, each way, ending in `\n`. Requests are at most
  65536 bytes.
- If `server_token` is set (required for a host other than loopback), the
  first request must be `{"op": "hello", "token": "..."}`.

## Requests and replies

Every request has an `op` and may have an `id`, which the reply repeats.
A reply is `{"ok": true, ...}` or `{"error": "one line"}`.

| op | fields | reply |
|---|---|---|
| `play` | `slot`, `pattern` | `ok`; on error the slot keeps its old pattern |
| `once` | `pattern` | `ok`; plays cycle 0 once |
| `stop` | `slot` | `ok` |
| `hush` | | `ok` |
| `unhush` | | `ok`, or an error if there is nothing to bring back |
| `mute`, `unmute` | `slot`, or `"all"` | `ok` |
| `solo` | `slots`: a list; `[]` plays all again | `ok` |
| `mix` | `slot` and any of `level`, `filter`, `reverb`, `delay` | `ok`; see [Mixer](#mixer) |
| `mix` | `on`: `true` or `false`; `token` if one is set | `ok`; see [Mixer](#mixer) |
| `setcps`, `setbpm` | `value` > 0 (bpm counts 4 beats a cycle) | `ok` |
| `query` | `pattern`, `from` (default 0), `to` (default `from + 1`, at most 16 cycles on) | `events`: `[{"begin", "end", "value"}]`, onsets only |
| `slots` | | `slots`: names; `cps`: the tempo |
| `functions` | | `functions`: the names a tree may call |
| `highlights` | `on`: `true` or `false`; `token` if one is set | `ok`; see [Highlights](#highlights) |
| `notes` | the same | `ok`; see [Notes](#notes) |
| `ping` | | `version`; `cps`: the tempo |

Slots: `"d1"` to `"d16"` (or the numbers 1 to 16), or a name of letters,
digits and `_`, up to 32 long and 64 named slots in all.

```
> {"id": 1, "op": "play", "slot": "d1", "pattern": ["every", 4, ["fast", 2], ["s", "bd*2 [~ sd]"]]}
< {"id": 1, "ok": true}
> {"id": 2, "op": "play", "slot": "d1", "pattern": ["fsat", 2, "hh*8"]}
< {"id": 2, "error": "tree: unknown function \"fsat\" (did you mean fast?)"}
```

## Events

Ebb pushes these, with no `id`, when a playing slot goes wrong:

```
{"event": "failed", "slot": "d1", "message": "boom; back to its previous pattern"}
{"event": "stopped", "slot": "d1", "message": "boom"}
{"event": "warning", "slot": "d1", "message": "unknown control :gian (did you mean :gain?)"}
```

`failed` with `"slot": null` is a `once` that failed.

Code that extends Ebb can push events of its own with
`Ebb.emit(%{event: "scene", name: "verse"})`. They reach every signed-in client
as they are, and may have no `slot`, so skip events whose name you don't know.

Plink's `plink --listen` pushes events in the same form
([shared description](https://github.com/kwayebopp/plink/blob/main/docs/listen.md#problems-while-playing)).

## Highlights

An editor can outline each mini-notation word at the moment it sounds. After
`{"op": "highlights", "on": true}`, Ebb sends that connection one of these for
each event it plays:

```
< {"event": "highlight", "slot": "d1", "ranges": [["set.exs", 3, 6, 6, 8]], "time": 1766431200.25, "dur": 0.5, "color": null}
```

| field | meaning |
|---|---|
| `slot` | the slot, or `null` for a `once` |
| `ranges` | `[source, gen, line, from, to]` for every word that shaped the event |
| `time` | when the sound starts, in Unix seconds, latency and `nudge` included |
| `dur` | how long the event lasts, in seconds, after `clip` and `legato` |
| `color` | the event's `color` control, or `null` |

- `source` and `gen` are the ones given to `bin/ebb-eval` or `eval_source/4`.
  `line` and the columns are 0-based, columns count code points, and `to` is
  the column after the word.
- Only strings in code evaluated with a `gen` are highlighted. Strings with
  escapes (`\n`) or interpolation are not, nor are strings that code changes
  before they are parsed, or patterns played as trees.
- A message comes before its sound, by up to the latency plus one scheduler
  tick (0.25 s by default). After a `hush`, a few for that long ahead may
  already have been sent.
- `"on": false`, or closing the connection, ends them. Other connections never
  get them. A client that falls behind misses some, and one that stops reading
  for a second is disconnected.

## Notes

For a piano roll or another display of what plays, send
`{"op": "notes", "on": true}`. That connection then gets one of these for each
event sent to SuperDirt, however it was played:

```
< {"event": "note", "slot": "d1", "time": 1766431200.25, "dur": 0.5, "s": "superpiano", "n": 3, "note": null, "orbit": 0, "color": null}
```

`slot`, `time`, `dur` and `color` are as in [Highlights](#highlights), and so
are the rules for stopping and for slow clients. `s`, `n` and `note` are what
SuperDirt gets, or `null`. For a synth, `n` is the pitch when `note` is `null`,
in semitones from middle C; for samples it is the sample number. A chord is
one message per note. `orbit` is the SuperDirt orbit it plays on, a whole
number: 0 to 11 for `d1` to `d12`, and 0 for anything else, unless the pattern
sets its own. `octave`, `speed` and other controls that change the
pitch are not counted in.

## Mixer

Each slot has a strip of four numbers, which changes its events on the way to
SuperDirt. `{"op": "mix", "slot": "d1", "level": 0.8}` sets the keys given and
leaves the others.

| key | range | default | does |
|---|---|---|---|
| `level` | 0 to 1.5 | 1 | multiplies `gain` (1 if the event has none); at 0 the event isn't sent |
| `filter` | -1 to 1 | 0 | if not 0, sets `djf` to `(filter + 1) / 2`, in place of the pattern's own |
| `reverb` | 0 to 1 | 0 | if above 0, adds to `room`, at most 1; `size` is 0.7 if the event has none |
| `delay` | 0 to 1 | 0 | if above 0, adds to `delay`, at most 1; without a `delaytime`, it is 3/16 with `lock` 1; `delayfeedback` is 0.5 if the event has none |

Numbers out of range are clamped; anything else is an error, and changes
nothing. A strip belongs to the slot's name. It can be set before the slot
plays, and stays through new patterns, `mute`, `solo`, `hush` and `unhush`.
`once` has none. An event that `level` 0 holds back gives no `note` or
`highlight` either, like a muted slot.

To show a mixer, send `{"op": "mix", "on": true}`. That connection gets the
state right after the reply, and again after each change of what it shows,
whoever made it:

```
< {"event": "mix", "slots": [{"slot": "d1", "muted": false, "solo": false, "level": 0.8, "filter": 0, "reverb": 0, "delay": 0}]}
```

It holds every slot that has a pattern, muted ones too: `d1`, `d2` ... and then
the named ones. When changes come faster than a client reads, it may miss some,
but it always gets the last. `"on": false` stops them.

## Pattern trees

| Tree | Means |
|---|---|
| `"bd*2 [~ sd]"` | mini-notation |
| `0.5`, `true` | a constant |
| `null` | silence |
| `{"s": "bd", "n": 3}` | a constant control map (known controls only) |
| `{"str": "x"}` | a literal string, for `["pure", {"str": "a b"}]` |
| `{"list": [a, b]}` | a list, for `stack`, `cat`, `layer` ... |
| `{"frac": [1, 8]}` | an exact fraction |
| `[name, a1, ..., an, PAT]` | `name` applied to `PAT` with arguments `a1 ... an` |
| `[name, a1, ..., an]` | a constructor (`s`, `n`, `stack`, `cat`, `rand`, `cf` ...) |
| `["#", A, B]` | Tidal's `A # B`; also `"+"`, `"-"`, `"*"` |

The last element is the pattern, in Tidal's order: Tidal's
`every 4 (fast 2) $ s "bd"` is `["every", 4, ["fast", 2], ["s", "bd"]]`.
Arguments come in Ebb's order, which matches Tidal's for most functions;
`fix` takes the match first: `["fix", {"s": "bd"}, ["fast", 2], PAT]`.

A control with two elements sets itself on a pattern: `["lpf", 800, PAT]`.

Where a function expects a function (`every`, `sometimes`, `off`, `jux`,
`superimpose`, `layer`, `fix`, `when_` ...), give a call without its pattern
(`["fast", 2]`), a bare name (`"rev"`), or for `layer` a list of them.

Names are Ebb's, in snake_case (`degrade_by`, `jux_by`, `euclid_off`).
Tidal's plain names also work where Ebb adds a `_` to dodge Elixir's
Kernel (`round`, `floor`, `ceil`, `div`, `and`, `or`, `apply`, `when`), as do
Tidal's run-together spellings (`chunkback`, `fastgap`, `iterback`, `juxby`,
`euclidrot`, `stepearly`, `steplate`) and `pm`, `pr`, `polyrhythm`.
`functions` lists them all.

Lists of lists nest `{"list": ...}`: `["arrange", {"list": [{"list": [4, "bd*2"]},
{"list": [2, "hh*4"]}]}]`. `inhabit` takes a plain object of names to
trees: `["inhabit", {"a": ["s", "bd*2"], "b": "sd"}, "a b"]`. Only pattern functions can be called: no code
is evaluated and strings never become atoms. A tree may be at most 64 deep
and 10000 nodes.

## Tidal vs Strudel

Where Tidal and Strudel define a function differently, the plain name
follows Tidal, and another name gives Strudel's version. A Strudel-style
client should send the Strudel name for its users' function.

| Function | Tidal's version | Strudel's version | Other |
|---|---|---|---|
| `within` | `within`: `f` runs on the whole pattern, then only events starting in `[a, b)` are kept | `within_split`: events starting in `[a, b]` are picked, then `f` runs on just those (a fast `f` can spill past `b`) | `within_`: Tidal's `within'`, zooms into the window, applies `f`, squeezes it back |
| `arp` | mode names (`"up"`, `"converge"` ...) | indices (`"0 2 1"`) | both work under `arp` |
