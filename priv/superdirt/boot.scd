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
