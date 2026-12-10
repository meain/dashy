---
name: speedup
description: >
  Find what is slow in a project and make it faster, with numbers: profile real work, pick the hottest
  spot, fix one thing, measure before and after, commit. Use when the user says "speed this up", "it's
  slow", "find a speedup", "profile this", "optimize", or asks for the biggest slowness causes. Works on any
  project; has a section for Dashy itself.
---

# Speed up

Never guess. Profile, change one thing, measure, say honestly how much it helped.

## Loop

- **Pick a workload that matches real use.** The slow thing the user feels, run on their real data. A benchmark that
  builds an unrealistic case (hundreds of active items where the app has ten) finds problems nobody has. Say what the
  workload is and what it leaves out.
- **Profile it.** On macOS run `sample <pid> <seconds> -file /tmp/s.txt` while the work is running, with a release build
  (a debug build shows costs that don't exist in production). Elsewhere use the project's profiler, or `perf`, a flame graph, `--cpu-prof`, `pprof` or timing logs.
  Start the sample after setup finishes, or the profile shows the setup.
- **Read it for the right thing.** Look at the call tree of the thread that is slow, then at the top-of-stack list. Ignore
  idle frames (`__workq_kernreturn`, `mach_msg2_trap`, an event loop waiting). Sum the frames in the project's own code
  by function and line. The hottest project function, or the system call it keeps making, is the lead.
- **Name the cause before editing.** Typical ones: work done twice (measured in a size pass and again in a place
  pass), a syscall per item (`lstat` from building a URL), a per-byte loop over `Data` or `String`, parsing
  everything when only some lines matter, a formatter built or used per item, a full scan repeated per event.
  If you can't say why it is slow, profile again closer in.
- **Change one thing.** The smallest change that removes that cost, with no behaviour change. Add or keep tests that
  pin the behaviour, and compare any hand-rolled replacement (a date parser, say) against the library it replaces.
- **Measure.** Same workload, same machine, before and after. One run is not a result: numbers on a laptop move ±30–40%
  from noise. Run each side 3 or more times and compare medians, or interleave two binaries. If two runs of the
  *same* binary disagree widely, the benchmark can't show the change: say so rather than claim a number.
- **Run the tests and look at the result.** For UI, render it and look (a snapshot) before saying it is unchanged.
- **Commit each fix on its own**, with the before and after numbers in your report (not necessarily in the message).

## Ranking several

When asked for "the top N", profile once, list candidates with their measured share, fix from the top, and re-profile
after each fix: the next hot spot often moves. Report which ones you did not get to and why. Don't pad the list with
things you did not measure.

## Report

- What was slow, with the number, and where (file and function).
- What you changed, in a line.
- Before and after, with how many runs, and whether the change is outside the noise.
- What is still slow, and what you left alone on purpose.

Don't claim a speedup you didn't measure. "Should be faster, couldn't measure it" is a fine thing to say.

## Dashy

- `swift build -c release --build-system native --product dashy`, then `.build/release/dashy --bench [all] [--bench-only launch,save,replay,stream,review,ui] --bench-out FILE`. It copies the real `state.json` to `/tmp`, so it is safe next to the live app.
- `scripts/bench.sh run 3 /tmp/after.txt [bench args]` writes medians of 3 runs; `scripts/bench.sh compare /tmp/before.txt /tmp/after.txt` prints the change per metric. Save the "before" file first.
- The `ui` step with `all` lays out every archived agent as an active card (about 850): good for finding layout cost, bad as a measure of what you feel. Run it without `all` too.
- Profile it with `sample $(pgrep -f 'release/dashy --bench') 15 -file /tmp/s.txt` after the preview loading is done (about 10 s in with `all`). `DASHY_BENCH_ROUNDS` repeats the select loop.
- A debug instance (`make debug-open`) starts with no data, so it is not worth sampling; use the bench.
- Details are in `docs/agents/testing-and-debugging.md` ("Benchmarks"). Run `make test`; for header or card layout also `make snapshot SCENE=header` and read the PNG.
- Never quit or relaunch the user's Dashy. Commit with jj, one change per commit.
