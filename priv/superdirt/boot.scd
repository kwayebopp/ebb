// This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
// Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
// (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
//
// Ebb is free software: you can redistribute it and/or modify it under the terms of the
// GNU Affero General Public License as published by the Free Software Foundation, either
// version 3 of the License, or (at your option) any later version. See LICENSE.

// Boots scsynth and SuperDirt for Ebb. Used only when your own
// startup.scd does not start SuperDirt. The port comes from the
// EBB_DIRT_PORT environment variable (default 57120).
(
var port = "EBB_DIRT_PORT".getenv !? (_.asInteger) ? 57120;
s.options.numBuffers = 1024 * 256;
s.options.memSize = 8192 * 32;
s.options.numWireBufs = 128;
s.options.maxNodes = 1024 * 32;
s.options.numOutputBusChannels = 2;
s.options.numInputBusChannels = 2;
s.latency = 0.3;
s.waitForBoot {
  ~dirt = SuperDirt(2, s);
  ~dirt.loadSoundFiles;
  s.sync;
  ~dirt.start(port, 0 ! 12);
};
)
