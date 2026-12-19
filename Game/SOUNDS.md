# Sound effects

Every sound in `sfx/` was generated from scratch by `tools/synth.py` (plain sine/saw waves
and random noise, written with Python + numpy). No samples were taken from anywhere, so there
is no copyright owner and no licence to follow: you can use, change and sell them freely.

To change a sound, edit `tools/synth.py` and run `python tools/synth.py sfx`.
`engine.wav` and `drift.wav` loop (set in their `.import` files, loop mode Forward).
