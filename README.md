# demoinfo2 (Ruby): Dota 2 replay tools for Templar Assassin trap placement

[![Built with Claude Code](https://img.shields.io/badge/Built%20with-Claude%20Code-D97757?logo=claude&logoColor=white)](https://claude.com/claude-code)

> Written with AI assistance: the code, tests and docs were generated with
> [Claude Code](https://claude.com/claude-code) (Claude Opus 5.5) and directed
> and reviewed by the author.

This started as a Ruby port of Valve's 2012 `demoinfo2` demo dumper. It grew
into a toolkit that answers one question: **where do enemy heroes spend time
after 20:00, so a Templar Assassin with Aghanim's Scepter can place Psionic
Traps for solo kills with double Meld?**

It reads Source 1 and Source 2 replays (`.dem`) and decodes the hero
entities: position, HP, mana and stats. It plays a match back on the map,
then builds a heatmap from 1,000 replays.

![bin/play: a teamfight at 27:00, played back at 6x speed](docs/replay.gif)

*`bin/play` on match 9107928247: a fight at 27:00 at 6x speed, with hero
icons, HP/mana bars, trails and live stats.*

## Setup

Requires Ruby 3.1+, `protoc`, ImageMagick (`magick`) and `zstd`/`bzip2`.

    bundle install
    rake proto   # generate protobuf classes
    rake test

## Tools

| Command | What it does |
| --- | --- |
| `bin/demoinfo2 x.dem -o x.jsonl` | Dump every message in a replay as JSON Lines (`--format text` gives the original tool's output). |
| `bin/hero-positions x.dem -f csv -o positions.csv` | Who, when, where: one row per hero per game second with position, HP/mana, level, K/D/A, last hits, net worth, damage. |
| `bin/play x.dem` | LibUI replay viewer: hero icons with HP/mana bars, trails, live stats, scoreboard (`S`), and the match's rank medal from `ta_matches.jsonl`. |
| `bin/collect --ta 500 --any 500` | Download replays through the OpenDota API (games from `ta_matches.jsonl` plus recent high-rank games with any heroes) and keep only compact hero tracks in `data/heatmap/`. Resumable. |
| `bin/heatmap` | Heatmap viewer: where heroes stay outside lanes and bases. Options: `--team`, `--solo`, `--from`/`--to`, `--top N`, `--png FILE`. |

Hero and rank icons are downloaded on first use and cached. The map picture
(patch 7.42) is in `assets/Game_map_7.42.jpg`. Use `--map FILE` or
`$DOTA2_MAP` to draw another one, or `--no-map` to turn it off.

## How the heatmap works

- **Places:** lanes (a corridor along the tower line) and both bases
  (inside the tier-3 towers) are excluded. They are worked out from each
  replay's own landmarks.
- **Still vs moving:** standing still (less than 300 units moved over 4 s,
  e.g. farming a camp or at a shrine) counts double compared to walking
  through. Blinks and teleports are skipped.
- **Alone:** `--solo` keeps only heroes with no teammate within 1,200
  units, which are the solo-kill targets.
- **Time:** from 20:00 (Aghanim's timing) by default. Each 5-minute slice
  is divided by the number of games that lasted that long, so long games
  don't dominate.
- **Output:** the hottest local spots, labelled with the nearest camp,
  shrine, watcher or Roshan pit.

**Result on 1,000 games** (Dire heroes, alone, 20:00+): the hottest spots
are the Dire off-jungle camps around the triangle, the camps next to the
bottom lane, the river-side camp by the watcher, the two Dire safe-jungle
camps near mid, and the bottom wisdom shrine. Roshan pit is the hottest
spot overall, but heroes go there in groups.

<table>
  <tr>
    <td><img src="docs/heat.jpg" alt="Heatmap of Dire heroes after 20:00"></td>
    <td><img src="docs/heat-solo.jpg" alt="Heatmap of Dire heroes alone after 20:00"></td>
  </tr>
  <tr>
    <td align="center">Dire heroes after 20:00, all</td>
    <td align="center">Dire heroes after 20:00, alone (<code>--solo</code>)</td>
  </tr>
</table>

Red means heroes are there most often. Numbers mark the top places from
`bin/heatmap --top 12`.

## Layout

- `lib/demoinfo2/`: demo container, protobuf, snappy and the dump writers.
- `lib/demoinfo2/source2/`: entity decoder (a port of
  [dotabuff/manta](https://github.com/dotabuff/manta), MIT, see
  `LICENSE.manta`) and `HeroTracker`.
- `lib/demoinfo2/play/`: replay viewer.
- `lib/demoinfo2/heatmap/`: collector, geometry, aggregation, rendering
  and viewer.
- `proto/source1/`: the original Valve protos.
- `proto/source2/`: current protos from SteamDatabase/GameTracking-Dota2,
  sanitized by `sanitize.rb`.

## License

The original demoinfo2 code and protos are © 2012 Valve Corporation, under
the BSD-style terms in [LICENSE](LICENSE).
The map picture in `assets/` and the hero and rank icons are Dota 2 artwork,
© Valve Corporation, included for personal, non-commercial use.
